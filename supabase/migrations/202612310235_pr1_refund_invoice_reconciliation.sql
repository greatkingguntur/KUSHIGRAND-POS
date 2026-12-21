-- PR1: keep the issued invoice payment snapshot aligned when an approved folio refund is processed.
-- Refund processing already reduces the authoritative folio paid_paise balance. This
-- replacement also updates the linked invoice in the same transaction so Android,
-- Web POS, invoice views and checkout settlement read one consistent balance.
begin;

create or replace function public.complete_hospitality_folio_refund(
 p_restaurant_id uuid,p_refund_id uuid,p_refund_method text,p_reference text default null
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_refund public.hospitality_folio_refunds%rowtype;
 v_folio public.hospitality_guest_folios%rowtype;
 v_invoice public.hospitality_invoices%rowtype;
 v_note_id uuid;
 v_number bigint;
 v_note_number text;
 v_taxable bigint:=0;
 v_cgst bigint:=0;
 v_sgst bigint:=0;
 v_igst bigint:=0;
 v_tax bigint:=0;
 v_new_paid bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager may complete an approved refund' using errcode='42501'; end if;
 if p_refund_method is null or p_refund_method not in ('cash','upi','card','bank_transfer')
  or coalesce(char_length(p_reference),0)>120 then
  raise exception 'Select a valid refund method and reference' using errcode='22023'; end if;
 select * into v_refund from public.hospitality_folio_refunds
  where restaurant_id=p_restaurant_id and id=p_refund_id for update;
 if not found then raise exception 'Refund request not found' using errcode='P0002'; end if;
 if v_refund.status='processed' then
  if v_refund.refund_method<>p_refund_method then
   raise exception 'Refund was already processed using a different method' using errcode='22023'; end if;
  return jsonb_build_object('refund_id',v_refund.id,'status','processed','credit_note_id',
   (select id from public.hospitality_credit_notes where restaurant_id=p_restaurant_id and refund_id=p_refund_id),
   'idempotent',true);
 end if;
 if v_refund.status<>'approved' then raise exception 'Refund must be approved before it can be processed' using errcode='55000'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=v_refund.folio_id for update;
 if not found or v_folio.paid_paise<v_refund.amount_paise then
  raise exception 'Refund exceeds the remaining paid folio balance' using errcode='22003'; end if;
 v_new_paid:=v_folio.paid_paise-v_refund.amount_paise;
 select * into v_invoice from public.hospitality_invoices
  where restaurant_id=p_restaurant_id and folio_id=v_refund.folio_id for update;
 if found then
  if v_invoice.total_paise<=0 then raise exception 'Invoice total is invalid for credit-note calculation' using errcode='55000'; end if;
  v_taxable:=round(v_refund.amount_paise::numeric*v_invoice.taxable_paise/v_invoice.total_paise)::bigint;
  v_tax:=v_refund.amount_paise-v_taxable;
  if v_invoice.supply_type='inter_state' then
   v_igst:=v_tax;
  elsif v_invoice.total_tax_paise>0 then
   v_cgst:=round(v_tax::numeric*v_invoice.cgst_paise/v_invoice.total_tax_paise)::bigint;
   v_sgst:=v_tax-v_cgst;
  end if;
  v_tax:=v_cgst+v_sgst+v_igst;
  insert into public.hospitality_credit_note_counters(restaurant_id,last_number)
   values(p_restaurant_id,0) on conflict(restaurant_id) do nothing;
  update public.hospitality_credit_note_counters set last_number=last_number+1
   where restaurant_id=p_restaurant_id returning last_number into v_number;
  v_note_number:='CN-'||to_char(now(),'YYYY')||'-'||lpad(v_number::text,6,'0');
  insert into public.hospitality_credit_notes(restaurant_id,invoice_id,refund_id,note_number,reason,
   taxable_paise,cgst_paise,sgst_paise,igst_paise,total_tax_paise,total_paise,created_by)
  values(p_restaurant_id,v_invoice.id,v_refund.id,v_note_number,v_refund.reason,
   v_taxable,v_cgst,v_sgst,v_igst,v_tax,v_refund.amount_paise,v_user)
  returning id into v_note_id;
  update public.hospitality_invoices
   set paid_paise=v_new_paid,balance_paise=total_paise-v_new_paid
   where restaurant_id=p_restaurant_id and id=v_invoice.id;
 end if;
 update public.hospitality_guest_folios set paid_paise=v_new_paid,
  settled_at=case when v_new_paid=total_paise then settled_at else null end,
  updated_at=now()
 where restaurant_id=p_restaurant_id and id=v_refund.folio_id;
 update public.hospitality_folio_refunds set status='processed',refund_method=p_refund_method,
  reference=nullif(trim(p_reference),''),processed_by=v_user,processed_at=now(),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_refund_id;
 insert into public.hospitality_folio_financial_audit(restaurant_id,folio_id,refund_id,event_type,actor_id,details)
 values(p_restaurant_id,v_refund.folio_id,p_refund_id,'refund_processed',v_user,
  jsonb_build_object('amount_paise',v_refund.amount_paise,'refund_method',p_refund_method,
   'reference',nullif(trim(p_reference),''),'credit_note_id',v_note_id,'credit_note_number',v_note_number,
   'folio_paid_paise',v_new_paid,'invoice_balance_reconciled',v_invoice.id is not null));
 return jsonb_build_object('refund_id',p_refund_id,'status','processed','amount_paise',v_refund.amount_paise,
  'credit_note_id',v_note_id,'folio_paid_paise',v_new_paid,
  'invoice_balance_reconciled',v_invoice.id is not null,'idempotent',false);
end;
$$;

revoke all on function public.complete_hospitality_folio_refund(uuid,uuid,text,text) from public,anon;
grant execute on function public.complete_hospitality_folio_refund(uuid,uuid,text,text) to authenticated;
commit;
notify pgrst,'reload schema';
