-- Idempotent server-side acceptance for durable Android room-service retries.
begin;

create table if not exists public.hotel_room_service_order_requests (
  idempotency_key uuid primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
  reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
  request_payload jsonb not null,
  order_id uuid unique references public.restaurant_orders(id) on delete restrict,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
alter table public.hotel_room_service_order_requests enable row level security;
revoke all on public.hotel_room_service_order_requests from public, anon, authenticated;
grant all on public.hotel_room_service_order_requests to service_role;

create or replace function public.place_hotel_food_order(
  p_hotel_id uuid, p_reservation_id uuid, p_items jsonb, p_notes text,
  p_idempotency_key uuid
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare
  v_user uuid := auth.uid();
  v_restaurant uuid;
  v_payload jsonb;
  v_request public.hotel_room_service_order_requests%rowtype;
  v_order uuid;
begin
  if v_user is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_idempotency_key is null then raise exception 'idempotency_key_required' using errcode='22023'; end if;
  select hp.restaurant_id into v_restaurant from public.hotel_properties hp where hp.id=p_hotel_id;
  if v_restaurant is null then raise exception 'hotel_not_found' using errcode='P0002'; end if;
  if not exists(select 1 from public.restaurant_memberships rm
    where rm.restaurant_id=v_restaurant and rm.user_id=v_user
      and rm.status='active' and rm.role in ('owner','manager')) then
    raise exception 'hotel_food_order_access_required' using errcode='42501';
  end if;
  v_payload := jsonb_build_object('hotel_id',p_hotel_id,'reservation_id',p_reservation_id,
    'items',p_items,'notes',p_notes);
  insert into public.hotel_room_service_order_requests(
    idempotency_key,hotel_id,reservation_id,request_payload,created_by
  ) values(p_idempotency_key,p_hotel_id,p_reservation_id,v_payload,v_user)
  on conflict(idempotency_key) do nothing;
  select * into v_request from public.hotel_room_service_order_requests
    where idempotency_key=p_idempotency_key for update;
  if v_request.created_by<>v_user or v_request.hotel_id<>p_hotel_id
    or v_request.reservation_id<>p_reservation_id or v_request.request_payload<>v_payload then
    raise exception 'idempotency_key_payload_mismatch' using errcode='22023';
  end if;
  if v_request.order_id is not null then return v_request.order_id; end if;
  -- Keep the existing validated four-argument wrapper (including option-group rules).
  v_order := public.place_hotel_food_order(p_hotel_id,p_reservation_id,p_items,p_notes);
  update public.hotel_room_service_order_requests
    set order_id=v_order,completed_at=now() where idempotency_key=p_idempotency_key;
  return v_order;
end;
$$;
revoke all on function public.place_hotel_food_order(uuid,uuid,jsonb,text,uuid) from public,anon;
grant execute on function public.place_hotel_food_order(uuid,uuid,jsonb,text,uuid) to authenticated;

commit;
notify pgrst,'reload schema';
