-- Bounded, tenant-scoped cloud change-feed reads for trusted API only.
-- The returned sequence cursor supports ordered replay after local transaction commit.
begin;

create or replace function public.read_cloud_changes(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_after_sequence_id bigint default 0,
  p_limit integer default 100
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_changes jsonb;
  v_next_cursor bigint;
  v_count integer;
  v_has_more boolean;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_device_id is null then
    raise exception 'Actor, restaurant and device are required' using errcode = '22023';
  end if;
  if p_after_sequence_id is null or p_after_sequence_id < 0 then
    raise exception 'Cursor must be a non-negative sequence ID' using errcode = '22023';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 200 then
    raise exception 'Page size must be between 1 and 200' using errcode = '22023';
  end if;

  if not exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = p_actor_user_id
       and m.status = 'active'
       and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.pos_devices d
     where d.id = p_device_id
       and d.restaurant_id = p_restaurant_id
       and d.status = 'active'
  ) then
    raise exception 'Active POS device required' using errcode = '42501';
  end if;

  with candidates as (
    select c.sequence_id, c.id, c.entity_type, c.entity_id,
           c.operation, c.schema_version, c.payload, c.created_at,
           row_number() over (order by c.sequence_id) as page_row
      from public.cloud_change_events c
     where c.restaurant_id = p_restaurant_id
       and c.sequence_id > p_after_sequence_id
     order by c.sequence_id
     limit p_limit + 1
  ),
  page as (
    select * from candidates where page_row <= p_limit
  )
  select coalesce(jsonb_agg(to_jsonb(page) order by page.sequence_id), '[]'::jsonb),
         max(page.sequence_id),
         count(*)::integer,
         (select count(*) > p_limit from candidates)
    into v_changes, v_next_cursor, v_count, v_has_more
    from page;

  update public.pos_devices
     set last_seen_at = now(), updated_at = now()
   where id = p_device_id and restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'changes', v_changes,
    'next_cursor', coalesce(v_next_cursor, p_after_sequence_id),
    'has_more', coalesce(v_has_more, false),
    'count', v_count
  );
end;
$$;

revoke all on function public.read_cloud_changes(uuid, uuid, uuid, bigint, integer) from public, anon, authenticated;
grant execute on function public.read_cloud_changes(uuid, uuid, uuid, bigint, integer) to service_role;

commit;
