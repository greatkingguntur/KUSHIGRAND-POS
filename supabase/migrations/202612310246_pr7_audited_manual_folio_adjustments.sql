-- PR7: audited, idempotent manual debit/credit adjustments on the canonical folio.
begin;

alter table public.hospitality_folio_financial_audit
  drop constraint if exists hospitality_folio_financial_audit_event_type_check;
alter table public.hospitality_folio_financial_audit
  add constraint hospitality_folio_financial_audit_event_type_check
  check (event_type in ('refund_requested','refund_approved','refund_rejected','refund_processed','manual_adjustment'));

alter table public.hospitality_folio_adjustments
  drop constraint if exists hospitality_folio_adjustments_adjustment_type_check;
alter table public.hospitality_folio_adjustments
  add constraint hospitality_folio_adjustments_adjustment_type_check
  check (adjustment_type in ('discount','manual_debit','manual_credit'));

create or replace function public.adjust_hospitality_guest_folio(
 p_restaurant_id uuid,
 p_folio_id uuid,
 p_adjustment_type text,
 p_amount_paise bigint,
 p_reason text,
 p_idempotency_key uuid
) returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_folio public.hospitality_guest_folios%rowtype;
 v_existing public.hospitality_folio_adjustments%rowtype;
 v_adjustment_id uuid;
 v_new_total bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager may post manual folio adjustments' using errcode='42501'; end if;
 if p_adjustment_type not in ('manual_debit','manual_credit')
  or p_amount_paise is null or p_amount_paise<=0 or p_amount_paise>100000000
  or p_idempotency_key is null
  or char_length(trim(coalesce(p_reason,''))) not between 3 and 240 then
  raise exception 'Invalid manual folio adjustment details' using errcode='22023'; end if;

 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 if not found then raise exception 'Guest folio not found' using errcode='P0002'; end if;
 select * into v_existing from public.hospitality_folio_adjustments
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.folio_id<>p_folio_id or v_existing.adjustment_type<>p_adjustment_type
   or v_existing.amount_paise<>p_amount_paise or v_existing.reason<>trim(p_reason) then
   raise exception 'Adjustment idempotency key was used for a different adjustment' using errcode='22023';
  end if;
  return v_existing.id;
 end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is not open' using errcode='55000'; end if;
 if exists(select 1 from public.hospitality_invoices
   where restaurant_id=p_restaurant_id and folio_id=p_folio_id) then
  raise exception 'An issued invoice is immutable; use a credit note/refund workflow' using errcode='55000';
 end if;

 if p_adjustment_type='manual_credit' then
  if p_amount_paise>v_folio.subtotal_paise-v_folio.discount_paise then
   raise exception 'Credit adjustment exceeds the remaining folio subtotal' using errcode='22003'; end if;
  v_new_total:=v_folio.total_paise-p_amount_paise;
 else
  v_new_total:=v_folio.total_paise+p_amount_paise;
 end if;
 if v_new_total<v_folio.paid_paise then
  raise exception 'Adjustment would make the folio total lower than payments already collected' using errcode='22003'; end if;

 insert into public.hospitality_folio_adjustments(
  restaurant_id,folio_id,stay_id,idempotency_key,adjustment_type,amount_paise,reason,created_by
 ) values(p_restaurant_id,p_folio_id,v_folio.stay_id,p_idempotency_key,
  p_adjustment_type,p_amount_paise,trim(p_reason),v_user)
 returning id into v_adjustment_id;

 if p_adjustment_type='manual_credit' then
  update public.hospitality_guest_folios
   set discount_paise=discount_paise+p_amount_paise,
       total_paise=v_new_total,updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_folio_id;
 else
  update public.hospitality_guest_folios
   set subtotal_paise=subtotal_paise+p_amount_paise,
       total_paise=v_new_total,updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_folio_id;
 end if;

 insert into public.hospitality_folio_financial_audit(
  restaurant_id,folio_id,event_type,actor_id,details
 ) values(p_restaurant_id,p_folio_id,'manual_adjustment',v_user,
  jsonb_build_object('adjustment_id',v_adjustment_id,'adjustment_type',p_adjustment_type,
   'amount_paise',p_amount_paise,'reason',trim(p_reason),'total_before_paise',v_folio.total_paise,
   'total_after_paise',v_new_total));

 return v_adjustment_id;
end;
$$;

revoke all on function public.adjust_hospitality_guest_folio(uuid,uuid,text,bigint,text,uuid)
 from public,anon;
grant execute on function public.adjust_hospitality_guest_folio(uuid,uuid,text,bigint,text,uuid)
 to authenticated;

commit;
notify pgrst,'reload schema';
