-- Record partial/full tender collections for browser POS order history.
begin;
alter table public.restaurant_orders
  add column if not exists paid_paise integer not null default 0 check (paid_paise >= 0),
  add column if not exists payment_status text not null default 'unpaid'
    check (payment_status in ('unpaid','partially_paid','paid'));

create or replace function public.record_order_payment(
  p_restaurant_id uuid,
  p_order_id uuid,
  p_amount_paise integer,
  p_method text,
  p_reference text,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_order public.restaurant_orders%rowtype;
  v_paid integer;
  v_payment uuid;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then
    raise exception 'Billing access required' using errcode='42501';
  end if;
  if p_amount_paise is null or p_amount_paise<=0 then raise exception 'Payment amount must be positive' using errcode='22023'; end if;
  if p_method not in ('cash','upi','card','other') then raise exception 'Unsupported payment method' using errcode='22023'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
    raise exception 'A valid payment reference is required' using errcode='22023';
  end if;
  select * into v_order from public.restaurant_orders
    where id=p_order_id and restaurant_id=p_restaurant_id for update;
  if not found then raise exception 'Order not found' using errcode='P0002'; end if;
  if v_order.status in ('cancelled','voided') then raise exception 'Cannot collect payment for a cancelled order' using errcode='55000'; end if;
  if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
    select id into v_payment from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
    return jsonb_build_object('payment_id',v_payment,'paid_paise',v_order.paid_paise,'payment_status',v_order.payment_status,'idempotent',true);
  end if;
  v_paid:=coalesce(v_order.paid_paise,0);
  if p_amount_paise>v_order.total_paise-v_paid then raise exception 'Payment exceeds outstanding balance' using errcode='22023'; end if;
  insert into public.payment_transactions(restaurant_id,order_id,method,amount_paise,status,reference,idempotency_key,received_by,paid_at)
  values(p_restaurant_id,p_order_id,p_method,p_amount_paise,'paid',nullif(left(coalesce(p_reference,''),120),''),p_idempotency_key,v_user,now())
  returning id into v_payment;
  v_paid:=v_paid+p_amount_paise;
  update public.restaurant_orders set paid_paise=v_paid,
    payment_status=case when v_paid=total_paise then 'paid' else 'partially_paid' end,
    updated_at=now()
  where id=p_order_id and restaurant_id=p_restaurant_id;
  return jsonb_build_object('payment_id',v_payment,'paid_paise',v_paid,
    'balance_paise',v_order.total_paise-v_paid,
    'payment_status',case when v_paid=v_order.total_paise then 'paid' else 'partially_paid' end,
    'idempotent',false);
end; $$;
revoke all on function public.record_order_payment(uuid,uuid,integer,text,text,text) from public,anon;
grant execute on function public.record_order_payment(uuid,uuid,integer,text,text,text) to authenticated;
commit;
