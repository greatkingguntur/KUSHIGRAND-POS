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
create policy integration_engine_connections_admin_read on public.integration_engine_connections for select to authenticated using ((tenant_kind='restaurant' and public.has_restaurant_role(tenant_id,array['owner','manager'])) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_inbox_admin_read on public.integration_engine_inbox for select to authenticated using ((tenant_kind='restaurant' and public.has_restaurant_role(tenant_id,array['owner','manager'])) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_outbox_admin_read on public.integration_engine_outbox for select to authenticated using ((tenant_kind='restaurant' and public.has_restaurant_role(tenant_id,array['owner','manager'])) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_breaker_admin_read on public.integration_engine_circuit_breakers for select to authenticated using (exists(select 1 from public.integration_engine_connections c where c.id=connection_ref and ((c.tenant_kind='restaurant' and public.has_restaurant_role(c.tenant_id,array['owner','manager'])) or (c.tenant_kind='hotel' and public.has_hotel_admin_access(c.tenant_id))));
create policy integration_engine_activity_admin_read on public.integration_engine_activity_logs for select to authenticated using ((tenant_kind='restaurant' and public.has_restaurant_role(tenant_id,array['owner','manager'])) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));
create policy integration_engine_reconciliation_admin_read on public.integration_engine_reconciliation_runs for select to authenticated using ((tenant_kind='restaurant' and public.has_restaurant_role(tenant_id,array['owner','manager'])) or (tenant_kind='hotel' and public.has_hotel_admin_access(tenant_id)));

create or replace function public.integration_engine_claim_inbox(p_limit integer default 50) returns setof public.integration_engine_inbox language plpgsql security definer set search_path='' as $$
begin return query with picked as (select id from public.integration_engine_inbox where status in ('received','retry') and next_attempt_at<=now() order by next_attempt_at,received_at for update skip locked limit greatest(1,least(coalesce(p_limit,50),200))), claimed as (update public.integration_engine_inbox i set status='processing',attempts=i.attempts+1 from picked where i.id=picked.id returning i.*) select * from claimed; end; $$;
create or replace function public.integration_engine_finish_inbox(p_event_id uuid,p_success boolean,p_error text default null,p_ignore boolean default false) returns jsonb language plpgsql security definer set search_path='' as $$
declare e public.integration_engine_inbox%rowtype;
begin update public.integration_engine_inbox set status=case when p_success and p_ignore then 'ignored' when p_success then 'processed' when attempts>=8 then 'dead_letter' else 'retry' end, processed_at=case when p_success then now() else null end, dead_lettered_at=case when not p_success and attempts>=8 then now() else null end, last_error=case when p_success then null else left(coalesce(p_error,'Integration event failed'),1000) end, next_attempt_at=case when p_success then next_attempt_at else now()+make_interval(secs=>least(21600,30*(2^least(attempts,9))::integer)) end where id=p_event_id and status='processing' returning * into e; if not found then raise exception 'Integration inbox event is not processing' using errcode='55000'; end if; return jsonb_build_object('id',e.id,'status',e.status,'attempts',e.attempts,'next_attempt_at',e.next_attempt_at); end; $$;
create or replace function public.integration_engine_claim_outbox(p_limit integer default 50) returns setof public.integration_engine_outbox language plpgsql security definer set search_path='' as $$
begin return query with picked as (select o.id from public.integration_engine_outbox o left join public.integration_engine_circuit_breakers b on b.connection_ref=o.connection_ref join public.integration_engine_connections c on c.id=o.connection_ref where o.status in ('queued','retry') and o.next_attempt_at<=now() and c.connection_status='active' and coalesce(b.state,'closed')<>'open' order by o.next_attempt_at,o.created_at for update of o skip locked limit greatest(1,least(coalesce(p_limit,50),200))), claimed as (update public.integration_engine_outbox o set status='processing',attempts=o.attempts+1 from picked where o.id=picked.id returning o.*) select * from claimed; end; $$;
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
