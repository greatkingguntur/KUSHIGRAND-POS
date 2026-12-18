-- Persist GST selected before a Billing POS order is sent to the kitchen.
begin;

-- Existing installations may have the same signature with legacy input parameter names.
-- Drop and recreate so PostgreSQL does not reject renamed input parameters.
drop function if exists public.set_billing_order_tax(uuid,uuid,text,numeric);

create function public.set_billing_order_tax(
 p_restaurant_id uuid,
 p_order_id uuid,
 p_tax_mode text,
 p_tax_rate numeric
) returns void
language plpgsql
security definer
set search_path=''
as $$
declare
 v_order public.restaurant_orders%rowtype;
 v_tax bigint;
begin
 if auth.uid() is null then
  raise exception 'Authentication required' using errcode='28000';
 end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then
  raise exception 'Billing access required' using errcode='42501';
 end if;
 if p_tax_mode not in ('none','cgst_sgst','igst') or p_tax_rate is null or p_tax_rate<0 or p_tax_rate>28
   or (p_tax_mode='none' and p_tax_rate<>0) then
  raise exception 'Choose a valid GST treatment and rate between 0 and 28.' using errcode='22023';
 end if;
 select * into v_order from public.restaurant_orders
  where restaurant_id=p_restaurant_id and id=p_order_id for update;
 if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 if v_order.status not in ('submitted','accepted','preparing','ready','served') then
  raise exception 'GST can only be set on an open order' using errcode='55000';
 end if;
 v_tax:=round(greatest(0,coalesce(v_order.subtotal_paise,0)-coalesce(v_order.discount_paise,0))*p_tax_rate/100)::bigint;
 update public.restaurant_orders
  set tax_mode=p_tax_mode,tax_rate=p_tax_rate,tax_paise=v_tax,
      total_paise=greatest(0,coalesce(subtotal_paise,0)-coalesce(discount_paise,0))+v_tax
  where restaurant_id=p_restaurant_id and id=p_order_id;
end;
$$;
revoke all on function public.set_billing_order_tax(uuid,uuid,text,numeric) from public,anon;
grant execute on function public.set_billing_order_tax(uuid,uuid,text,numeric) to authenticated;

commit;
notify pgrst,'reload schema';
