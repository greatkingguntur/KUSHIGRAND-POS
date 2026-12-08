-- Trusted, normalized online-order ingestion. Partner-specific authentication and
-- payload translation remain in the Edge Function adapter; this RPC accepts only
-- normalized payloads from the trusted service role.
begin;

do $
begin
  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.online_order_items'::regclass
       and conname = 'online_order_items_restaurant_menu_item_fkey'
  ) then
    alter table public.online_order_items
      add constraint online_order_items_restaurant_menu_item_fkey
      foreign key (restaurant_id, menu_item_id)
      references public.menu_items(restaurant_id, id) on delete restrict;
  end if;
end;
$;

create or replace function public.ingest_online_order(
  p_restaurant_id uuid,
  p_connection_id uuid,
  p_channel text,
  p_external_order_id text,
  p_event_id text,
  p_event_type text,
  p_order jsonb,
  p_items jsonb
)
returns table(order_id uuid, inserted boolean, event_inserted boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_inserted boolean := false;
  v_event_inserted boolean := false;
  v_connection_status text;
  v_existing_event_order uuid;
  v_item_count integer;
  v_expected_item_count integer;
  v_subtotal bigint;
  v_tax bigint;
  v_discount bigint;
  v_delivery_fee bigint;
  v_total bigint;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Trusted service role required' using errcode = '42501';
  end if;

  if p_restaurant_id is null or p_connection_id is null
     or p_channel is null or p_channel not in ('swiggy', 'zomato')
     or nullif(trim(coalesce(p_external_order_id, '')), '') is null
     or char_length(p_external_order_id) > 200
     or nullif(trim(coalesce(p_event_type, '')), '') is null
     or char_length(p_event_type) > 100
     or p_order is null or jsonb_typeof(p_order) <> 'object'
     or p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'Invalid normalized online order' using errcode = '22023';
  end if;

  select c.connection_status into v_connection_status
    from public.online_channel_connections c
   where c.restaurant_id = p_restaurant_id
     and c.id = p_connection_id
     and c.channel = p_channel
   for share;
  if v_connection_status is distinct from 'active' then
    raise exception 'Online channel connection is not active' using errcode = '55000';
  end if;

  -- Serialize deliveries sharing an external event ID before checking the
  -- event ledger. This prevents a replay from creating a second order.
  if nullif(trim(coalesce(p_event_id, '')), '') is not null then
    perform pg_advisory_xact_lock(hashtextextended(
      p_restaurant_id::text || ':' || p_channel || ':' || trim(p_event_id), 0
    ));
    select e.order_id into v_existing_event_order
      from public.online_order_events e
     where e.restaurant_id = p_restaurant_id
       and e.channel = p_channel
       and e.external_event_id = trim(p_event_id);
    if v_existing_event_order is not null then
      if exists (
        select 1 from public.online_orders o
         where o.restaurant_id = p_restaurant_id
           and o.id = v_existing_event_order
           and o.external_order_id = trim(p_external_order_id)
      ) then
        return query select v_existing_event_order, false, false;
        return;
      end if;
      raise exception 'External event ID was already used for a different order' using errcode = '23505';
    end if;
  end if;

  v_subtotal := coalesce((p_order->>'subtotal_paise')::bigint, 0);
  v_tax := coalesce((p_order->>'tax_paise')::bigint, 0);
  v_discount := coalesce((p_order->>'discount_paise')::bigint, 0);
  v_delivery_fee := coalesce((p_order->>'delivery_fee_paise')::bigint, 0);
  v_total := coalesce((p_order->>'total_paise')::bigint, 0);

  if v_subtotal < 0 or v_tax < 0 or v_discount < 0 or v_delivery_fee < 0 or v_total < 0 then
    raise exception 'Order amounts must be non-negative' using errcode = '22023';
  end if;

  select count(*) into v_item_count from jsonb_array_elements(p_items);
  v_expected_item_count := v_item_count;
  if v_item_count < 1 or v_item_count > 200 then
    raise exception 'Order must contain between 1 and 200 items' using errcode = '22023';
  end if;

  insert into public.online_orders(
    restaurant_id, connection_id, channel, external_order_id,
    display_order_number, order_status, payment_status, payment_mode,
    subtotal_paise, tax_paise, discount_paise, delivery_fee_paise, total_paise,
    customer_name, customer_phone_masked, delivery_address,
    special_instructions, external_created_at
  ) values (
    p_restaurant_id, p_connection_id, p_channel, trim(p_external_order_id),
    nullif(trim(coalesce(p_order->>'display_order_number', '')), ''),
    'received',
    case when p_order->>'payment_status' in ('platform_paid','cash_on_delivery','partially_paid','refunded','partially_refunded')
      then p_order->>'payment_status' else 'unknown' end,
    nullif(trim(coalesce(p_order->>'payment_mode', '')), ''),
    v_subtotal, v_tax, v_discount, v_delivery_fee, v_total,
    nullif(trim(coalesce(p_order->>'customer_name', '')), ''),
    nullif(trim(coalesce(p_order->>'customer_phone_masked', '')), ''),
    case when jsonb_typeof(p_order->'delivery_address') = 'object' then p_order->'delivery_address' else '{}'::jsonb end,
    nullif(trim(coalesce(p_order->>'special_instructions', '')), ''),
    nullif(p_order->>'external_created_at', '')::timestamptz
  )
  on conflict (restaurant_id, channel, external_order_id) do nothing
  returning id into v_order_id;

  v_inserted := v_order_id is not null;
  if v_order_id is null then
    select o.id into v_order_id from public.online_orders o
     where o.restaurant_id = p_restaurant_id
       and o.channel = p_channel
       and o.external_order_id = trim(p_external_order_id);
  else
    insert into public.online_order_items(
      restaurant_id, order_id, external_item_id, menu_item_id, item_name,
      quantity, unit_price_paise, total_price_paise, customizations, notes
    )
    select p_restaurant_id, v_order_id, item.external_item_id, item.menu_item_id,
           trim(item.item_name), item.quantity,
           coalesce(item.unit_price_paise, 0),
           coalesce(item.total_price_paise, 0),
           coalesce(item.customizations, '[]'::jsonb), nullif(trim(coalesce(item.notes, '')), '')
      from jsonb_to_recordset(p_items) as item(
        external_item_id text,
        menu_item_id uuid,
        item_name text,
        quantity numeric,
        unit_price_paise bigint,
        total_price_paise bigint,
        customizations jsonb,
        notes text
      )
     where item.item_name is not null
       and char_length(trim(item.item_name)) between 1 and 240
       and item.quantity > 0;
    get diagnostics v_item_count = row_count;
    if v_item_count <> v_expected_item_count then
      raise exception 'One or more order items are invalid' using errcode = '22023';
    end if;
  end if;

  insert into public.online_order_events(
    restaurant_id, order_id, channel, external_event_id,
    event_type, direction, processing_status, payload, processed_at
  ) values (
    p_restaurant_id, v_order_id, p_channel, nullif(trim(coalesce(p_event_id, '')), ''),
    trim(p_event_type), 'inbound', 'processed',
    jsonb_build_object('normalized', true), now()
  )
  on conflict (restaurant_id, channel, external_event_id)
    where external_event_id is not null
    do nothing;
  get diagnostics v_item_count = row_count;
  v_event_inserted := v_item_count > 0;

  return query select v_order_id, v_inserted, v_event_inserted;
end;
$$;

revoke all on function public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb) from public, anon, authenticated;
grant execute on function public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb) to service_role;

commit;
notify pgrst, 'reload schema';
