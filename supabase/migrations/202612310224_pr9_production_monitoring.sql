begin;

create table if not exists public.production_diagnostic_events (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid,
 user_id uuid references auth.users(id) on delete set null,
 source text not null check(source in ('android','flutter_web','website','edge_function','sync','integration')),
 app_version text not null default 'unknown' check(char_length(app_version)<=80),
 platform text not null default 'unknown' check(char_length(platform)<=40),
 severity text not null default 'error' check(severity in ('info','warning','error','fatal')),
 event_code text not null check(char_length(event_code) between 1 and 120),
 fingerprint text not null check(char_length(fingerprint) between 8 and 128),
 safe_message text not null default '' check(char_length(safe_message)<=500),
 occurred_at timestamptz not null default now(),
 received_at timestamptz not null default now(),
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),
 constraint production_diagnostic_restaurant_fk foreign key(restaurant_id) references public.restaurants(id) on delete cascade
);
create index if not exists production_diagnostic_recent_idx on public.production_diagnostic_events(received_at desc);
create index if not exists production_diagnostic_tenant_recent_idx on public.production_diagnostic_events(restaurant_id,received_at desc);
create index if not exists production_diagnostic_fingerprint_idx on public.production_diagnostic_events(fingerprint,received_at desc);
alter table public.production_diagnostic_events enable row level security;
revoke all on public.production_diagnostic_events from anon,authenticated;
grant select on public.production_diagnostic_events to authenticated;
grant all on public.production_diagnostic_events to service_role;
drop policy if exists production_diagnostic_admin_read on public.production_diagnostic_events;
create policy production_diagnostic_admin_read on public.production_diagnostic_events for select to authenticated
 using (restaurant_id is not null and exists(
  select 1 from public.restaurant_memberships rm
  where rm.restaurant_id=production_diagnostic_events.restaurant_id
   and rm.user_id=auth.uid() and rm.status='active' and rm.role in ('owner','manager')
 ));

create or replace function public.production_health_snapshot(p_restaurant_id uuid,p_hours integer default 24)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare v_result jsonb;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'owner_or_manager_access_required' using errcode='42501';
 end if;
 if p_hours is null or p_hours<1 or p_hours>168 then raise exception 'hours_must_be_1_to_168' using errcode='22023'; end if;
 select jsonb_build_object(
  'restaurant_id',p_restaurant_id,'window_hours',p_hours,'generated_at',now(),
  'diagnostics',jsonb_build_object(
   'total',count(*),
   'errors',count(*) filter(where severity in ('error','fatal')),
   'fatal',count(*) filter(where severity='fatal'),
   'by_source',coalesce((select jsonb_object_agg(source,n) from
    (select source,count(*) n from public.production_diagnostic_events
     where restaurant_id=p_restaurant_id and received_at>=now()-make_interval(hours=>p_hours)
     group by source) s),'{}'::jsonb),
   'top_fingerprints',coalesce((select jsonb_agg(jsonb_build_object('fingerprint',fingerprint,'count',n,'latest',latest) order by n desc)
    from (select fingerprint,count(*) n,max(received_at) latest from public.production_diagnostic_events
     where restaurant_id=p_restaurant_id and received_at>=now()-make_interval(hours=>p_hours)
     group by fingerprint order by count(*) desc limit 10) f),'[]'::jsonb)
  ),
  'integrations',jsonb_build_object(
   'connections',coalesce((select count(*) from public.integration_engine_connections c
    where c.tenant_kind='restaurant' and c.tenant_id=p_restaurant_id),0),
   'active',coalesce((select count(*) from public.integration_engine_connections c
    where c.tenant_kind='restaurant' and c.tenant_id=p_restaurant_id and c.connection_status='active'),0),
   'failed_connections',coalesce((select count(*) from public.integration_engine_connections c
    where c.tenant_kind='restaurant' and c.tenant_id=p_restaurant_id and c.connection_status='error'),0),
   'inbox_pending',coalesce((select count(*) from public.integration_engine_inbox i
    where i.tenant_kind='restaurant' and i.tenant_id=p_restaurant_id and i.status in ('received','retry','processing')),0),
   'inbox_dead_letter',coalesce((select count(*) from public.integration_engine_inbox i
    where i.tenant_kind='restaurant' and i.tenant_id=p_restaurant_id and i.status='dead_letter'),0),
   'outbox_pending',coalesce((select count(*) from public.integration_engine_outbox o
    where o.tenant_kind='restaurant' and o.tenant_id=p_restaurant_id and o.status in ('queued','retry','processing')),0),
   'outbox_dead_letter',coalesce((select count(*) from public.integration_engine_outbox o
    where o.tenant_kind='restaurant' and o.tenant_id=p_restaurant_id and o.status='dead_letter'),0),
   'open_circuits',coalesce((select count(*) from public.integration_engine_circuit_breakers b
    join public.integration_engine_connections c on c.id=b.connection_ref
    where c.tenant_kind='restaurant' and c.tenant_id=p_restaurant_id and b.state='open'),0)
  )
 ) into v_result
 from public.production_diagnostic_events e
 where e.restaurant_id=p_restaurant_id and e.received_at>=now()-make_interval(hours=>p_hours);
 return v_result;
end;
$$;
revoke all on function public.production_health_snapshot(uuid,integer) from public,anon;
grant execute on function public.production_health_snapshot(uuid,integer) to authenticated;

commit;
notify pgrst,'reload schema';
