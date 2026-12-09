-- PR5F: approved, idempotent guest-folio refunds with immutable credit notes and audit history.
begin;

create table if not exists public.hospitality_folio_refunds (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 folio_id uuid not null,
 stay_id uuid not null,
 payment_id uuid not null,
 idempotency_key uuid not null,
 amount_paise bigint not null check(amount_paise>0),
 reason text not null check(char_length(trim(reason)) between 3 and 240),
 status text not null default 'requested' check(status in ('requested','approved','rejected','processed')),
 review_note text check(review_note is null or char_length(review_note)<=240),
 refund_method text check(refund_method is null or refund_method in ('cash','upi','card','bank_transfer')),
 reference text check(reference is null or char_length(reference)<=120),
 requested_by uuid references auth.users(id) on delete set null,
 reviewed_by uuid references auth.users(id) on delete set null,
 reviewed_at timestamptz,
 processed_by uuid references auth.users(id) on delete set null,
 processed_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,stay_id) references public.hospitality_guest_stays(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,payment_id) references public.hospitality_folio_payments(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_folio_refunds_history_idx
 on public.hospitality_folio_refunds(restaurant_id,folio_id,created_at desc);
create index if not exists hospitality_folio_refunds_payment_idx
 on public.hospitality_folio_refunds(restaurant_id,payment_id,status);

create table if not exists public.hospitality_credit_note_counters (
 restaurant_id uuid primary key references public.restaurants(id) on delete restrict,
 last_number bigint not null default 0 check(last_number>=0)
);
create table if not exists public.hospitality_credit_notes (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 invoice_id uuid not null,
 refund_id uuid not null,
 note_number text not null,
 reason text not null,
 taxable_paise bigint not null check(taxable_paise>=0),
 cgst_paise bigint not null check(cgst_paise>=0),
 sgst_paise bigint not null check(sgst_paise>=0),
 igst_paise bigint not null check(igst_paise>=0),
 total_tax_paise bigint not null,
 total_paise bigint not null check(total_paise=taxable_paise+total_tax_paise),
 issued_at timestamptz not null default now(),
 created_by uuid references auth.users(id) on delete set null,
 unique(restaurant_id,id),
 unique(restaurant_id,refund_id),
 unique(restaurant_id,note_number),
 foreign key(restaurant_id,invoice_id) references public.hospitality_invoices(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,refund_id) references public.hospitality_folio_refunds(restaurant_id,id) on delete restrict,
 check(total_tax_paise=cgst_paise+sgst_paise+igst_paise)
);
create index if not exists hospitality_credit_notes_invoice_idx
 on public.hospitality_credit_notes(restaurant_id,invoice_id,issued_at desc);

create table if not exists public.hospitality_folio_financial_audit (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 folio_id uuid not null,
 refund_id uuid,
 event_type text not null check(event_type in ('refund_requested','refund_approved','refund_rejected','refund_processed')),
 actor_id uuid references auth.users(id) on delete set null,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 foreign key(restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,refund_id) references public.hospitality_folio_refunds(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_folio_financial_audit_history_idx
 on public.hospitality_folio_financial_audit(restaurant_id,folio_id,created_at desc);

alter table public.hospitality_folio_refunds enable row level security;
alter table public.hospitality_credit_notes enable row level security;
alter table public.hospitality_credit_note_counters enable row level security;
alter table public.hospitality_folio_financial_audit enable row level security;
revoke all on public.hospitality_folio_refunds,public.hospitality_credit_notes,
 public.hospitality_credit_note_counters,public.hospitality_folio_financial_audit from anon,authenticated;
grant all on public.hospitality_folio_refunds,public.hospitality_credit_notes,
 public.hospitality_credit_note_counters,public.hospitality_folio_financial_audit to service_role;
grant select on public.hospitality_folio_refunds,public.hospitality_credit_notes,
 public.hospitality_folio_financial_audit to authenticated;
create policy hospitality_folio_refunds_read on public.hospitality_folio_refunds
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
create policy hospitality_credit_notes_read on public.hospitality_credit_notes
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
create policy hospitality_folio_financial_audit_read on public.hospitality_folio_financial_audit
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.reject_hospitality_financial_audit_mutation()
returns trigger language plpgsql set search_path=''
as $$ begin raise exception 'Financial audit and credit-note records are immutable' using errcode='55000'; end; $$;
drop trigger if exists hospitality_folio_financial_audit_immutable on public.hospitality_folio_financial_audit;
create trigger hospitality_folio_financial_audit_immutable before update or delete
 on public.hospitality_folio_financial_audit for each row execute function public.reject_hospitality_financial_audit_mutation();
drop trigger if exists hospitality_credit_notes_immutable on public.hospitality_credit_notes;
create trigger hospitality_credit_notes_immutable before update or delete
 on public.hospitality_credit_notes for each row execute function public.reject_hospitality_financial_audit_mutation();

create or replace function public.request_hospitality_folio_refund(
 p_restaurant_id uuid,p_folio_id uuid,p_payment_id uuid,p_amount_paise bigint,
 p_reason text,p_idempotency_key uuid
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_folio public.hospitality_guest_folios%rowtype;
 v_payment public.hospitality_folio_payments%rowtype;
 v_existing public.hospitality_folio_refunds%rowtype;
 v_reserved bigint;
 v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Folio refund request access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_amount_paise>100000000
  or p_idempotency_key is null or char_length(trim(coalesce(p_reason,''))) not between 3 and 240 then
  raise exception 'Provide a valid refund amount, reason and idempotency key' using errcode='22023'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 if not found then raise exception 'Guest folio not found' using errcode='P0002'; end if;
 select * into v_payment from public.hospitality_folio_payments
  where restaurant_id=p_restaurant_id and id=p_payment_id and folio_id=p_folio_id for update;
 if not found then raise exception 'Payment does not belong to this guest folio' using errcode='23503'; end if;
 select * into v_existing from public.hospitality_folio_refunds
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.folio_id<>p_folio_id or v_existing.payment_id<>p_payment_id
   or v_existing.amount_paise<>p_amount_paise or v_existing.reason<>trim(p_reason) then
   raise exception 'Refund idempotency key was already used for another request' using errcode='23505'; end if;
  return jsonb_build_object('refund_id',v_existing.id,'status',v_existing.status,'idempotent',true);
 end if;
 select coalesce(sum(amount_paise),0) into v_reserved from public.hospitality_folio_refunds
  where restaurant_id=p_restaurant_id and payment_id=p_payment_id
   and status in ('requested','approved','processed');
 if p_amount_paise>v_payment.amount_paise-v_reserved then
  raise exception 'Refund exceeds the remaining refundable amount for this payment' using errcode='22003'; end if;
 insert into public.hospitality_folio_refunds(restaurant_id,folio_id,stay_id,payment_id,
  idempotency_key,amount_paise,reason,requested_by)
 values(p_restaurant_id,p_folio_id,v_folio.stay_id,p_payment_id,p_idempotency_key,
  p_amount_paise,trim(p_reason),v_user) returning id into v_id;
 insert into public.hospitality_folio_financial_audit(restaurant_id,folio_id,refund_id,event_type,actor_id,details)
 values(p_restaurant_id,p_folio_id,v_id,'refund_requested',v_user,
  jsonb_build_object('payment_id',p_payment_id,'amount_paise',p_amount_paise,'reason',trim(p_reason)));
 return jsonb_build_object('refund_id',v_id,'status','requested','idempotent',false);
end;
$$;

create or replace function public.review_hospitality_folio_refund(
 p_restaurant_id uuid,p_refund_id uuid,p_approve boolean,p_review_note text default null
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_refund public.hospitality_folio_refunds%rowtype; v_status text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager may review a refund' using errcode='42501'; end if;
 if p_approve is null or coalesce(char_length(p_review_note),0)>240 then
  raise exception 'Invalid refund review decision' using errcode='22023'; end if;
 select * into v_refund from public.hospitality_folio_refunds
  where restaurant_id=p_restaurant_id and id=p_refund_id for update;
 if not found then raise exception 'Refund request not found' using errcode='P0002'; end if;
 if v_refund.status<>'requested' then
  if (p_approve and v_refund.status='approved') or (not p_approve and v_refund.status='rejected') then
   return jsonb_build_object('refund_id',v_refund.id,'status',v_refund.status,'idempotent',true);
  end if;
  raise exception 'Refund request has already been reviewed' using errcode='55000'; end if;
 v_status:=case when p_approve then 'approved' else 'rejected' end;
 update public.hospitality_folio_refunds set status=v_status,review_note=nullif(trim(p_review_note), ''),
  reviewed_by=v_user,reviewed_at=now(),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_refund_id;
 insert into public.hospitality_folio_financial_audit(restaurant_id,folio_id,refund_id,event_type,actor_id,details)
 values(p_restaurant_id,v_refund.folio_id,p_refund_id,
  case when p_approve then 'refund_approved' else 'refund_rejected' end,v_user,
  jsonb_build_object('amount_paise',v_refund.amount_paise,'review_note',nullif(trim(p_review_note),'')));
 return jsonb_build_object('refund_id',p_refund_id,'status',v_status,'idempotent',false);
end;
$$;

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
  else
   v_sgst:=0;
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
 end if;
 update public.hospitality_guest_folios set paid_paise=paid_paise-v_refund.amount_paise,
  settled_at=case when paid_paise-v_refund.amount_paise=total_paise then settled_at else null end,
  updated_at=now()
 where restaurant_id=p_restaurant_id and id=v_refund.folio_id;
 update public.hospitality_folio_refunds set status='processed',refund_method=p_refund_method,
  reference=nullif(trim(p_reference),''),processed_by=v_user,processed_at=now(),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_refund_id;
 insert into public.hospitality_folio_financial_audit(restaurant_id,folio_id,refund_id,event_type,actor_id,details)
 values(p_restaurant_id,v_refund.folio_id,p_refund_id,'refund_processed',v_user,
  jsonb_build_object('amount_paise',v_refund.amount_paise,'refund_method',p_refund_method,
   'reference',nullif(trim(p_reference),''),'credit_note_id',v_note_id,'credit_note_number',v_note_number));
 return jsonb_build_object('refund_id',p_refund_id,'status','processed','amount_paise',v_refund.amount_paise,
  'credit_note_id',v_note_id,'idempotent',false);
end;
$$;

revoke all on function public.request_hospitality_folio_refund(uuid,uuid,uuid,bigint,text,uuid) from public,anon;
revoke all on function public.review_hospitality_folio_refund(uuid,uuid,boolean,text) from public,anon;
revoke all on function public.complete_hospitality_folio_refund(uuid,uuid,text,text) from public,anon;
grant execute on function public.request_hospitality_folio_refund(uuid,uuid,uuid,bigint,text,uuid) to authenticated;
grant execute on function public.review_hospitality_folio_refund(uuid,uuid,boolean,text) to authenticated;
grant execute on function public.complete_hospitality_folio_refund(uuid,uuid,text,text) to authenticated;

commit;
notify pgrst,'reload schema';
