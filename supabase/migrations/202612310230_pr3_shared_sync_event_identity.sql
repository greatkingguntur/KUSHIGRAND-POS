-- Preserve the originating outbox identity in the ordered cloud feed so LAN
-- and cloud deliveries of the same event resolve to one durable inbox receipt.
begin;

alter table public.cloud_change_events
  add column if not exists source_idempotency_key text;

update public.cloud_change_events c
   set source_idempotency_key = r.idempotency_key
  from public.sync_operation_receipts r
 where r.restaurant_id = c.restaurant_id
   and r.device_id = c.source_device_id
   and r.response ->> 'change_id' = c.id::text
   and c.source_idempotency_key is null;

create unique index if not exists cloud_change_events_origin_identity_idx
  on public.cloud_change_events (restaurant_id, source_device_id, source_idempotency_key)
  where source_idempotency_key is not null;

create or replace function public.attach_sync_event_identity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.response is distinct from old.response
     and new.response ? 'change_id'
     and new.response ? 'sequence_id' then
    update public.cloud_change_events
       set source_idempotency_key = new.idempotency_key
     where restaurant_id = new.restaurant_id
       and source_device_id = new.device_id
       and id = (new.response ->> 'change_id')::uuid
       and (source_idempotency_key is null or source_idempotency_key = new.idempotency_key);
  end if;
  return new;
end;
$$;

drop trigger if exists sync_receipt_attach_event_identity on public.sync_operation_receipts;
create trigger sync_receipt_attach_event_identity
  after update of response on public.sync_operation_receipts
  for each row execute function public.attach_sync_event_identity();

create or replace function public.read_cloud_changes(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_after_sequence_id bigint default 0,
  p_limit integer default 100
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_changes jsonb;
  v_next_cursor bigint;
  v_count integer;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_device_id is null
     or p_after_sequence_id is null or p_after_sequence_id < 0
     or p_limit is null or p_limit < 1 or p_limit > 200 then
    raise exception 'Invalid cloud change-feed request' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.restaurant_memberships m
    join public.restaurants r on r.id = m.restaurant_id
    where m.restaurant_id = p_restaurant_id and m.user_id = p_actor_user_id
      and m.status = 'active' and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.pos_devices d
    where d.id = p_device_id and d.restaurant_id = p_restaurant_id
      and d.status = 'active'
  ) then
    raise exception 'Active POS device required' using errcode = '42501';
  end if;
  if not public.pos_sync_actor_allowed(p_restaurant_id, p_device_id, p_actor_user_id) then
    raise exception 'Active registered device membership and role required' using errcode = '42501';
  end if;

  with page as (
    select c.sequence_id, c.id, c.source_device_id, c.source_idempotency_key as idempotency_key,
           c.entity_type, c.entity_id, c.operation, c.schema_version, c.payload, c.created_at
      from public.cloud_change_events c
     where c.restaurant_id = p_restaurant_id
       and c.sequence_id > p_after_sequence_id
     order by c.sequence_id
     limit p_limit
  )
  select coalesce(jsonb_agg(to_jsonb(page) order by page.sequence_id), '[]'::jsonb),
         max(page.sequence_id), count(*)::integer
    into v_changes, v_next_cursor, v_count
    from page;

  update public.pos_devices set last_seen_at = now(), updated_at = now()
   where id = p_device_id and restaurant_id = p_restaurant_id;
  return jsonb_build_object(
    'changes', v_changes,
    'next_cursor', coalesce(v_next_cursor, p_after_sequence_id),
    'has_more', v_count = p_limit,
    'count', v_count
  );
end;
$$;

revoke all on function public.attach_sync_event_identity() from public, anon, authenticated;
revoke all on function public.read_cloud_changes(uuid,uuid,uuid,bigint,integer) from public, anon, authenticated;
grant execute on function public.read_cloud_changes(uuid,uuid,uuid,bigint,integer) to service_role;
commit;
