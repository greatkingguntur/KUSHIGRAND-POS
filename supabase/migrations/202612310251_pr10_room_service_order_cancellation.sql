-- PR10: audited room-service cancellation before kitchen preparation starts.
begin;

create table if not exists public.hotel_room_service_cancellations (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
  reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
  order_id uuid not null references public.restaurant_orders(id) on delete restrict,
  original_amount_paise bigint not null check (original_amount_paise >= 0),
  reason text not null check (char_length(reason) between 1 and 500),
  cancelled_by uuid not null references auth.users(id) on delete restrict,
  cancelled_at timestamptz not null default now(),
  unique(order_id)
);
create index if not exists hotel_room_service_cancellations_history_idx
  on public.hotel_room_service_cancellations(hotel_id,reservation_id,cancelled_at desc);
alter table public.hotel_room_service_cancellations enable row level security;
revoke all on public.hotel_room_service_cancellations from public,anon,authenticated;
grant all on public.hotel_room_service_cancellations to service_role;

create or replace function public.cancel_hotel_food_order(
  p_order_id uuid,
  p_reason text
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_order public.restaurant_orders%rowtype;
  v_charge public.hotel_guest_folio_food_charges%rowtype;
  v_ticket public.kitchen_tickets%rowtype;
  v_hotel_restaurant uuid;
  v_item_count integer;
  v_pending_count integer;
begin
  if v_user is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if p_order_id is null or nullif(trim(p_reason),'') is null
     or char_length(trim(p_reason)) > 500 then
    raise exception 'A cancellation reason of 1 to 500 characters is required' using errcode='22023';
  end if;

  select o.* into v_order
  from public.restaurant_orders o
  where o.id=p_order_id and o.source='room_service'
  for update;
  if not found then
    raise exception 'Room-service order not found' using errcode='P0002';
  end if;

  select c.* into v_charge
  from public.hotel_guest_folio_food_charges c
  where c.order_id=p_order_id
  for update;
  if not found then
    raise exception 'Room-service folio charge not found' using errcode='P0002';
  end if;

  select hp.restaurant_id into v_hotel_restaurant
  from public.hotel_properties hp
  where hp.id=v_charge.hotel_id;
  if v_hotel_restaurant is distinct from v_order.restaurant_id then
    raise exception 'Order and hotel tenant do not match' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.restaurant_memberships rm
    where rm.restaurant_id=v_hotel_restaurant
      and rm.user_id=v_user and rm.status='active'
      and rm.role in ('owner','manager','server')
  ) then
    raise exception 'Room-service cancellation access required' using errcode='42501';
  end if;
  if v_order.status <> 'submitted' then
    raise exception 'Order can only be cancelled before kitchen preparation starts' using errcode='55000';
  end if;

  select kt.* into v_ticket
  from public.kitchen_tickets kt
  where kt.restaurant_id=v_order.restaurant_id and kt.order_id=p_order_id
  for update;
  if not found or v_ticket.status <> 'new' then
    raise exception 'Kitchen has already accepted or progressed this order' using errcode='55000';
  end if;

  select count(*),count(*) filter (where oi.status='pending')
    into v_item_count,v_pending_count
  from public.restaurant_order_items oi
  where oi.restaurant_id=v_order.restaurant_id and oi.order_id=p_order_id;
  if v_item_count=0 or v_item_count<>v_pending_count then
    raise exception 'Order items are no longer cancellable' using errcode='55000';
  end if;

  insert into public.hotel_room_service_cancellations(
    hotel_id,reservation_id,order_id,original_amount_paise,reason,cancelled_by
  ) values (
    v_charge.hotel_id,v_charge.reservation_id,p_order_id,v_charge.amount_paise,
    trim(p_reason),v_user
  );

  update public.restaurant_order_items
    set status='cancelled',updated_at=now()
    where restaurant_id=v_order.restaurant_id and order_id=p_order_id and status='pending';
  update public.kitchen_tickets
    set status='cancelled',updated_at=now()
    where id=v_ticket.id;
  update public.restaurant_orders
    set status='cancelled',updated_at=now()
    where id=p_order_id and status='submitted';

  -- Preserve the charge rows and their source links for audit, but remove the
  -- cancelled amount from the guest's outstanding folio balance.
  update public.hotel_guest_folio_food_charges
    set amount_paise=0
    where id=v_charge.id;
  update public.hotel_guest_folio_charges
    set unit_amount_paise=0,amount_paise=0,
        description=left(description || ' · CANCELLED: ' || trim(p_reason),1000)
    where source_type='food' and source_id=v_charge.id;
end;
$$;

revoke all on function public.cancel_hotel_food_order(uuid,text) from public,anon;
grant execute on function public.cancel_hotel_food_order(uuid,text) to authenticated;

create or replace function public.hotel_room_service_order_history(
  p_hotel_id uuid,
  p_reservation_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $room_history$
declare
  v_result jsonb;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if p_hotel_id is null or p_reservation_id is null
     or not public.has_hotel_admin_access(p_hotel_id) then
    raise exception 'Hotel room-service history access denied' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.hotel_reservations r
    where r.id=p_reservation_id and r.hotel_id=p_hotel_id
  ) then
    raise exception 'Reservation not found for this hotel' using errcode='P0002';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',c.id,
    'order_id',c.order_id,
    'description',c.description,
    'amount_paise',c.amount_paise,
    'created_at',c.created_at,
    'order_status',o.status,
    'total_paise',o.total_paise,
    'tickets',coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',kt.id,'status',kt.status,'station',kt.station,'updated_at',kt.updated_at
      ) order by kt.created_at,kt.id)
      from public.kitchen_tickets kt
      where kt.restaurant_id=c.restaurant_id and kt.order_id=c.order_id
    ),'[]'::jsonb),
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',oi.id,'item_name',oi.item_name,'quantity',oi.quantity,'status',oi.status,
        'special_instructions',oi.special_instructions
      ) order by oi.created_at,oi.id)
      from public.restaurant_order_items oi
      where oi.restaurant_id=c.restaurant_id and oi.order_id=c.order_id
    ),'[]'::jsonb)
  ) order by c.created_at desc),'[]'::jsonb)
  into v_result
  from public.hotel_guest_folio_food_charges c
  join public.restaurant_orders o
    on o.id=c.order_id and o.restaurant_id=c.restaurant_id
  where c.hotel_id=p_hotel_id and c.reservation_id=p_reservation_id;
  return v_result;
end;
$room_history$;

revoke all on function public.hotel_room_service_order_history(uuid,uuid) from public,anon;
grant execute on function public.hotel_room_service_order_history(uuid,uuid) to authenticated;

-- Override the shared Web order event publisher so every order snapshot, including
-- Hotel Room Service orders, carries its KOT ticket and ticket-item identities.
create or replace function public.emit_web_waiter_order_change()
returns trigger
language plpgsql security definer set search_path=''
as $pr5feed$
declare
  v_order public.restaurant_orders%rowtype;
  v_device_id uuid;
  v_actor_id uuid;
  v_payload jsonb;
  v_entity_id text;
begin
  if coalesce(current_setting('app.sync_ingestion',true),'false')='true' then return new; end if;
  select * into v_order from public.restaurant_orders
   where restaurant_id=new.restaurant_id and id=new.id;
  if not found then return new; end if;
  select d.id into v_device_id from public.pos_devices d
   where d.restaurant_id=v_order.restaurant_id and d.platform='web'
     and d.display_name='Web POS Sync' and d.status='active'
   order by d.created_at,d.id limit 1;
  if v_device_id is null then
    select r.created_by into v_actor_id from public.restaurants r
     where r.id=v_order.restaurant_id and r.status='active';
    if v_actor_id is null then raise exception 'Active restaurant owner is required for Web order sync' using errcode='42501'; end if;
    insert into public.pos_devices(restaurant_id,display_name,app_role,platform,status,registered_by)
    values(v_order.restaurant_id,'Web POS Sync','master','web','active',v_actor_id)
    returning id into v_device_id;
  end if;
  v_entity_id:=coalesce(v_order.sync_source_id,v_order.id::text);
  if tg_op='UPDATE' then
    if new.status is not distinct from old.status then return new; end if;
    -- A draft has not yet been delivered to terminals. Its first submission
    -- must publish the complete order snapshot, not a lifecycle-only event.
    if old.status<>'draft' then
      insert into public.cloud_change_events(
        restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
      ) values (
        v_order.restaurant_id,v_device_id,'order',v_entity_id,'upsert',1,
        jsonb_build_object('id',v_entity_id,'status',case new.status
          when 'submitted' then 'placed' when 'accepted' then 'placed'
          when 'voided' then 'cancelled' else new.status end,
          'updated_at_utc_ms',(extract(epoch from new.updated_at)*1000)::bigint)
      );
      return new;
    end if;
  end if;
  if v_order.status in ('draft','cancelled','voided') then return new; end if;
  select jsonb_build_object(
    'id',v_entity_id,
    'order_number',coalesce(v_order.source_order_number,v_order.order_number::text),
    'order_type',case when v_order.table_id is not null then 'dine_in' else 'takeaway' end,
    'table_id',(select coalesce(t.sync_source_id,t.id::text) from public.dining_tables t
      where t.restaurant_id=v_order.restaurant_id and t.id=v_order.table_id),
    'customer_name',v_order.customer_name,
    'customer_phone',v_order.customer_phone,
    'guest_count',v_order.guest_count,
    'notes',v_order.notes,
    'subtotal_paise',v_order.subtotal_paise,
    'discount_paise',v_order.discount_paise,
    'service_charge_paise',v_order.service_charge_paise,
    'tax_paise',v_order.tax_paise,
    'cgst_paise',v_order.cgst_paise,
    'sgst_paise',v_order.sgst_paise,
    'igst_paise',v_order.igst_paise,
    'gst_rate_basis_points',v_order.gst_rate_basis_points,
    'gst_treatment',v_order.gst_treatment,
    'gst_tax_mode',v_order.gst_tax_mode,
    'total_paise',v_order.total_paise,
    'created_at_utc_ms',(extract(epoch from v_order.created_at)*1000)::bigint,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',coalesce(oi.sync_source_id,oi.id::text),
        'menu_item_id',coalesce(mi.sync_source_id,mi.id::text),
        'sku_snapshot',coalesce(oi.sku_snapshot,mi.sku),
        'item_name_snapshot',oi.item_name,
        'quantity_milli',round(oi.quantity*1000)::bigint,
        'unit_price_paise',oi.unit_price_paise,
        'tax_rate_basis_points',0,
        'discount_paise',0,
        'line_total_paise',round(oi.quantity*oi.unit_price_paise)::bigint,
        'notes',oi.special_instructions,
        'created_at_utc_ms',(extract(epoch from oi.created_at)*1000)::bigint,
        'modifiers','[]'::jsonb
      ) order by oi.created_at,oi.id)
      from public.restaurant_order_items oi
      left join public.menu_items mi on mi.restaurant_id=oi.restaurant_id and mi.id=oi.menu_item_id
      where oi.restaurant_id=v_order.restaurant_id and oi.order_id=v_order.id
    ),'[]'::jsonb),
    'kot_tickets',coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',kt.id::text,
        'ticket_number',coalesce(kt.source_ticket_number,kt.id::text),
        'station_name',coalesce(nullif(trim(kt.station),''),'Main Kitchen'),
        'station_id',kt.station_id::text,
        'items',coalesce((
          select jsonb_agg(jsonb_build_object(
            'id',ki.sync_source_id,
            'order_item_id',oi.id::text,
            'quantity_milli',round(ki.quantity*1000)::bigint
          ) order by oi.created_at,oi.id)
          from public.kitchen_ticket_items ki
          join public.restaurant_order_items oi
            on oi.restaurant_id=ki.restaurant_id and oi.id=ki.order_item_id
          where ki.restaurant_id=kt.restaurant_id and ki.kitchen_ticket_id=kt.id
        ),'[]'::jsonb)
      ) order by kt.created_at,kt.id)
      from public.kitchen_tickets kt
      where kt.restaurant_id=v_order.restaurant_id and kt.order_id=v_order.id
    ),'[]'::jsonb)
  ) into v_payload;
  insert into public.cloud_change_events(
    restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
  ) values(v_order.restaurant_id,v_device_id,'order',v_entity_id,'upsert',1,v_payload);
  return new;
end
$pr5feed$;

drop trigger if exists web_sync_waiter_order_change on public.restaurant_orders;
create constraint trigger web_sync_waiter_order_change
 after insert or update on public.restaurant_orders
 deferrable initially deferred for each row
 execute function public.emit_web_waiter_order_change();


commit;
notify pgrst,'reload schema';
