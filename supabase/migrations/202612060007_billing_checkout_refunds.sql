-- Atomic Billing POS checkout, split payments and auditable partial/full refunds.
begin;
alter table public.payment_transactions
  add column if not exists refunded_amount_paise integer not null default 0 check (refunded_amount_paise >= 0),
  add column if not exists refunded_at timestamptz;

create table if not exists public.billing_refunds (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  payment_transaction_id uuid not null,
  amount_paise integer not null check (amount_paise > 0),
  reason text not null default '',
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  processed_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  foreign key (restaurant_id,payment_transaction_id) references public.payment_transactions(restaurant_id,id) on delete restrict
);
alter table public.billing_refunds enable row level security;
revoke all on public.billing_refunds from anon;
grant select on public.billing_refunds to authenticated;
create policy "refunds read billing admins" on public.billing_refunds for select to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));
revoke all on public.billing_refunds from public;

create or replace function public.complete_billing_checkout(
 p_restaurant_id uuid,p_order_id uuid,p_discount_paise integer,p_tax_mode text,p_tax_rate numeric,
 p_payments jsonb,p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_order public.restaurant_orders%rowtype;
 v_subtotal bigint; v_discount integer; v_tax integer; v_total integer;
 v_paid bigint:=0; v_payment record; v_method text; v_amount integer; v_key text;
 v_taxable bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid checkout reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 if v_order.status in ('completed','cancelled','voided') then
   if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and idempotency_key like p_idempotency_key||':%') then
     return jsonb_build_object('order_id',p_order_id,'status','completed','total_paise',v_order.total_paise,'idempotent',true);
   end if;
   raise exception 'This order cannot be checked out in its current state' using errcode='55000';
 end if;
 select coalesce(round(sum(quantity*unit_price_paise))::bigint,0) into v_subtotal
 from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 if v_subtotal<=0 or v_subtotal>100000000 then raise exception 'Order has no billable items or exceeds the checkout limit' using errcode='22003'; end if;
 if p_discount_paise is null or p_discount_paise<0 or p_discount_paise>v_subtotal then raise exception 'Invalid discount amount' using errcode='22023'; end if;
 if p_tax_mode not in ('none','cgst_sgst','igst') or p_tax_rate is null or p_tax_rate<0 or p_tax_rate>100 or (p_tax_mode='none' and p_tax_rate<>0) then raise exception 'Invalid tax configuration' using errcode='22023'; end if;
 v_discount:=p_discount_paise; v_taxable:=v_subtotal-v_discount;
 v_tax:=round(v_taxable*p_tax_rate/100.0)::integer; v_total:=(v_taxable+v_tax)::integer;
 if p_payments is null or jsonb_typeof(p_payments)<>'array' or jsonb_array_length(p_payments) not between 1 and 10 then raise exception 'Add one or more payment methods' using errcode='22023'; end if;
 for v_payment in select value from jsonb_array_elements(p_payments) loop
   v_method:=v_payment.value->>'method';
   if v_method not in ('cash','upi','card','other') then raise exception 'Unsupported payment method' using errcode='22023'; end if;
   if coalesce(v_payment.value->>'amount_paise','') !~ '^[0-9]+$' then raise exception 'Invalid payment amount' using errcode='22023'; end if;
   v_amount:=(v_payment.value->>'amount_paise')::integer;
   if v_amount<=0 then raise exception 'Payment amounts must be positive' using errcode='22023'; end if;
   v_paid:=v_paid+v_amount;
 end loop;
 if v_paid<>v_total then raise exception 'Payment total must exactly match the bill total' using errcode='22023'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key like p_idempotency_key||':%') then
   raise exception 'Checkout reference already used' using errcode='23505';
 end if;
 for v_payment in select value,ordinality from jsonb_array_elements(p_payments) with ordinality as p(value,ordinality) loop
   v_method:=v_payment.value->>'method'; v_amount:=(v_payment.value->>'amount_paise')::integer;
   v_key:=p_idempotency_key||':'||substr(md5(v_payment.ordinality::text||':'||v_method||':'||v_amount::text||':'||coalesce(v_payment.value->>'reference','')),1,24);
   insert into public.payment_transactions(restaurant_id,order_id,method,amount_paise,status,reference,idempotency_key,received_by,paid_at)
   values(p_restaurant_id,p_order_id,v_method,v_amount,'paid',nullif(left(coalesce(v_payment.value->>'reference',''),120),''),v_key,v_user,now());
 end loop;
 update public.restaurant_orders set subtotal_paise=v_subtotal::integer,discount_paise=v_discount,tax_paise=v_tax,total_paise=v_total,tax_mode=p_tax_mode,tax_rate=p_tax_rate,status='completed',completed_at=now(),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_order.table_id is not null then
   update public.dining_tables set status='available',updated_at=now()
   where id=v_order.table_id and restaurant_id=p_restaurant_id
     and not exists(select 1 from public.restaurant_orders o where o.restaurant_id=p_restaurant_id and o.table_id=v_order.table_id and o.id<>p_order_id and o.status not in ('completed','cancelled','voided'));
 end if;
 return jsonb_build_object('order_id',p_order_id,'status','completed','subtotal_paise',v_subtotal,'discount_paise',v_discount,'tax_paise',v_tax,'tax_mode',p_tax_mode,'tax_rate',p_tax_rate,'total_paise',v_total,'paid_paise',v_paid,'idempotent',false);
end; $$;
revoke all on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) from public,anon;
grant execute on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) to authenticated;

create or replace function public.record_billing_refund(
 p_restaurant_id uuid,p_payment_transaction_id uuid,p_amount_paise integer,p_reason text,p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_payment public.payment_transactions%rowtype; v_refund uuid; v_new integer;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may process refunds' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid refund reference is required' using errcode='22023'; end if;
 if p_amount_paise is null or p_amount_paise<=0 then raise exception 'Refund amount must be positive' using errcode='22023'; end if;
 if exists(select 1 from public.billing_refunds where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
   select id into v_refund from public.billing_refunds where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
   return jsonb_build_object('refund_id',v_refund,'idempotent',true);
 end if;
 select * into v_payment from public.payment_transactions where id=p_payment_transaction_id and restaurant_id=p_restaurant_id for update;
 if not found or v_payment.status not in ('paid','partially_refunded') then raise exception 'Payment is not refundable' using errcode='55000'; end if;
 if p_amount_paise>v_payment.amount_paise-v_payment.refunded_amount_paise then raise exception 'Refund exceeds the remaining captured amount' using errcode='22023'; end if;
 insert into public.billing_refunds(restaurant_id,payment_transaction_id,amount_paise,reason,idempotency_key,processed_by)
 values(p_restaurant_id,p_payment_transaction_id,p_amount_paise,left(coalesce(p_reason,''),300),p_idempotency_key,v_user) returning id into v_refund;
 v_new:=v_payment.refunded_amount_paise+p_amount_paise;
 update public.payment_transactions set refunded_amount_paise=v_new,
   status=case when v_new=amount_paise then 'refunded' else 'partially_refunded' end,
   refunded_at=case when v_new=amount_paise then now() else refunded_at end,updated_at=now()
 where id=p_payment_transaction_id and restaurant_id=p_restaurant_id;
 return jsonb_build_object('refund_id',v_refund,'refunded_amount_paise',v_new,'remaining_paise',v_payment.amount_paise-v_new,'idempotent',false);
end; $$;
revoke all on function public.record_billing_refund(uuid,uuid,integer,text,text) from public,anon;
grant execute on function public.record_billing_refund(uuid,uuid,integer,text,text) to authenticated;
commit;
