-- DM-PR1 shared integration engine: one tenant-aware inbox/outbox, credential vault and resilience layer.
begin;
create table if not exists public.integration_engine_connections (
 id uuid primary key default gen_random_uuid(),
 connection_kind text not null check(connection_kind in ('hotel_channel','delivery_partner')),
 connection_id uuid not null, tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, provider_key text not null check(provider_key ~ '^[a-z0-9_]{2,60}$'),
 outlet_id uuid, connection_status text not null default 'pending' check(connection_status in ('pending','active','paused','error','disconnected')),
 adapter_version text not null default 'v1', event_schema_version integer not null default 1 check(event_schema_version>0),
 last_success_at timestamptz, last_error text, paused_at timestamptz,
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(connection_kind,connection_id), unique(tenant_kind,tenant_id,id),
 check((connection_kind='hotel_channel' and tenant_kind='hotel') or (connection_kind='delivery_partner' and tenant_kind='restaurant'))
);
create index if not exists integration_engine_connections_tenant_idx on public.integration_engine_connections(tenant_kind,tenant_id,connection_status,provider_key);

create table if not exists public.integration_engine_credentials (
 id uuid primary key default gen_random_uuid(), tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, connection_ref uuid not null references public.integration_engine_connections(id) on delete cascade,
 ciphertext text not null, nonce text not null, key_version text not null, updated_at timestamptz not null default now(),
 unique(connection_ref), unique(tenant_kind,tenant_id,connection_ref),
 foreign key(tenant_kind,tenant_id,connection_ref) references public.integration_engine_connections(tenant_kind,tenant_id,id) on delete cascade
);

create table if not exists public.integration_engine_inbox (
 id uuid primary key default gen_random_uuid(), tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, connection_ref uuid not null, provider_key text not null,
 provider_event_id text not null check(char_length(trim(provider_event_id)) between 1 and 240),
 event_type text not null, event_version integer not null default 1 check(event_version>0),
 payload jsonb not null check(jsonb_typeof(payload)='object'), signature_verified boolean not null default false,
 status text not null default 'received' check(status in ('received','processing','processed','retry','dead_letter','ignored')),
 attempts integer not null default 0 check(attempts between 0 and 1000), next_attempt_at timestamptz not null default now(),
 last_error text, received_at timestamptz not null default now(), processed_at timestamptz, dead_lettered_at timestamptz,
 unique(connection_ref,provider_event_id), unique(tenant_kind,tenant_id,id),
 foreign key(tenant_kind,tenant_id,connection_ref) references public.integration_engine_connections(tenant_kind,tenant_id,id) on delete cascade
);
create index if not exists integration_engine_inbox_due_idx on public.integration_engine_inbox(next_attempt_at,received_at) where status in ('received','retry');
create index if not exists integration_engine_inbox_tenant_idx on public.integration_engine_inbox(tenant_kind,tenant_id,received_at desc);

create table if not exists public.integration_engine_outbox (
 id uuid primary key default gen_random_uuid(), tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, connection_ref uuid not null, aggregate_type text not null, aggregate_id uuid not null,
 event_key text not null, event_type text not null, event_version integer not null default 1 check(event_version>0),
 payload jsonb not null default '{}'::jsonb check(jsonb_typeof(payload)='object'),
 status text not null default 'queued' check(status in ('queued','processing','sent','retry','dead_letter','blocked')),
 attempts integer not null default 0 check(attempts between 0 and 1000), next_attempt_at timestamptz not null default now(),
 last_error text, created_at timestamptz not null default now(), sent_at timestamptz,
 unique(connection_ref,aggregate_type,aggregate_id,event_key),
 foreign key(tenant_kind,tenant_id,connection_ref) references public.integration_engine_connections(tenant_kind,tenant_id,id) on delete cascade
);
create index if not exists integration_engine_outbox_due_idx on public.integration_engine_outbox(next_attempt_at,created_at) where status in ('queued','retry');

create table if not exists public.integration_engine_circuit_breakers (
 connection_ref uuid primary key references public.integration_engine_connections(id) on delete cascade,
 state text not null default 'closed' check(state in ('closed','open','half_open')),
 failure_count integer not null default 0 check(failure_count>=0), opened_at timestamptz, next_probe_at timestamptz,
 last_failure text, updated_at timestamptz not null default now()
);
create table if not exists public.integration_engine_activity_logs (
 id bigint generated always as identity primary key, tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, connection_ref uuid, event_type text not null,
 status text not null check(status in ('success','warning','error','pending','blocked')),
 message text not null, details jsonb not null default '{}'::jsonb check(jsonb_typeof(details)='object'),
 actor_user_id uuid references auth.users(id) on delete set null, created_at timestamptz not null default now(),
 foreign key(tenant_kind,tenant_id,connection_ref) references public.integration_engine_connections(tenant_kind,tenant_id,id) on delete cascade
);
create index if not exists integration_engine_activity_recent_idx on public.integration_engine_activity_logs(tenant_kind,tenant_id,created_at desc);
create table if not exists public.integration_engine_reconciliation_runs (
 id uuid primary key default gen_random_uuid(), tenant_kind text not null check(tenant_kind in ('hotel','restaurant')),
 tenant_id uuid not null, connection_ref uuid not null, reconciliation_type text not null,
 status text not null default 'queued' check(status in ('queued','running','completed','failed')),
 started_at timestamptz, completed_at timestamptz, result jsonb not null default '{}'::jsonb check(jsonb_typeof(result)='object'),
 created_at timestamptz not null default now(),
 foreign key(tenant_kind,tenant_id,connection_ref) references public.integration_engine_connections(tenant_kind,tenant_id,id) on delete cascade
);

alter table public.integration_engine_connections enable row level security;
alter table public.integration_engine_credentials enable row level security;
alter table public.integration_engine_inbox enable row level security;
alter table public.integration_engine_outbox enable row level security;
alter table public.integration_engine_circuit_breakers enable row level security;
alter table public.integration_engine_activity_logs enable row level security;
alter table public.integration_engine_reconciliation_runs enable row level security;
revoke all on public.integration_engine_connections,public.integration_engine_credentials,public.integration_engine_inbox,public.integration_engine_outbox,public.integration_engine_circuit_breakers,public.integration_engine_activity_logs,public.integration_engine_reconciliation_runs from anon,authenticated;
grant all on public.integration_engine_connections,public.integration_engine_credentials,public.integration_engine_inbox,public.integration_engine_outbox,public.integration_engine_circuit_breakers,public.integration_engine_activity_logs,public.integration_engine_reconciliation_runs to service_role;
grant select on public.integration_engine_connections,public.integration_engine_inbox,public.integration_engine_outbox,public.integration_engine_circuit_breakers,public.integration_engine_activity_logs,public.integration_engine_reconciliation_runs to authenticated;
create policy integration_engine_connections_admin_read on public.integration_engine_connections for select to authenticated using ((tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_inbox_admin_read on public.integration_engine_inbox for select to authenticated using ((tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_outbox_admin_read on public.integration_engine_outbox for select to authenticated using ((tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_breaker_admin_read on public.integration_engine_circuit_breakers for select to authenticated using (exists(select 1 from public.integration_engine_connections c where c.id=connection_ref and ((c.tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=c.tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (c.tenant_kind='hotel' and public.has_hotel_admin_access(c.tenant_id)))));
create policy integration_engine_activity_admin_read on public.integration_engine_activity_logs for select to authenticated using ((tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_reconciliation_admin_read on public.integration_engine_reconciliation_runs for select to authenticated using ((tenant_kind='restaurant' and exists(select 1 from public.restaurant_memberships rm where rm.restaurant_id=tenant_id and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager'))) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));

create or replace function public.integration_engine_claim_inbox(p_limit integer default 50)
returns setof public.integration_engine_inbox language plpgsql security definer set search_path=''
as $$
begin
 return query
 with picked as (
  select id from public.integration_engine_inbox
   where status in ('received','retry') and next_attempt_at<=now()
   order by next_attempt_at,received_at for update skip locked
   limit greatest(1,least(coalesce(p_limit,50),200))
 ), claimed as (
  update public.integration_engine_inbox i set status='processing',attempts=i.attempts+1
   from picked where i.id=picked.id returning i.*
 ) select * from claimed;
end; $$;
create or replace function public.integration_engine_finish_inbox(p_event_id uuid,p_success boolean,p_error text default null,p_ignore boolean default false) returns jsonb language plpgsql security definer set search_path='' as $$
declare e public.integration_engine_inbox%rowtype;
begin update public.integration_engine_inbox set status=case when p_success and p_ignore then 'ignored' when p_success then 'processed' when attempts>=8 then 'dead_letter' else 'retry' end, processed_at=case when p_success then now() else null end, dead_lettered_at=case when not p_success and attempts>=8 then now() else null end, last_error=case when p_success then null else left(coalesce(p_error,'Integration event failed'),1000) end, next_attempt_at=case when p_success then next_attempt_at else now()+make_interval(secs=>least(21600,30*(2^least(attempts,9))::integer)) end where id=p_event_id and status='processing' returning * into e; if not found then raise exception 'Integration inbox event is not processing' using errcode='55000'; end if; return jsonb_build_object('id',e.id,'status',e.status,'attempts',e.attempts,'next_attempt_at',e.next_attempt_at); end; $$;
create or replace function public.integration_engine_claim_outbox(p_limit integer default 50)
returns setof public.integration_engine_outbox language plpgsql security definer set search_path=''
as $$
begin
 return query
 with picked as (
  select o.id from public.integration_engine_outbox o
   left join public.integration_engine_circuit_breakers b on b.connection_ref=o.connection_ref
   join public.integration_engine_connections c on c.id=o.connection_ref
   where o.status in ('queued','retry') and o.next_attempt_at<=now()
    and c.connection_status='active' and (b.state is distinct from 'open' or b.next_probe_at<=now())
   order by o.next_attempt_at,o.created_at for update of o skip locked
   limit greatest(1,least(coalesce(p_limit,50),200))
 ), claimed as (
  update public.integration_engine_outbox o set status='processing',attempts=o.attempts+1
   from picked where o.id=picked.id returning o.*
 ), probe as (
  update public.integration_engine_circuit_breakers b set state='half_open',updated_at=now()
   from claimed c where b.connection_ref=c.connection_ref and b.state='open' and b.next_probe_at<=now()
   returning b.connection_ref
 ) select * from claimed;
end; $$;
create or replace function public.integration_engine_finish_outbox(p_job_id uuid,p_success boolean,p_error text default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.integration_engine_outbox%rowtype;
begin
 update public.integration_engine_outbox set status=case when p_success then 'sent' when attempts>=8 then 'dead_letter' else 'retry' end,sent_at=case when p_success then now() else null end,last_error=case when p_success then null else left(coalesce(p_error,'Provider delivery failed'),1000) end,next_attempt_at=case when p_success then next_attempt_at else now()+make_interval(secs=>least(21600,30*(2^least(attempts,9))::integer)) end where id=p_job_id and status='processing' returning * into o;
 if not found then raise exception 'Integration outbox item is not processing' using errcode='55000'; end if;
 insert into public.integration_engine_circuit_breakers(connection_ref) values(o.connection_ref) on conflict(connection_ref) do nothing;
 if p_success then
  update public.integration_engine_circuit_breakers set state='closed',failure_count=0,opened_at=null,next_probe_at=null,last_failure=null,updated_at=now() where connection_ref=o.connection_ref;
  update public.integration_engine_connections set last_success_at=now(),last_error=null,updated_at=now() where id=o.connection_ref;
 else
  update public.integration_engine_circuit_breakers set failure_count=failure_count+1,state=case when failure_count+1>=5 then 'open' else state end,opened_at=case when failure_count+1>=5 then now() else opened_at end,next_probe_at=case when failure_count+1>=5 then now()+interval '5 minutes' else next_probe_at end,last_failure=left(coalesce(p_error,'Provider delivery failed'),1000),updated_at=now() where connection_ref=o.connection_ref;
  update public.integration_engine_connections set last_error=left(coalesce(p_error,'Provider delivery failed'),1000),connection_status=case when o.attempts>=8 then 'error' else connection_status end,updated_at=now() where id=o.connection_ref;
 end if;
 return jsonb_build_object('id',o.id,'status',o.status,'attempts',o.attempts);
end; $$;
revoke all on function public.integration_engine_claim_inbox(integer) from public,anon,authenticated;
revoke all on function public.integration_engine_finish_inbox(uuid,boolean,text,boolean) from public,anon,authenticated;
revoke all on function public.integration_engine_claim_outbox(integer) from public,anon,authenticated;
revoke all on function public.integration_engine_finish_outbox(uuid,boolean,text) from public,anon,authenticated;
grant execute on function public.integration_engine_claim_inbox(integer) to service_role;
grant execute on function public.integration_engine_finish_inbox(uuid,boolean,text,boolean) to service_role;
grant execute on function public.integration_engine_claim_outbox(integer) to service_role;
grant execute on function public.integration_engine_finish_outbox(uuid,boolean,text) to service_role;
commit;
notify pgrst,'reload schema';

-- Register existing Hotel Channel Manager and Delivery connections in the same engine.
insert into public.integration_engine_connections(connection_kind,connection_id,tenant_kind,tenant_id,provider_key,connection_status,adapter_version)
select 'hotel_channel',h.id,'hotel',h.hotel_id,h.provider,
 case when h.status='connected' then 'active' when h.status='error' then 'error' when h.status='disconnected' then 'disconnected' else 'pending' end,
 'v1'
from public.hotel_channel_connections h
on conflict(connection_kind,connection_id) do update set tenant_id=excluded.tenant_id,provider_key=excluded.provider_key,
 connection_status=excluded.connection_status,updated_at=now();

insert into public.integration_engine_connections(connection_kind,connection_id,tenant_kind,tenant_id,provider_key,connection_status,adapter_version)
select 'delivery_partner',d.id,'restaurant',d.restaurant_id,d.provider_key,
 case when d.connection_status='active' then 'active' when d.connection_status='paused' then 'paused'
 when d.connection_status='error' then 'error' when d.connection_status='disconnected' then 'disconnected' else 'pending' end,
 coalesce(d.adapter_version,'v1')
from public.delivery_partner_connections d
on conflict(connection_kind,connection_id) do update set tenant_id=excluded.tenant_id,provider_key=excluded.provider_key,
 connection_status=excluded.connection_status,updated_at=now();

create or replace function public.integration_engine_sync_connection_registry()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_kind text; v_tenant_kind text; v_tenant_id uuid; v_provider text; v_status text; v_version text;
begin
 if tg_table_name='hotel_channel_connections' then
  v_kind:='hotel_channel'; v_tenant_kind:='hotel'; v_tenant_id:=new.hotel_id; v_provider:=new.provider;
  v_status:=case when new.status='connected' then 'active' when new.status='error' then 'error' when new.status='disconnected' then 'disconnected' else 'pending' end;
  v_version:='v1';
 else
  v_kind:='delivery_partner'; v_tenant_kind:='restaurant'; v_tenant_id:=new.restaurant_id; v_provider:=new.provider_key;
  v_status:=new.connection_status; v_version:=coalesce(new.adapter_version,'v1');
 end if;
 insert into public.integration_engine_connections(connection_kind,connection_id,tenant_kind,tenant_id,provider_key,connection_status,adapter_version,updated_at)
 values(v_kind,new.id,v_tenant_kind,v_tenant_id,v_provider,v_status,v_version,now())
 on conflict(connection_kind,connection_id) do update set tenant_id=excluded.tenant_id,provider_key=excluded.provider_key,
  connection_status=excluded.connection_status,adapter_version=excluded.adapter_version,updated_at=now();
 return new;
end; $$;
drop trigger if exists hotel_channel_engine_registry_sync on public.hotel_channel_connections;
create trigger hotel_channel_engine_registry_sync after insert or update of status,provider on public.hotel_channel_connections
 for each row execute function public.integration_engine_sync_connection_registry();
drop trigger if exists delivery_partner_engine_registry_sync on public.delivery_partner_connections;
create trigger delivery_partner_engine_registry_sync after insert or update of connection_status,provider_key,adapter_version on public.delivery_partner_connections
 for each row execute function public.integration_engine_sync_connection_registry();

-- Reuse the existing HCM encrypted credential store by mirroring ciphertext into the common vault.
insert into public.integration_engine_credentials(tenant_kind,tenant_id,connection_ref,ciphertext,nonce,key_version,updated_at)
select 'hotel',h.hotel_id,e.id,c.ciphertext,c.nonce,c.key_version,c.updated_at
from public.integration_credentials c
join public.hotel_channel_connections h on h.id=c.connection_id and h.hotel_id=c.hotel_id
join public.integration_engine_connections e on e.connection_kind='hotel_channel' and e.connection_id=h.id
on conflict(connection_ref) do update set ciphertext=excluded.ciphertext,nonce=excluded.nonce,key_version=excluded.key_version,updated_at=excluded.updated_at;

create or replace function public.integration_engine_mirror_hotel_credentials()
returns trigger language plpgsql security definer set search_path='' as $$
declare e public.integration_engine_connections%rowtype;
begin
 select * into e from public.integration_engine_connections
  where connection_kind='hotel_channel' and connection_id=new.connection_id and tenant_kind='hotel' and tenant_id=new.hotel_id;
 if found then
  insert into public.integration_engine_credentials(tenant_kind,tenant_id,connection_ref,ciphertext,nonce,key_version,updated_at)
  values('hotel',new.hotel_id,e.id,new.ciphertext,new.nonce,new.key_version,new.updated_at)
  on conflict(connection_ref) do update set ciphertext=excluded.ciphertext,nonce=excluded.nonce,key_version=excluded.key_version,updated_at=excluded.updated_at;
 end if;
 return new;
end; $$;
drop trigger if exists hotel_credentials_shared_engine_mirror on public.integration_credentials;
create trigger hotel_credentials_shared_engine_mirror after insert or update on public.integration_credentials
 for each row execute function public.integration_engine_mirror_hotel_credentials();

alter table public.delivery_partner_connections drop constraint if exists delivery_partner_connections_provider_key_check;
alter table public.delivery_partner_connections add constraint delivery_partner_connections_provider_key_check
 check(provider_key in ('swiggy','zomato','funtastik_direct','other'));

-- Delivery status changes enter the shared provider outbox. The older delivery outbox remains
-- a read-compatible projection for the existing workspace, not a second dispatch worker.
create or replace function public.integration_engine_enqueue_delivery_status()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_status text; v_link record;
begin
 if new.status is not distinct from old.status then return new; end if;
 v_status:=case new.status when 'confirmed' then 'accepted' when 'preparing' then 'preparing'
  when 'ready' then 'ready' when 'picked_up' then 'picked_up' when 'delivered' then 'delivered'
  when 'cancelled' then 'cancelled' else null end;
 if v_status is null then return new; end if;
 for v_link in
  select l.connection_id,l.provider_order_id,e.id as connection_ref
   from public.delivery_marketplace_order_links l
   join public.integration_engine_connections e
    on e.connection_kind='delivery_partner' and e.connection_id=l.connection_id
     and e.tenant_kind='restaurant' and e.tenant_id=l.restaurant_id
   where l.restaurant_id=new.restaurant_id and l.delivery_order_id=new.id
 loop
  insert into public.integration_engine_outbox(tenant_kind,tenant_id,connection_ref,aggregate_type,aggregate_id,
   event_key,event_type,event_version,payload)
  values('restaurant',new.restaurant_id,v_link.connection_ref,'delivery_order',new.id,
   'status:'||new.status,'delivery.order_status_changed',1,
   jsonb_build_object('delivery_order_id',new.id,'provider_order_id',v_link.provider_order_id,'status',v_status))
  on conflict(connection_ref,aggregate_type,aggregate_id,event_key) do update
   set status='queued',attempts=0,next_attempt_at=now(),last_error=null,sent_at=null,payload=excluded.payload;
 end loop;
 return new;
end; $$;
drop trigger if exists delivery_status_shared_integration_outbox on public.delivery_orders;
create trigger delivery_status_shared_integration_outbox after update of status on public.delivery_orders
 for each row execute function public.integration_engine_enqueue_delivery_status();
revoke all on function public.integration_engine_enqueue_delivery_status() from public,anon,authenticated;

-- Hotel inventory availability changes use the same outbox transport and worker claims.
create or replace function public.integration_engine_enqueue_hotel_availability()
returns trigger language plpgsql security definer set search_path='' as $$
declare d date; v_mapping record;
begin
 if tg_op='UPDATE' then
  for d in select generate_series(old.check_in_date,old.check_out_date-1,interval '1 day')::date loop
   for v_mapping in
    select distinct e.id as connection_ref,e.tenant_id,hm.room_type_id
     from public.hotel_channel_room_mappings hm
     join public.integration_engine_connections e
      on e.connection_kind='hotel_channel' and e.connection_id=hm.connection_id
       and e.tenant_kind='hotel' and e.tenant_id=hm.hotel_id
     where hm.hotel_id=old.hotel_id and hm.room_type_id=old.room_type_id
   loop
    insert into public.integration_engine_outbox(tenant_kind,tenant_id,connection_ref,aggregate_type,aggregate_id,event_key,event_type,event_version,payload)
    values('hotel',v_mapping.tenant_id,v_mapping.connection_ref,'hotel_room_type_availability',v_mapping.room_type_id,
     'availability:'||d::text,'hotel.availability_changed',1,jsonb_build_object('room_type_id',v_mapping.room_type_id,'stay_date',d,'reason','reservation_changed'))
    on conflict(connection_ref,aggregate_type,aggregate_id,event_key) do update
     set status='queued',attempts=0,next_attempt_at=now(),last_error=null,sent_at=null,payload=excluded.payload;
   end loop;
  end loop;
 end if;
 if new.status in ('pending','confirmed','checked_in') then
  for d in select generate_series(new.check_in_date,new.check_out_date-1,interval '1 day')::date loop
   for v_mapping in
    select distinct e.id as connection_ref,e.tenant_id,hm.room_type_id
     from public.hotel_channel_room_mappings hm
     join public.integration_engine_connections e
      on e.connection_kind='hotel_channel' and e.connection_id=hm.connection_id
       and e.tenant_kind='hotel' and e.tenant_id=hm.hotel_id
     where hm.hotel_id=new.hotel_id and hm.room_type_id=new.room_type_id
   loop
    insert into public.integration_engine_outbox(tenant_kind,tenant_id,connection_ref,aggregate_type,aggregate_id,event_key,event_type,event_version,payload)
    values('hotel',v_mapping.tenant_id,v_mapping.connection_ref,'hotel_room_type_availability',v_mapping.room_type_id,
     'availability:'||d::text,'hotel.availability_changed',1,jsonb_build_object('room_type_id',v_mapping.room_type_id,'stay_date',d,'reason','reservation_changed'))
    on conflict(connection_ref,aggregate_type,aggregate_id,event_key) do update
     set status='queued',attempts=0,next_attempt_at=now(),last_error=null,sent_at=null,payload=excluded.payload;
   end loop;
  end loop;
 end if;
 return new;
end; $$;
drop trigger if exists hotel_availability_shared_integration_outbox on public.hotel_reservations;
create trigger hotel_availability_shared_integration_outbox
 after insert or update of status,check_in_date,check_out_date,rooms_count,room_type_id
 on public.hotel_reservations for each row execute function public.integration_engine_enqueue_hotel_availability();
revoke all on function public.integration_engine_enqueue_hotel_availability() from public,anon,authenticated;
