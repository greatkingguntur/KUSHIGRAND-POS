-- PR5A: tenant-scoped venue payment ledger for hotel guest folios.
-- Website subscription payments are deliberately out of scope. These are
-- payments collected at the property (cash, UPI, card terminal or bank transfer).
begin;
create table if not exists public.hospitality_folio_payments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 folio_id uuid not null, stay_id uuid not null, idempotency_key uuid not null,
 amount_paise bigint not null check(amount_paise>0),
 payment_method text not null check(payment_method in ('cash','upi','card','bank_transfer')),
 reference text check(reference is null or char_length(reference)<=120),
 notes text check(notes is null or char_length(notes)<=500),
 received_by uuid references auth.users(id) on delete set null,
 received_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,stay_id) references public.hospitality_guest_stays(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_folio_payments_history_idx on public.hospitality_folio_payments(restaurant_id,folio_id,received_at desc);
alter table public.hospitality_guest_folios add column if not exists invoice_number text, add column if not exists invoice_issued_at timestamptz, add column if not exists settled_at timestamptz;
create unique index if not exists hospitality_guest_folios_invoice_number_uq on public.hospitality_guest_folios(restaurant_id,invoice_number) where invoice_number is not null;
alter table public.hospitality_folio_payments enable row level security;
revoke all on public.hospitality_folio_payments from anon,authenticated;
grant all on public.hospitality_folio_payments to service_role;
create or replace function public.record_hospitality_folio_payment(p_restaurant_id uuid,p_folio_id uuid,p_amount_paise bigint,p_payment_method text,p_idempotency_key uuid,p_reference text default null,p_notes text default null)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_folio public.hospitality_guest_folios%rowtype;
 v_existing public.hospitality_folio_payments%rowtype;
 v_payment_id uuid;
 v_balance bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then raise exception 'Folio payment access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_idempotency_key is null
  or p_payment_method not in ('cash','upi','card','bank_transfer')
  or coalesce(char_length(p_reference),0)>120 or coalesce(char_length(p_notes),0)>500 then
  raise exception 'Invalid folio payment details' using errcode='22023';
 end if;
 select * into v_folio from public.hospitality_guest_folios where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 if not found then raise exception 'Guest folio not found' using errcode='P0002'; end if;
 select * into v_existing from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.folio_id<>p_folio_id or v_existing.amount_paise<>p_amount_paise or v_existing.payment_method<>p_payment_method then
   raise exception 'Idempotency key was already used for a different payment' using errcode='22023';
  end if;
  return v_existing.id;
 end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;
 v_balance:=v_folio.total_paise-v_folio.paid_paise;
 if p_amount_paise>v_balance then raise exception 'Payment exceeds outstanding folio balance' using errcode='22003'; end if;
 insert into public.hospitality_folio_payments(restaurant_id,folio_id,stay_id,idempotency_key,amount_paise,payment_method,reference,notes,received_by)
 values(p_restaurant_id,p_folio_id,v_folio.stay_id,p_idempotency_key,p_amount_paise,p_payment_method,nullif(trim(p_reference),''),nullif(trim(p_notes),''),v_user)
 returning id into v_payment_id;
 update public.hospitality_guest_folios set paid_paise=paid_paise+p_amount_paise,
  settled_at=case when paid_paise+p_amount_paise=total_paise then now() else null end,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_folio_id;
 return v_payment_id;
end;
$$;
revoke all on function public.record_hospitality_folio_payment(uuid,uuid,bigint,text,uuid,text,text) from public,anon;
grant execute on function public.record_hospitality_folio_payment(uuid,uuid,bigint,text,uuid,text,text) to authenticated;
commit;
notify pgrst,'reload schema';
