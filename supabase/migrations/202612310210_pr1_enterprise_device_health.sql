-- PR1: owner-facing enterprise device and synchronization health snapshot.
begin;

create index if not exists pos_devices_restaurant_last_seen_idx
  on public.pos_devices(restaurant_id, last_seen_at desc);

create index if not exists pos_offline_sync_batches_restaurant_status_idx
  on public.pos_offline_sync_batches(restaurant_id, status, received_at desc);

create index if not exists pos_offline_sync_conflicts_restaurant_open_idx
  on public.pos_offline_sync_conflicts(restaurant_id, created_at desc)
  where resolution is null;

create or replace function public.get_enterprise_health_snapshot(
  p_restaurant_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_devices jsonb;
  v_device_count integer;
  v_online_count integer;
  v_pending_count integer;
  v_revoked_count integer;
  v_sync jsonb;
  v_conflicts integer;
  v_audit_24h integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;

  select
    coalesce(jsonb_agg(
      jsonb_build_object(
        'id', d.id,
        'display_name', d.display_name,
        'app_role', d.app_role,
        'platform', d.platform,
        'app_version', d.app_version,
        'status', d.status,
        'last_seen_at', d.last_seen_at,
        'connection_status', case
          when d.status <> 'active' then d.status
          when d.last_seen_at is not null and d.last_seen_at >= now() - interval '5 minutes' then 'online'
          else 'offline'
        end
      ) order by d.last_seen_at desc nulls last, d.created_at desc
    ), '[]'::jsonb),
    count(*)::integer,
    count(*) filter (where d.status='active' and d.last_seen_at >= now()-interval '5 minutes')::integer,
    count(*) filter (where d.status='pending')::integer,
    count(*) filter (where d.status='revoked')::integer
  into v_devices, v_device_count, v_online_count, v_pending_count, v_revoked_count
  from public.pos_devices d
  where d.restaurant_id=p_restaurant_id;

  select jsonb_build_object(
    'queued', count(*) filter (where b.status='queued'),
    'processing', count(*) filter (where b.status='processing'),
    'accepted', count(*) filter (where b.status='accepted'),
    'partial', count(*) filter (where b.status='partial'),
    'conflict', count(*) filter (where b.status='conflict'),
    'failed', count(*) filter (where b.status='failed'),
    'last_received_at', max(b.received_at),
    'last_processed_at', max(b.processed_at)
  )
  into v_sync
  from public.pos_offline_sync_batches b
  where b.restaurant_id=p_restaurant_id;

  select count(*)::integer into v_conflicts
  from public.pos_offline_sync_conflicts c
  where c.restaurant_id=p_restaurant_id and c.resolution is null;

  select count(*)::integer into v_audit_24h
  from public.audit_events a
  where a.restaurant_id=p_restaurant_id
    and a.created_at >= now()-interval '24 hours';

  return jsonb_build_object(
    'generated_at', now(),
    'devices', v_devices,
    'device_summary', jsonb_build_object(
      'total', coalesce(v_device_count,0),
      'online', coalesce(v_online_count,0),
      'pending', coalesce(v_pending_count,0),
      'revoked', coalesce(v_revoked_count,0),
      'offline', greatest(coalesce(v_device_count,0)-coalesce(v_online_count,0)-coalesce(v_pending_count,0)-coalesce(v_revoked_count,0),0)
    ),
    'sync', coalesce(v_sync, '{}'::jsonb),
    'open_conflicts', coalesce(v_conflicts,0),
    'audit_events_last_24h', coalesce(v_audit_24h,0)
  );
end;
$$;

revoke all on function public.get_enterprise_health_snapshot(uuid) from public, anon;
grant execute on function public.get_enterprise_health_snapshot(uuid) to authenticated;

comment on function public.get_enterprise_health_snapshot(uuid) is
  'Returns tenant-scoped device presence, sync batch health, unresolved conflicts and recent audit counts for owner/manager monitoring.';

commit;
