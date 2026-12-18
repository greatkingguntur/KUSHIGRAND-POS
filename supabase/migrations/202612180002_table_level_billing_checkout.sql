-- Atomic table-level Billing POS checkout: one combined bill and one collection closes every active order on the table.
begin;

create or replace function public.complete_billing_table_checkout(
  p_restaurant_id uuid,
  p_table_id uuid,
  p_discount_paise integer,
  p_tax_mode text,
  p_tax_rate numeric,
  p_payments jsonb,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_table public.dining_tables%rowtype;
  v_order public.restaurant_orders%rowtype;
  v_order_ids uuid[]:='{}';
  v_order_subtotals integer[]:='{}';
  v_order_discounts integer[]:='{}';
  v_order_taxes integer[]:='{}';
  v_order_totals integer[]:='{}';
  v_order_paid integer[]:='{}';
  v_count integer:=0;
  v_i integer;
  v_j integer;
  v_subtotal bigint:=0;
  v_order_subtotal bigint;
  v_discount integer;
  v_tax integer;
  v_total integer;
  v_taxable bigint;
  v_discount_remaining integer;
  v_tax_remaining integer;
  v_paid bigint:=0;
  v_payment record;
  v_method text;
  v_amount integer;
  v_to_allocate integer;
  v_piece integer;
  v_key text;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then
    raise exception 'Billing access required' using errcode='42501';
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'A valid checkout reference is required' using errcode='22023';
  end if;
  if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key like p_idempotency_key||':%') then
    return jsonb_build_object('table_id',p_table_id,'status','completed','idempotent',true);
  end if;

  select * into v_table from public.dining_tables
    where id=p_table_id and restaurant_id=p_restaurant_id for update;
  if not found then raise exception 'Table not found' using errcode='P0002'; end if;

  for v_order in
    select * from public.restaurant_orders
    where restaurant_id=p_restaurant_id and table_id=p_table_id
      and status not in ('completed','cancelled','voided')
    order by created_at,id
    for update
  loop
    select coalesce(round(sum(quantity*unit_price_paise))::bigint,0) into v_order_subtotal
    from public.restaurant_order_items
    where restaurant_id=p_restaurant_id and order_id=v_order.id and status<>'cancelled';
    if v_order_subtotal<=0 or v_order_subtotal>100000000 then
      raise exception 'An order on this table has no billable items or exceeds the checkout limit' using errcode='22003';
    end if;
    v_count:=v_count+1;
    v_order_ids:=array_append(v_order_ids,v_order.id);
    v_order_subtotals:=array_append(v_order_subtotals,v_order_subtotal::integer);
    v_order_discounts:=array_append(v_order_discounts,0);
    v_order_taxes:=array_append(v_order_taxes,0);
    v_order_totals:=array_append(v_order_totals,0);
    v_order_paid:=array_append(v_order_paid,0);
    v_subtotal:=v_subtotal+v_order_subtotal;
  end loop;

  if v_count=0 then raise exception 'There are no active orders on this table' using errcode='55000'; end if;
  if v_subtotal<=0 or v_subtotal>100000000 then raise exception 'Table bill exceeds the supported limit' using errcode='22003'; end if;
  if p_discount_paise is null or p_discount_paise<0 or p_discount_paise>v_subtotal then
    raise exception 'Invalid discount amount' using errcode='22023';
  end if;
  if p_discount_paise=v_subtotal then raise exception 'Discount must be less than the bill subtotal' using errcode='22023'; end if;
  if p_tax_mode not in ('none','cgst_sgst','igst') or p_tax_rate is null or p_tax_rate<0 or p_tax_rate>100
     or (p_tax_mode='none' and p_tax_rate<>0) then
    raise exception 'Invalid tax configuration' using errcode='22023';
  end if;

  v_discount_remaining:=p_discount_paise;
  v_tax_remaining:=round((v_subtotal-p_discount_paise)*p_tax_rate/100.0)::integer;
  v_tax:=v_tax_remaining;
  for v_i in 1..v_count loop
    if v_i=v_count then
      v_discount:=v_discount_remaining;
    else
      v_discount:=round(p_discount_paise::numeric*v_order_subtotals[v_i]/v_subtotal)::integer;
      v_discount:=least(v_discount,v_discount_remaining);
    end if;
    v_discount_remaining:=v_discount_remaining-v_discount;
    v_taxable:=v_order_subtotals[v_i]-v_discount;
    if v_i=v_count then
      v_piece:=v_tax_remaining;
    else
      v_piece:=round(v_tax::numeric*v_taxable/(v_subtotal-p_discount_paise))::integer;
      v_piece:=least(v_piece,v_tax_remaining);
    end if;
    v_tax_remaining:=v_tax_remaining-v_piece;
    v_order_discounts[v_i]:=v_discount;
    v_order_taxes[v_i]:=v_piece;
    v_order_totals[v_i]:=(v_taxable+v_piece)::integer;
  end loop;

  v_total:=((v_subtotal-p_discount_paise)+v_tax)::integer;
  if p_payments is null or jsonb_typeof(p_payments)<>'array' or jsonb_array_length(p_payments) not between 1 and 10 then
    raise exception 'Add one or more payment methods' using errcode='22023';
  end if;
  for v_payment in select value from jsonb_array_elements(p_payments) loop
    v_method:=v_payment.value->>'method';
    if v_method not in ('cash','upi','card','other') then raise exception 'Unsupported payment method' using errcode='22023'; end if;
    if coalesce(v_payment.value->>'amount_paise','') !~ '^[0-9]+$' then raise exception 'Invalid payment amount' using errcode='22023'; end if;
    v_amount:=(v_payment.value->>'amount_paise')::integer;
    if v_amount<=0 then raise exception 'Payment amounts must be positive' using errcode='22023'; end if;
    v_paid:=v_paid+v_amount;
  end loop;
  if v_paid<>v_total then raise exception 'Payment total must exactly match the table bill' using errcode='22023'; end if;
  if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key like p_idempotency_key||':%') then
    raise exception 'Checkout reference already used' using errcode='23505';
  end if;

  for v_payment in
    select value,ordinality from jsonb_array_elements(p_payments) with ordinality as p(value,ordinality)
  loop
    v_method:=v_payment.value->>'method';
    v_to_allocate:=(v_payment.value->>'amount_paise')::integer;
    for v_i in 1..v_count loop
      exit when v_to_allocate=0;
      v_piece:=least(v_to_allocate,v_order_totals[v_i]-v_order_paid[v_i]);
      if v_piece>0 then
        v_key:=left(p_idempotency_key,90)||':'||v_i||':'||v_payment.ordinality||':'||substr(md5(v_order_ids[v_i]::text||':'||v_piece::text),1,16);
        insert into public.payment_transactions(
          restaurant_id,order_id,method,amount_paise,status,reference,idempotency_key,received_by,paid_at
        ) values (
          p_restaurant_id,v_order_ids[v_i],v_method,v_piece,'paid',
          nullif(left(coalesce(v_payment.value->>'reference',''),120),''),
          v_key,v_user,now()
        );
        v_order_paid[v_i]:=v_order_paid[v_i]+v_piece;
        v_to_allocate:=v_to_allocate-v_piece;
      end if;
    end loop;
    if v_to_allocate<>0 then raise exception 'Payment allocation did not match the table total' using errcode='22023'; end if;
  end loop;

  for v_i in 1..v_count loop
    update public.restaurant_orders
    set subtotal_paise=v_order_subtotals[v_i],
        discount_paise=v_order_discounts[v_i],
        tax_paise=v_order_taxes[v_i],
        total_paise=v_order_totals[v_i],
        paid_paise=v_order_totals[v_i],
        payment_status='paid',
        tax_mode=p_tax_mode,
        tax_rate=p_tax_rate,
        status='completed',
        completed_at=now(),
        updated_at=now()
    where id=v_order_ids[v_i] and restaurant_id=p_restaurant_id;
  end loop;

  update public.dining_tables set status='available',updated_at=now()
  where id=p_table_id and restaurant_id=p_restaurant_id;

  return jsonb_build_object(
    'table_id',p_table_id,'orders_closed',v_count,'subtotal_paise',v_subtotal,
    'discount_paise',p_discount_paise,'tax_paise',v_tax,'total_paise',v_total,
    'paid_paise',v_paid,'status','completed'
  );
end;
$$;

revoke all on function public.complete_billing_table_checkout(uuid,uuid,integer,text,numeric,jsonb,text) from public,anon;
grant execute on function public.complete_billing_table_checkout(uuid,uuid,integer,text,numeric,jsonb,text) to authenticated;

commit;
