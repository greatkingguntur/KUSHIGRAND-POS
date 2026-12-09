-- PR5C: link an explicitly selected restaurant POS order to an in-house guest folio.
begin;

-- A restaurant order may contribute to only one guest folio. Room-service orders
-- are already posted by place_hospitality_room_service_order.
create unique index if not exists hospitality_folio_charges_order_uq
  on public.hospitality_folio_charges(restaurant_id,order_id)
  where order_id is not null;

create or replace function public.post_restaurant_order_to_hospitality_folio(
  p_restaurant_id uuid,
  p_order_id uuid,
  p_stay_id uuid,
  p_idempotency_key uuid
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_order public.restaurant_orders%rowtype;
  v_stay public.hospitality_guest_stays%rowtype;
  v_folio public.hospitality_guest_folios%rowtype;
  v_existing public.hospitality_folio_charges%rowtype;
  v_charge_id uuid;
  v_amount bigint;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
    raise exception 'Guest folio transfer access required' using errcode='42501';
  end if;
  if p_order_id is null or p_stay_id is null or p_idempotency_key is null then
    raise exception 'Order, stay and idempotency key are required' using errcode='22023';
  end if;

  select * into v_order from public.restaurant_orders
    where restaurant_id=p_restaurant_id and id=p_order_id for update;
  if not found then raise exception 'Restaurant order not found' using errcode='P0002'; end if;
  if v_order.source not in ('waiter','billing','online','function_hall') then
    raise exception 'Only restaurant POS orders can be transferred; room service is already on the folio' using errcode='22023';
  end if;
  if v_order.status in ('draft','cancelled','voided') then
    raise exception 'Draft or cancelled restaurant orders cannot be transferred' using errcode='55000';
  end if;
  if exists (
    select 1 from public.payment_transactions pt
    where pt.restaurant_id=p_restaurant_id and pt.order_id=p_order_id
      and pt.status in ('paid','partially_refunded','refunded')
  ) then
    raise exception 'Restaurant order already has a collected payment; do not charge it again on a guest folio' using errcode='55000';
  end if;
  v_amount:=coalesce(v_order.total_paise,0)::bigint;
  if v_amount<=0 or v_amount>100000000 then
    raise exception 'Restaurant order total is invalid for folio posting' using errcode='22023';
  end if;

  select * into v_stay from public.hospitality_guest_stays
    where restaurant_id=p_restaurant_id and id=p_stay_id and status='active' for update;
  if not found then raise exception 'Active guest stay not found' using errcode='P0002'; end if;

  select * into v_existing from public.hospitality_folio_charges
    where restaurant_id=p_restaurant_id and order_id=p_order_id;
  if found then
    if v_existing.stay_id<>p_stay_id or v_existing.amount_paise<>v_amount then
      raise exception 'Restaurant order has already been posted to another folio or with a different total' using errcode='23505';
    end if;
    return v_existing.id;
  end if;
  if v_order.hospitality_stay_id is not null and v_order.hospitality_stay_id<>p_stay_id then
    raise exception 'Restaurant order is already linked to another guest stay' using errcode='23505';
  end if;

  select * into v_folio from public.hospitality_guest_folios
    where restaurant_id=p_restaurant_id and stay_id=p_stay_id for update;
  if not found then
    insert into public.hospitality_guest_folios(restaurant_id,stay_id)
      values(p_restaurant_id,p_stay_id) returning * into v_folio;
  end if;
  if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;

  insert into public.hospitality_folio_charges(
    restaurant_id,folio_id,stay_id,order_id,charge_type,description,
    quantity,unit_amount_paise,amount_paise,created_by,idempotency_key
  ) values(
    p_restaurant_id,v_folio.id,p_stay_id,p_order_id,'food_beverage',
    'Restaurant POS order #'||p_order_id::text,1,v_amount,v_amount,v_user,p_idempotency_key
  ) returning id into v_charge_id;

  update public.hospitality_guest_folios
    set subtotal_paise=subtotal_paise+v_amount,
        total_paise=total_paise+v_amount,
        updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_folio.id;

  update public.restaurant_orders
    set hospitality_stay_id=p_stay_id,
        hospitality_room_id=v_stay.room_id
    where restaurant_id=p_restaurant_id and id=p_order_id;

  return v_charge_id;
end;
$$;

revoke all on function public.post_restaurant_order_to_hospitality_folio(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.post_restaurant_order_to_hospitality_folio(uuid,uuid,uuid,uuid) to authenticated;

commit;
notify pgrst,'reload schema';
