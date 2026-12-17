-- PR6: Billing security, approval controls, offline sync reliability and enterprise audit foundations.
begin;

-- Extend the existing membership vocabulary without changing existing role assignments.
alter table public.restaurant_memberships
  drop constraint if exists restaurant_memberships_role_check;
alter table public.restaurant_memberships
  add constraint restaurant_memberships_role_check
  check (role in ('owner','manager','cashier','billing_only','server','kitchen'));

-- Central permission matrix. Owners retain full control; all other roles are explicit.
create table if not exists public.billing_role_permissions (
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  role text not null check(role in ('owner','manager','cashier','billing_only','server','kitchen')),
  permission_key text not null check(permission_key ~ '^[a-z][a-z0-9_.-]{1,79}$'),
  allowed boolean not null default false,
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  primary key(restaurant_id,role,permission_key)
);

insert into public.billing_role_permissions(restaurant_id,role,permission_key,allowed)
select r.id,p.role,p.permission_key,p.allowed
from public.restaurants r
cross join (values
 ('manager','billing.access',true),('manager','billing.refund',true),
 ('manager','billing.discount',true),('manager','billing.cancel',true),
 ('manager','billing.reopen',true),('manager','cash_drawer.manage',true),
 ('manager','expenses.manage',true),('manager','reports.view',true),
 ('manager','outlet.manage',true),('manager','approval.decide',true),
 ('cashier','billing.access',true),('cashier','billing.refund',false),
 ('cashier','billing.discount',false),('cashier','billing.cancel',false),
 ('cashier','billing.reopen',false),('cashier','cash_drawer.operate',true),
 ('cashier','expenses.create',true),('cashier','reports.view',false),
 ('cashier','outlet.manage',false),('cashier','approval.decide',false),
 ('billing_only','billing.access',true),('billing_only','billing.refund',false),
 ('billing_only','billing.discount',false),('billing_only','billing.cancel',false),
 ('billing_only','billing.reopen',false),('billing_only','cash_drawer.operate',false),
 ('billing_only','expenses.create',false),('billing_only','reports.view',false),
 ('billing_only','outlet.manage',false),('billing_only','approval.decide',false),
 ('server','billing.access',false),('kitchen','billing.access',false)
) p(role,permission_key,allowed)
on conflict(restaurant_id,role,permission_key) do nothing;

create or replace function public.has_billing_permission(p_restaurant_id uuid,p_permission_key text)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
   select 1 from public.restaurant_memberships m
   where m.restaurant_id=p_restaurant_id and m.user_id=(select auth.uid())
     and m.status='active' and (
       m.role='owner' or exists(
         select 1 from public.billing_role_permissions rp
         where rp.restaurant_id=m.restaurant_id and rp.role=m.role
           and rp.permission_key=p_permission_key and rp.allowed
       )
     )
 )
$$;
revoke all on function public.has_billing_permission(uuid,text) from public,anon;
grant execute on function public.has_billing_permission(uuid,text) to authenticated;

-- Owners/managers can tune a permission. Changes are themselves auditable.
create or replace function public.set_billing_role_permission(
 p_restaurant_id uuid,p_role text,p_permission_key text,p_allowed boolean
) returns void language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner']) then
   raise exception 'Only the owner can change billing role permissions' using errcode='42501';
 end if;
 if p_role not in ('manager','cashier','billing_only','server','kitchen') then
   raise exception 'Invalid role' using errcode='22023';
 end if;
 insert into public.billing_role_permissions(restaurant_id,role,permission_key,allowed,updated_by,updated_at)
 values(p_restaurant_id,p_role,p_permission_key,p_allowed,auth.uid(),now())
 on conflict(restaurant_id,role,permission_key) do update
 set allowed=excluded.allowed,updated_by=excluded.updated_by,updated_at=excluded.updated_at;
 insert into public.audit_events(restaurant_id,actor_user_id,action,entity_type,entity_id,details)
 values(p_restaurant_id,auth.uid(),'billing_permission_changed','billing_role_permission',
   p_role||':'||p_permission_key,jsonb_build_object('allowed',p_allowed));
end $$;
revoke all on function public.set_billing_role_permission(uuid,text,text,boolean) from public,anon;
grant execute on function public.set_billing_role_permission(uuid,text,text,boolean) to authenticated;

-- Approval inbox for sensitive billing actions; decisions are one-way and idempotent.
create table if not exists public.billing_approval_requests (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid,
 request_type text not null check(request_type in ('refund','discount','cancel_order','reopen_order','expense','cash_adjustment','financial_correction')),
 entity_type text not null,
 entity_id text not null,
 requested_by uuid not null references auth.users(id),
 requested_amount_paise bigint check(requested_amount_paise is null or requested_amount_paise>=0),
 reason text not null check(char_length(trim(reason)) between 3 and 1000),
 request_payload jsonb not null default '{}'::jsonb check(jsonb_typeof(request_payload)='object'),
 status text not null default 'pending' check(status in ('pending','approved','rejected','cancelled')),
 decided_by uuid references auth.users(id),
 decision_reason text,
 decided_at timestamptz,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict,
 check((status='pending' and decided_by is null and decided_at is null)
    or (status<>'pending' and decided_by is not null and decided_at is not null))
);
create index if not exists billing_approval_requests_inbox_idx
 on public.billing_approval_requests(restaurant_id,status,created_at desc);

create or replace function public.decide_billing_approval(
 p_request_id uuid,p_approve boolean,p_reason text default null
) returns boolean language plpgsql security definer set search_path=''
as $$
declare v public.billing_approval_requests%rowtype;
begin
 select * into v from public.billing_approval_requests
 where id=p_request_id for update;
 if not found then raise exception 'Approval request not found' using errcode='P0002'; end if;
 if not public.has_billing_permission(v.restaurant_id,'approval.decide') then
   raise exception 'Approval permission required' using errcode='42501';
 end if;
 if v.status<>'pending' then return false; end if;
 update public.billing_approval_requests
 set status=case when p_approve then 'approved' else 'rejected' end,
     decided_by=auth.uid(),decided_at=now(),decision_reason=nullif(trim(coalesce(p_reason,'')),'')
 where id=p_request_id;
 insert into public.audit_events(restaurant_id,actor_user_id,action,entity_type,entity_id,details)
 values(v.restaurant_id,auth.uid(),
   case when p_approve then 'billing_approval_approved' else 'billing_approval_rejected' end,
   'billing_approval_request',p_request_id::text,
   jsonb_build_object('request_type',v.request_type,'entity_type',v.entity_type,'entity_id',v.entity_id));
 return true;
end $$;
revoke all on function public.decide_billing_approval(uuid,boolean,text) from public,anon;
grant execute on function public.decide_billing_approval(uuid,boolean,text) to authenticated;

-- Immutable before/after snapshots for financial records.
create table if not exists public.billing_financial_change_history (
 id bigint generated always as identity primary key,
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid,
 entity_table text not null,
 entity_id text not null,
 operation text not null check(operation in ('INSERT','UPDATE','DELETE')),
 before_data jsonb,
 after_data jsonb,
 actor_user_id uuid references auth.users(id),
 changed_at timestamptz not null default now()
);
create index if not exists billing_financial_change_history_entity_idx
 on public.billing_financial_change_history(restaurant_id,entity_table,entity_id,changed_at desc);

create or replace function public.capture_billing_financial_change()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_old jsonb; v_new jsonb; v_data jsonb; v_restaurant uuid; v_outlet uuid; v_id text;
begin
 if tg_op<>'INSERT' then v_old:=to_jsonb(old); end if;
 if tg_op<>'DELETE' then v_new:=to_jsonb(new); end if;
 v_data:=coalesce(v_new,v_old);
 v_restaurant:=nullif(v_data->>'restaurant_id','')::uuid;
 v_outlet:=nullif(v_data->>'outlet_id','')::uuid;
 v_id:=coalesce(v_data->>'id',v_data->>'invoice_id','unknown');
 if v_restaurant is not null then
   insert into public.billing_financial_change_history(
     restaurant_id,outlet_id,entity_table,entity_id,operation,before_data,after_data,actor_user_id
   ) values(v_restaurant,v_outlet,tg_table_name,v_id,tg_op,v_old,v_new,auth.uid());
 end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;

do $$
declare t text;
begin
 foreach t in array array[
  'restaurant_orders','billing_invoices','billing_refunds','billing_expenses',
  'billing_vendor_bills','billing_payment_attempts','billing_gateway_settlements',
  'billing_cashier_shifts','billing_cash_drawer_transactions'
 ] loop
  if to_regclass('public.'||t) is not null then
   execute format('drop trigger if exists %I on public.%I',t||'_financial_history',t);
   execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.capture_billing_financial_change()',t||'_financial_history',t);
  end if;
 end loop;
end $$;

-- Device-originated offline queue. Idempotency is enforced per restaurant/device.
create table if not exists public.pos_offline_sync_batches (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 device_id uuid not null,
 actor_user_id uuid not null references auth.users(id),
 client_batch_id text not null check(char_length(client_batch_id) between 8 and 160),
 first_local_sequence bigint not null check(first_local_sequence>0),
 last_local_sequence bigint not null check(last_local_sequence>=first_local_sequence),
 payload_hash text not null check(payload_hash ~ '^[0-9a-f]{64}$'),
 status text not null default 'queued' check(status in ('queued','processing','accepted','partial','conflict','failed')),
 attempts integer not null default 0 check(attempts>=0),
 next_retry_at timestamptz,
 last_error text,
 received_at timestamptz not null default now(),
 processed_at timestamptz,
 unique(restaurant_id,device_id,client_batch_id),
 foreign key(restaurant_id,device_id) references public.pos_devices(restaurant_id,id) on delete restrict
);
create index if not exists pos_offline_sync_batches_retry_idx
 on public.pos_offline_sync_batches(status,next_retry_at) where status in ('queued','failed','partial');

create table if not exists public.pos_offline_sync_conflicts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 device_id uuid not null,
 batch_id uuid not null references public.pos_offline_sync_batches(id) on delete cascade,
 entity_type text not null,
 entity_id text not null,
 conflict_type text not null check(conflict_type in ('version_mismatch','deleted_remote','duplicate_business_key','concurrent_payment','unknown')),
 local_version bigint,
 server_version bigint,
 local_payload jsonb not null default '{}'::jsonb check(jsonb_typeof(local_payload)='object'),
 server_payload jsonb not null default '{}'::jsonb check(jsonb_typeof(server_payload)='object'),
 resolution text check(resolution in ('keep_server','apply_local','manual_merge','discard_local')),
 resolved_by uuid references auth.users(id),
 resolved_at timestamptz,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,device_id) references public.pos_devices(restaurant_id,id) on delete restrict,
 check((resolution is null and resolved_by is null and resolved_at is null)
    or (resolution is not null and resolved_by is not null and resolved_at is not null))
);
create index if not exists pos_offline_sync_conflicts_open_idx
 on public.pos_offline_sync_conflicts(restaurant_id,created_at desc) where resolution is null;

create table if not exists public.pos_device_sync_cursors (
 restaurant_id uuid not null,
 device_id uuid not null,
 last_uploaded_local_sequence bigint not null default 0 check(last_uploaded_local_sequence>=0),
 last_downloaded_cloud_sequence bigint not null default 0 check(last_downloaded_cloud_sequence>=0),
 last_successful_sync_at timestamptz,
 updated_at timestamptz not null default now(),
 primary key(restaurant_id,device_id),
 foreign key(restaurant_id,device_id) references public.pos_devices(restaurant_id,id) on delete restrict
);

-- Local printer/device inventory; secrets or raw network credentials are not stored here.
create table if not exists public.pos_device_printers (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 device_id uuid not null,
 printer_name text not null check(char_length(trim(printer_name)) between 1 and 120),
 connection_type text not null check(connection_type in ('usb','bluetooth','lan','system')),
 printer_role text not null check(printer_role in ('receipt','kot','label','report')),
 capability jsonb not null default '{}'::jsonb check(jsonb_typeof(capability)='object'),
 is_default boolean not null default false,
 is_active boolean not null default true,
 last_tested_at timestamptz,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,device_id) references public.pos_devices(restaurant_id,id) on delete restrict,
 unique(restaurant_id,device_id,id)
);
create unique index if not exists pos_device_printers_one_default
 on public.pos_device_printers(restaurant_id,device_id,printer_role) where is_default and is_active;

-- Backup/restore evidence and retention metadata; actual encrypted backups are handled by platform storage.
create table if not exists public.platform_backup_recovery_events (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid references public.restaurants(id) on delete restrict,
 backup_type text not null check(backup_type in ('scheduled','manual','pre_release','restore_test')),
 status text not null check(status in ('started','succeeded','failed','verified')),
 storage_reference text,
 checksum_sha256 text check(checksum_sha256 is null or checksum_sha256 ~ '^[0-9a-f]{64}$'),
 started_at timestamptz not null default now(),
 completed_at timestamptz,
 verified_by uuid references auth.users(id),
 notes text not null default ''
);

-- RLS: all new tables are tenant-scoped. Mutation remains behind trusted functions/owner workflows.
do $$
declare t text;
begin
 foreach t in array array[
  'billing_role_permissions','billing_approval_requests','billing_financial_change_history',
  'pos_offline_sync_batches','pos_offline_sync_conflicts','pos_device_sync_cursors',
  'pos_device_printers','platform_backup_recovery_events'
 ] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon,public',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('drop policy if exists %I on public.%I',t||'_pr6_read',t);
  if t='platform_backup_recovery_events' then
   execute format('create policy %I on public.%I for select to authenticated using (restaurant_id is not null and public.has_restaurant_role(restaurant_id,array[''owner'',''manager'']))',t||'_pr6_read',t);
  else
   execute format('create policy %I on public.%I for select to authenticated using (public.has_restaurant_role(restaurant_id,array[''owner'',''manager'',''cashier'']))',t||'_pr6_read',t);
  end if;
 end loop;
end $$;

-- History is append-only for client roles.
revoke insert,update,delete on public.billing_financial_change_history from anon,authenticated;
grant select on public.billing_financial_change_history to authenticated;
revoke insert,update,delete on public.audit_events from anon,authenticated;

commit;
