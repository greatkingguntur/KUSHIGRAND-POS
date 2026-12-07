-- Provider-neutral restaurant refunds for the free Funtastik POS product.
-- Existing payment_transactions and billing_refunds records remain the source of truth.
begin;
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
