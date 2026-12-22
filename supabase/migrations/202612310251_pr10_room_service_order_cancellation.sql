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

commit;
notify pgrst,'reload schema';
