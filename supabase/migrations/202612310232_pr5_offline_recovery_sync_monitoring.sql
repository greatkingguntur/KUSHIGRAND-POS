-- PR5: owner-facing offline recovery, sync health and conflict decisions.
begin;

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
  v_last_success timestamptz;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;

  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'display_name', d.display_name, 'app_role', d.app_role,
      'platform', d.platform, 'app_version', d.app_version, 'status', d.status,
      'last_seen_at', d.last_seen_at,
      'connection_status', case
        when d.status <> 'active' then d.status
        when d.last_seen_at is not null and d.last_seen_at >= now() - interval '5 minutes' then 'online'
        else 'offline' end
    ) order by d.last_seen_at desc nulls last, d.created_at desc), '[]'::jsonb),
    count(*)::integer,
    count(*) filter (where d.status='active' and d.last_seen_at >= now()-interval '5 minutes')::integer,
    count(*) filter (where d.status='pending')::integer,
    count(*) filter (where d.status='revoked')::integer
  into v_devices, v_device_count, v_online_count, v_pending_count, v_revoked_count
  from public.pos_devices d where d.restaurant_id=p_restaurant_id;

  select jsonb_build_object(
    'queued', count(*) filter (where b.status='queued'),
    'processing', count(*) filter (where b.status='processing'),
    'accepted', count(*) filter (where b.status='accepted'),
    'partial', count(*) filter (where b.status='partial'),
    'conflict', count(*) filter (where b.status='conflict'),
    'failed', count(*) filter (where b.status='failed'),
    'retry_due', count(*) filter (where b.status in ('queued','failed','partial') and (b.next_retry_at is null or b.next_retry_at<=now())),
    'retry_scheduled', count(*) filter (where b.next_retry_at>now()),
    'last_received_at', max(b.received_at),
    'last_processed_at', max(b.processed_at)
  )
  into v_sync
  from public.pos_offline_sync_batches b where b.restaurant_id=p_restaurant_id;

  select max(c.last_successful_sync_at) into v_last_success
  from public.pos_device_sync_cursors c where c.restaurant_id=p_restaurant_id;

  select count(*)::integer into v_conflicts
  from public.pos_offline_sync_conflicts c
  where c.restaurant_id=p_restaurant_id and c.resolution is null;

  select count(*)::integer into v_audit_24h
  from public.audit_events a
  where a.restaurant_id=p_restaurant_id and a.created_at>=now()-interval '24 hours';

  return jsonb_build_object(
    'generated_at',now(),
    'devices',v_devices,
    'device_summary',jsonb_build_object(
      'total',coalesce(v_device_count,0),'online',coalesce(v_online_count,0),
      'pending',coalesce(v_pending_count,0),'revoked',coalesce(v_revoked_count,0),
      'offline',greatest(coalesce(v_device_count,0)-coalesce(v_online_count,0)-coalesce(v_pending_count,0)-coalesce(v_revoked_count,0),0)
    ),
    'sync',coalesce(v_sync,'{}'::jsonb),
    'last_successful_sync_at',v_last_success,
    'open_conflicts',coalesce(v_conflicts,0),
    'audit_events_last_24h',coalesce(v_audit_24h,0)
  );
end;
$$;

create or replace function public.resolve_offline_sync_conflict(
  p_conflict_id uuid,
  p_resolution text,
  p_reason text
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conflict public.pos_offline_sync_conflicts%rowtype;
  v_reason text := nullif(trim(p_reason),'');
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='28000';
  end if;
  if p_resolution is null or p_resolution not in ('keep_server','discard_local') then
    raise exception 'Resolution must be keep_server or discard_local' using errcode='22023';
  end if;
  if v_reason is null or char_length(v_reason)>1000 then
    raise exception 'A resolution reason between 1 and 1000 characters is required' using errcode='22023';
  end if;

  select * into v_conflict
  from public.pos_offline_sync_conflicts
  where id=p_conflict_id
  for update;
  if not found then
    raise exception 'Sync conflict not found' using errcode='P0002';
  end if;
  if not public.has_restaurant_role(v_conflict.restaurant_id,array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode='42501';
  end if;
  if v_conflict.resolution is not null then
    return false;
  end if;

  update public.pos_offline_sync_conflicts
  set resolution=p_resolution,resolved_by=auth.uid(),resolved_at=now()
  where id=p_conflict_id and resolution is null;

  if not found then return false; end if;

  insert into public.audit_events(restaurant_id,actor_user_id,device_id,action,entity_type,entity_id,details)
  values(v_conflict.restaurant_id,auth.uid(),v_conflict.device_id,
    'offline_sync_conflict_resolved','offline_sync_conflict',p_conflict_id::text,
    jsonb_build_object('resolution',p_resolution,'reason',v_reason,
      'conflict_type',v_conflict.conflict_type,'entity_type',v_conflict.entity_type,
      'entity_id',v_conflict.entity_id));
  return true;
end;
$$;

revoke all on function public.get_enterprise_health_snapshot(uuid) from public,anon;
grant execute on function public.get_enterprise_health_snapshot(uuid) to authenticated;
revoke all on function public.resolve_offline_sync_conflict(uuid,text,text) from public,anon;
grant execute on function public.resolve_offline_sync_conflict(uuid,text,text) to authenticated;

comment on function public.resolve_offline_sync_conflict(uuid,text,text) is
 'Owner/manager-only, audited decision to keep authoritative server state or discard the conflicting local proposal. It never replays a financial or business transaction.';

commit;
notify pgrst,'reload schema';
