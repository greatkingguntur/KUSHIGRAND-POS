-- Reliable, capability-neutral outbound status command queue.
-- A provider worker may deliver only after checking the selected partner's
-- approved status capabilities and authentication contract.
begin;

alter table public.online_order_outbox
  add column if not exists locked_at timestamptz,
  add column if not exists locked_by text,
  add column if not exists last_attempt_at timestamptz,
  add column if not exists completed_at timestamptz;

create unique index if not exists online_order_outbox_one_pending_status_per_order_uidx
  on public.online_order_outbox(restaurant_id,order_id)
  where action='update_order_status' and delivery_status in ('pending','processing','retrying');

create index if not exists online_order_outbox_claim_idx
  on public.online_order_outbox(next_attempt_at, created_at)
  where delivery_status in ('pending','retrying');

create or replace function public.request_online_order_status(
  p_restaurant_id uuid,
  p_order_id uuid,
  p_target_status text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_order public.online_orders%rowtype;
  v_outbox_id uuid;
  v_key text;
  v_allowed boolean := false;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager','cashier']) then
    raise exception 'Online order status permission required' using errcode = '42501';
  end if;
  if p_target_status is null or p_target_status not in ('accepted','rejected','preparing','ready','picked_up','completed','cancelled') then
    raise exception 'Unsupported target status' using errcode = '22023';
  end if;

  select o.* into v_order
    from public.online_orders o
   where o.restaurant_id = p_restaurant_id and o.id = p_order_id
   for update;
  if not found then
    raise exception 'Online order not found' using errcode = 'P0002';
  end if;

  v_key := 'online-order:' || p_order_id::text || ':status:' || p_target_status;
  select q.id into v_outbox_id from public.online_order_outbox q
   where q.restaurant_id=p_restaurant_id and q.idempotency_key=v_key;
  if v_outbox_id is not null then
    return v_outbox_id;
  end if;
  if exists (
    select 1 from public.online_order_outbox q
     where q.restaurant_id=p_restaurant_id and q.order_id=p_order_id
       and q.action='update_order_status'
       and q.delivery_status in ('pending','processing','retrying')
  ) then
    raise exception 'Another marketplace status update is awaiting confirmation' using errcode='55000';
  end if;

  v_allowed := case v_order.order_status
    when 'received' then p_target_status in ('accepted','rejected','cancelled')
    when 'accepted' then p_target_status in ('preparing','cancelled')
    when 'preparing' then p_target_status in ('ready','cancelled')
    when 'ready' then p_target_status in ('picked_up','cancelled')
    when 'picked_up' then p_target_status = 'completed'
    else false
  end;
  if not v_allowed then
    raise exception 'Invalid online order status transition: % -> %',
      v_order.order_status, p_target_status using errcode = '55000';
  end if;

  insert into public.online_order_outbox(
    restaurant_id, order_id, channel, action, idempotency_key, payload
  ) values (
    p_restaurant_id, p_order_id, v_order.channel, 'update_order_status',
    v_key, jsonb_build_object('target_status', p_target_status)
  )
  on conflict (restaurant_id, idempotency_key) do nothing
  returning id into v_outbox_id;

  if v_outbox_id is null then
    select id into v_outbox_id from public.online_order_outbox
     where restaurant_id = p_restaurant_id and idempotency_key = v_key;
    if v_order.order_status <> p_target_status then
      raise exception 'A status command with this idempotency key already exists' using errcode = '23505';
    end if;
    return v_outbox_id;
  end if;

  insert into public.online_order_events(
    restaurant_id, order_id, channel, event_type, direction,
    processing_status, payload, processed_at
  ) values (
    p_restaurant_id, p_order_id, v_order.channel, 'status_command_queued',
    'outbound', 'received',
    jsonb_build_object('from_status', v_order.order_status, 'target_status', p_target_status, 'outbox_id', v_outbox_id),
    now()
  );

  return v_outbox_id;
end;
$$;

create or replace function public.claim_online_order_outbox(
  p_worker_id text,
  p_batch_size integer default 20
)
returns table(
  id uuid,
  restaurant_id uuid,
  order_id uuid,
  channel text,
  action text,
  idempotency_key text,
  payload jsonb,
  attempt_count integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Trusted service role required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_worker_id,'')), '') is null or char_length(p_worker_id) > 120
     or p_batch_size is null or p_batch_size < 1 or p_batch_size > 100 then
    raise exception 'Invalid outbox claim parameters' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select q.id
      from public.online_order_outbox q
     where q.delivery_status in ('pending','retrying')
       and q.next_attempt_at <= now()
       and (q.locked_at is null or q.locked_at < now() - interval '5 minutes')
     order by q.next_attempt_at, q.created_at
     for update skip locked
     limit p_batch_size
  ), claimed as (
    update public.online_order_outbox q
       set delivery_status = 'processing',
           locked_at = now(),
           locked_by = p_worker_id,
           last_attempt_at = now(),
           attempt_count = q.attempt_count + 1,
           updated_at = now()
      from candidates c
     where q.id = c.id
    returning q.*
  )
  select c.id,c.restaurant_id,c.order_id,c.channel,c.action,c.idempotency_key,c.payload,c.attempt_count
    from claimed c;
end;
$$;

create or replace function public.finish_online_order_outbox(
  p_outbox_id uuid,
  p_worker_id text,
  p_success boolean,
  p_error_code text default null,
  p_error_message text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.online_order_outbox%rowtype;
  v_next_status text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Trusted service role required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_worker_id,'')), '') is null then
    raise exception 'Worker ID is required' using errcode = '22023';
  end if;

  select q.* into v_row
    from public.online_order_outbox q
   where q.id = p_outbox_id and q.delivery_status = 'processing'
     and q.locked_by = p_worker_id
   for update;
  if not found then
    raise exception 'Outbox lease not found or no longer owned by worker' using errcode = '55000';
  end if;

  if p_success then
    update public.online_order_outbox
       set delivery_status = 'delivered', delivered_at = now(), completed_at = now(),
           locked_at = null, locked_by = null,
           last_error_code = null, last_error_message = null, updated_at = now()
     where id = p_outbox_id;

    -- Reflect the requested marketplace state only after the adapter confirms
    -- delivery. Failed attempts leave the last confirmed order state unchanged.
    if v_row.action = 'update_order_status' then
      update public.online_orders
         set order_status = v_row.payload->>'target_status',
             accepted_at = case when v_row.payload->>'target_status' = 'accepted' then now() else accepted_at end,
             ready_at = case when v_row.payload->>'target_status' = 'ready' then now() else ready_at end,
             completed_at = case when v_row.payload->>'target_status' = 'completed' then now() else completed_at end,
             cancelled_at = case when v_row.payload->>'target_status' = 'cancelled' then now() else cancelled_at end,
             updated_at = now()
       where restaurant_id = v_row.restaurant_id and id = v_row.order_id;
    end if;
    v_next_status := 'delivered';
  elsif v_row.attempt_count >= 8 then
    update public.online_order_outbox
       set delivery_status = 'dead_letter', locked_at = null, locked_by = null,
           last_error_code = left(p_error_code,120),
           last_error_message = left(p_error_message,1000), updated_at = now()
     where id = p_outbox_id;
    v_next_status := 'dead_letter';
  else
    update public.online_order_outbox
       set delivery_status = 'retrying',
           next_attempt_at = now() + make_interval(secs => least(900, (30 * power(2, greatest(v_row.attempt_count - 1,0)))::integer)),
           locked_at = null, locked_by = null,
           last_error_code = left(p_error_code,120),
           last_error_message = left(p_error_message,1000), updated_at = now()
     where id = p_outbox_id;
    v_next_status := 'retrying';
  end if;

  insert into public.online_order_events(
    restaurant_id, order_id, channel, event_type, direction,
    processing_status, error_code, error_message, payload, processed_at
  ) values (
    v_row.restaurant_id, v_row.order_id, v_row.channel, 'status_delivery_' || v_next_status,
    'outbound', case when p_success then 'processed' when v_next_status = 'dead_letter' then 'failed' else 'retrying' end,
    case when p_success then null else left(p_error_code,120) end,
    case when p_success then null else left(p_error_message,1000) end,
    jsonb_build_object('outbox_id', p_outbox_id, 'attempt', v_row.attempt_count),
    now()
  );
  return v_next_status;
end;
$$;

revoke all on function public.request_online_order_status(uuid,uuid,text) from public, anon;
grant execute on function public.request_online_order_status(uuid,uuid,text) to authenticated;
revoke all on function public.claim_online_order_outbox(text,integer) from public, anon, authenticated;
grant execute on function public.claim_online_order_outbox(text,integer) to service_role;
revoke all on function public.finish_online_order_outbox(uuid,text,boolean,text,text) from public, anon, authenticated;
grant execute on function public.finish_online_order_outbox(uuid,text,boolean,text,text) to service_role;

commit;
notify pgrst, 'reload schema';
