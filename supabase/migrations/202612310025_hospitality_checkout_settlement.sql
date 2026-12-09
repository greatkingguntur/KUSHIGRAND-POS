-- PR5E: atomic guest folio checkout settlement with split venue payments and audited discounts.
begin;

create table if not exists public.hospitality_folio_adjustments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 folio_id uuid not null,
 stay_id uuid not null,
 idempotency_key uuid not null,
 adjustment_type text not null check (adjustment_type in ('discount')),
 amount_paise bigint not null check (amount_paise > 0),
 reason text not null check (char_length(trim(reason)) between 3 and 240),
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 unique (restaurant_id,id),
 unique (restaurant_id,idempotency_key),
 foreign key (restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
 foreign key (restaurant_id,stay_id) references public.hospitality_guest_stays(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_folio_adjustments_history_idx
 on public.hospitality_folio_adjustments(restaurant_id,folio_id,created_at desc);
alter table public.hospitality_folio_adjustments enable row level security;
revoke all on public.hospitality_folio_adjustments from anon,authenticated;
grant all on public.hospitality_folio_adjustments to service_role;
create policy hospitality_folio_adjustments_read on public.hospitality_folio_adjustments
 for select to authenticated using (public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
grant select on public.hospitality_folio_adjustments to authenticated;

create or replace function public.settle_hospitality_guest_folio(
 p_restaurant_id uuid,
 p_folio_id uuid,
 p_payments jsonb,
 p_discount_amount_paise bigint default 0,
 p_discount_reason text default null,
 p_discount_idempotency_key uuid default null
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_folio public.hospitality_guest_folios%rowtype;
 v_payment jsonb;
 v_key uuid;
 v_amount bigint;
 v_method text;
 v_reference text;
 v_sum bigint:=0;
 v_paid bigint;
 v_invoice_id uuid;
 v_discount_existing public.hospitality_folio_adjustments%rowtype;
 v_adjustment_id uuid;
 v_seen uuid[]:='{}';
 v_balance bigint;
 v_count integer:=0;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Guest folio settlement access required' using errcode='42501';
 end if;
 if p_payments is null or jsonb_typeof(p_payments)<>'array' or jsonb_array_length(p_payments)>4 then
  raise exception 'Provide one to four split payment entries' using errcode='22023';
 end if;
 if coalesce(p_discount_amount_paise,0)<0 or p_discount_amount_paise>100000000
  or (p_discount_amount_paise>0 and (p_discount_idempotency_key is null
   or char_length(trim(coalesce(p_discount_reason,''))) not between 3 and 240))
  or (p_discount_amount_paise=0 and p_discount_idempotency_key is not null) then
  raise exception 'Invalid discount adjustment; manager approval and a reason are required' using errcode='22023';
 end if;

 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 if not found then raise exception 'Guest folio not found' using errcode='P0002'; end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is not open' using errcode='55000'; end if;

 if p_discount_amount_paise>0 then
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
   raise exception 'Only an owner or manager may approve a folio discount' using errcode='42501';
  end if;
  select * into v_discount_existing from public.hospitality_folio_adjustments
   where restaurant_id=p_restaurant_id and idempotency_key=p_discount_idempotency_key;
  if found then
   if v_discount_existing.folio_id<>p_folio_id or v_discount_existing.amount_paise<>p_discount_amount_paise
    or v_discount_existing.adjustment_type<>'discount' then
    raise exception 'Discount idempotency key was already used for another adjustment' using errcode='22023';
   end if;
  else
   if exists(select 1 from public.hospitality_invoices where restaurant_id=p_restaurant_id and folio_id=p_folio_id) then
    raise exception 'An issued GST invoice cannot be changed; use the refund or credit-note workflow' using errcode='55000';
   end if;
   if p_discount_amount_paise>v_folio.subtotal_paise-v_folio.discount_paise then
    raise exception 'Discount exceeds the remaining folio subtotal' using errcode='22003';
   end if;
   insert into public.hospitality_folio_adjustments(restaurant_id,folio_id,stay_id,idempotency_key,adjustment_type,amount_paise,reason,created_by)
   values(p_restaurant_id,p_folio_id,v_folio.stay_id,p_discount_idempotency_key,'discount',p_discount_amount_paise,trim(p_discount_reason),v_user)
   returning id into v_adjustment_id;
   update public.hospitality_guest_folios
    set discount_paise=discount_paise+p_discount_amount_paise,
        total_paise=subtotal_paise-(discount_paise+p_discount_amount_paise)+tax_paise,
        updated_at=now()
    where restaurant_id=p_restaurant_id and id=p_folio_id;
   select * into v_folio from public.hospitality_guest_folios
    where restaurant_id=p_restaurant_id and id=p_folio_id for update;
  end if;
 end if;

 for v_payment in select value from jsonb_array_elements(p_payments) loop
  v_count:=v_count+1;
  begin v_key:=(v_payment->>'idempotency_key')::uuid;
  exception when others then raise exception 'Each payment requires a valid idempotency key' using errcode='22023'; end;
  if v_key is null or v_key=any(v_seen) then raise exception 'Payment idempotency keys must be unique' using errcode='22023'; end if;
  v_seen:=array_append(v_seen,v_key);
  begin v_amount:=(v_payment->>'amount_paise')::bigint;
  exception when others then raise exception 'Each payment requires a valid paise amount' using errcode='22023'; end;
  v_method:=v_payment->>'payment_method';
  v_reference:=nullif(trim(v_payment->>'reference'),'');
  if v_amount is null or v_amount<=0 or v_amount>100000000
   or v_method not in ('cash','upi','card','bank_transfer')
   or coalesce(char_length(v_reference),0)>120 then
   raise exception 'Invalid split payment details' using errcode='22023';
  end if;
  if exists(select 1 from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and idempotency_key=v_key) then
   if not exists(select 1 from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and idempotency_key=v_key
    and folio_id=p_folio_id and amount_paise=v_amount and payment_method=v_method) then
    raise exception 'Payment idempotency key was already used for a different payment' using errcode='22023';
   end if;
  else
   v_sum:=v_sum+v_amount;
  end if;
  if v_sum>100000000 then raise exception 'Split payment total exceeds supported limit' using errcode='22003'; end if;
 end loop;

 -- Invoice issuance snapshots the final discounted taxable value. Existing invoices are returned unchanged.
 v_invoice_id:=public.issue_hospitality_invoice(p_restaurant_id,p_folio_id);
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 select coalesce(sum(amount_paise),0) into v_paid
  from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and folio_id=p_folio_id;
 if v_paid<>v_folio.paid_paise then raise exception 'Folio payment ledger does not reconcile; contact an administrator' using errcode='55000'; end if;
 v_balance:=v_folio.total_paise-v_paid;
 if v_sum>v_balance then raise exception 'Split payments exceed outstanding folio balance' using errcode='22003'; end if;

 for v_payment in select value from jsonb_array_elements(p_payments) loop
  v_key:=(v_payment->>'idempotency_key')::uuid;
  v_amount:=(v_payment->>'amount_paise')::bigint;
  v_method:=v_payment->>'payment_method';
  v_reference:=nullif(trim(v_payment->>'reference'),'');
  if exists(select 1 from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and idempotency_key=v_key) then
   if not exists(select 1 from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and idempotency_key=v_key
    and folio_id=p_folio_id and amount_paise=v_amount and payment_method=v_method) then
    raise exception 'Payment idempotency key was already used for a different payment' using errcode='22023';
   end if;
  else
   insert into public.hospitality_folio_payments(restaurant_id,folio_id,stay_id,idempotency_key,amount_paise,payment_method,reference,received_by)
   values(p_restaurant_id,p_folio_id,v_folio.stay_id,v_key,v_amount,v_method,v_reference,v_user);
  end if;
 end loop;

 select coalesce(sum(amount_paise),0) into v_paid
  from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and folio_id=p_folio_id;
 if v_paid>v_folio.total_paise then raise exception 'Collected payments exceed folio total' using errcode='22003'; end if;
 update public.hospitality_guest_folios
  set paid_paise=v_paid,
      settled_at=case when v_paid=total_paise then coalesce(settled_at,now()) else null end,
      updated_at=now()
  where restaurant_id=p_restaurant_id and id=p_folio_id;
 update public.hospitality_invoices
  set paid_paise=v_paid,balance_paise=total_paise-v_paid
  where restaurant_id=p_restaurant_id and id=v_invoice_id;

 return jsonb_build_object(
  'folio_id',p_folio_id,'invoice_id',v_invoice_id,
  'total_paise',v_folio.total_paise,'paid_paise',v_paid,
  'balance_paise',v_folio.total_paise-v_paid,
  'settled',v_paid=v_folio.total_paise,
  'payments_recorded',v_count,
  'discount_adjustment_id',v_adjustment_id
 );
end;
$$;

revoke all on function public.settle_hospitality_guest_folio(uuid,uuid,jsonb,bigint,text,uuid) from public,anon;
grant execute on function public.settle_hospitality_guest_folio(uuid,uuid,jsonb,bigint,text,uuid) to authenticated;
commit;
notify pgrst,'reload schema';
