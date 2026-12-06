-- Reconcile processed Razorpay refunds into the shared Billing POS payment ledger.
begin;
create table if not exists public.billing_gateway_refunds (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 payment_transaction_id uuid not null,
 razorpay_refund_record_id uuid not null unique references public.razorpay_refunds(id) on delete restrict,
 amount_paise integer not null check(amount_paise>0),
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,payment_transaction_id) references public.payment_transactions(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id)
);
alter table public.billing_gateway_refunds enable row level security;
revoke all on public.billing_gateway_refunds from public,anon,authenticated;

create or replace function public.record_razorpay_billing_refund(
 p_restaurant_id uuid,p_payment_transaction_id uuid,p_refund_record_id uuid
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_payment public.payment_transactions%rowtype;
 v_refund public.razorpay_refunds%rowtype; v_link uuid; v_new integer;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager may reconcile gateway refunds' using errcode='42501';
 end if;
 select * into v_payment from public.payment_transactions
  where id=p_payment_transaction_id and restaurant_id=p_restaurant_id for update;
 if not found or v_payment.method not in ('upi','card') or v_payment.reference is null
   or v_payment.reference !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' then
  raise exception 'Gateway payment reference not found' using errcode='P0002';
 end if;
 select * into v_refund from public.razorpay_refunds
  where id=p_refund_record_id and restaurant_id=p_restaurant_id
    and payment_intent_id=v_payment.reference::uuid and status='processed';
 if not found then raise exception 'Razorpay refund is not yet processed' using errcode='55000'; end if;
 select id into v_link from public.billing_gateway_refunds
  where razorpay_refund_record_id=v_refund.id;
 if found then return jsonb_build_object('refund_id',v_link,'idempotent',true); end if;
 if v_payment.refunded_amount_paise+v_refund.amount_paise>v_payment.amount_paise then
  raise exception 'Refund exceeds remaining payment amount' using errcode='22023';
 end if;
 insert into public.billing_gateway_refunds(restaurant_id,payment_transaction_id,razorpay_refund_record_id,amount_paise)
 values(p_restaurant_id,p_payment_transaction_id,v_refund.id,v_refund.amount_paise)
 returning id into v_link;
 v_new:=v_payment.refunded_amount_paise+v_refund.amount_paise;
 update public.payment_transactions set refunded_amount_paise=v_new,
  status=case when v_new=amount_paise then 'refunded' else 'partially_refunded' end,
  refunded_at=case when v_new=amount_paise then now() else refunded_at end,updated_at=now()
 where id=p_payment_transaction_id and restaurant_id=p_restaurant_id;
 return jsonb_build_object('refund_id',v_link,'refunded_amount_paise',v_new,
  'remaining_paise',v_payment.amount_paise-v_new,'idempotent',false);
end;
$$;
revoke all on function public.record_razorpay_billing_refund(uuid,uuid,uuid) from public,anon;
grant execute on function public.record_razorpay_billing_refund(uuid,uuid,uuid) to authenticated;
commit;
