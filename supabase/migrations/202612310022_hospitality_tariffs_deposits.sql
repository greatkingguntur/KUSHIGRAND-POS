-- PR5B: room tariff snapshots, additional folio charges and reservation deposits.
-- Property-collected deposits are not subscription or online checkout payments.
begin;

alter table public.hospitality_guest_stays
  add column if not exists tariff_paise_snapshot bigint,
  add column if not exists tariff_basis_snapshot text,
  add column if not exists tariff_snapshot_at timestamptz;

update public.hospitality_guest_stays s
set tariff_paise_snapshot = r.tariff_paise,
    tariff_basis_snapshot = r.tariff_basis,
    tariff_snapshot_at = coalesce(s.tariff_snapshot_at, s.actual_check_in_at)
from public.hospitality_rooms r
where r.restaurant_id=s.restaurant_id and r.id=s.room_id
  and s.tariff_paise_snapshot is null;

create or replace function public.hospitality_snapshot_room_tariff()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_room public.hospitality_rooms%rowtype;
begin
  select * into v_room from public.hospitality_rooms
  where restaurant_id=new.restaurant_id and id=new.room_id;
  if not found then raise exception 'stay_room_not_found' using errcode='P0002'; end if;
  new.tariff_paise_snapshot := v_room.tariff_paise;
  new.tariff_basis_snapshot := v_room.tariff_basis;
  new.tariff_snapshot_at := coalesce(new.tariff_snapshot_at,new.actual_check_in_at,now());
  return new;
end;
$$;
drop trigger if exists hospitality_guest_stays_snapshot_room_tariff on public.hospitality_guest_stays;
create trigger hospitality_guest_stays_snapshot_room_tariff
before insert on public.hospitality_guest_stays
for each row execute function public.hospitality_snapshot_room_tariff();

alter table public.hospitality_folio_charges
  add column if not exists idempotency_key uuid;
create unique index if not exists hospitality_folio_charges_idempotency_uq
  on public.hospitality_folio_charges(restaurant_id,folio_id,idempotency_key)
  where idempotency_key is not null;

create table if not exists public.hospitality_reservation_deposits (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  reservation_id uuid not null,
  folio_id uuid,
  entry_type text not null check(entry_type in ('received','applied')),
  amount_paise bigint not null check(amount_paise>0),
  payment_method text not null check(payment_method in ('cash','upi','card','bank_transfer')),
  idempotency_key uuid not null,
  reference text check(reference is null or char_length(reference)<=120),
  notes text check(notes is null or char_length(notes)<=500),
  received_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,idempotency_key),
  foreign key(restaurant_id,reservation_id)
    references public.hospitality_reservations(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,folio_id)
    references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
  check((entry_type='received' and folio_id is null) or (entry_type='applied' and folio_id is not null))
);
create index if not exists hospitality_reservation_deposits_history_idx
 on public.hospitality_reservation_deposits(restaurant_id,reservation_id,created_at desc);
create index if not exists hospitality_reservation_deposits_folio_idx
 on public.hospitality_reservation_deposits(restaurant_id,folio_id) where folio_id is not null;
alter table public.hospitality_reservation_deposits enable row level security;
revoke all on public.hospitality_reservation_deposits from anon,authenticated;
grant all on public.hospitality_reservation_deposits to service_role;

create or replace function public.record_hospitality_reservation_deposit(
 p_restaurant_id uuid,p_reservation_id uuid,p_amount_paise bigint,p_payment_method text,
 p_idempotency_key uuid,p_reference text default null,p_notes text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_reservation public.hospitality_reservations%rowtype;
 v_existing public.hospitality_reservation_deposits%rowtype; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Reservation deposit access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_idempotency_key is null
  or p_payment_method is null or p_payment_method not in ('cash','upi','card','bank_transfer')
  or coalesce(char_length(p_reference),0)>120 or coalesce(char_length(p_notes),0)>500 then
  raise exception 'Invalid reservation deposit details' using errcode='22023'; end if;
 select * into v_reservation from public.hospitality_reservations
  where restaurant_id=p_restaurant_id and id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 select * into v_existing from public.hospitality_reservation_deposits
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.reservation_id<>p_reservation_id or v_existing.entry_type<>'received'
   or v_existing.amount_paise<>p_amount_paise or v_existing.payment_method<>p_payment_method then
   raise exception 'Idempotency key already used for a different deposit' using errcode='22023'; end if;
  return v_existing.id;
 end if;
 insert into public.hospitality_reservation_deposits(
  restaurant_id,reservation_id,entry_type,amount_paise,payment_method,idempotency_key,reference,notes,received_by
 ) values(p_restaurant_id,p_reservation_id,'received',p_amount_paise,p_payment_method,
  p_idempotency_key,nullif(trim(p_reference),''),nullif(trim(p_notes),''),v_user)
 returning id into v_id;
 return v_id;
end;
$$;

create or replace function public.apply_hospitality_reservation_deposit(
 p_restaurant_id uuid,p_reservation_id uuid,p_folio_id uuid,p_amount_paise bigint,
 p_payment_method text,p_idempotency_key uuid,p_reference text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_res public.hospitality_reservations%rowtype;
 v_folio public.hospitality_guest_folios%rowtype; v_existing public.hospitality_reservation_deposits%rowtype;
 v_available bigint; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Deposit application requires manager access' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_idempotency_key is null
  or p_payment_method is null or p_payment_method not in ('cash','upi','card','bank_transfer') then
  raise exception 'Invalid deposit application' using errcode='22023'; end if;
 select * into v_res from public.hospitality_reservations
  where restaurant_id=p_restaurant_id and id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and id=p_folio_id and stay_id in
   (select id from public.hospitality_guest_stays where restaurant_id=p_restaurant_id and reservation_id=p_reservation_id)
  for update;
 if not found then raise exception 'Folio does not belong to this reservation stay' using errcode='23503'; end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;
 select * into v_existing from public.hospitality_reservation_deposits
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.reservation_id<>p_reservation_id or v_existing.folio_id<>p_folio_id
   or v_existing.entry_type<>'applied' or v_existing.amount_paise<>p_amount_paise then
   raise exception 'Idempotency key already used for a different application' using errcode='22023'; end if;
  return v_existing.id;
 end if;
 select coalesce(sum(case when entry_type='received' then amount_paise else -amount_paise end),0)
 into v_available from public.hospitality_reservation_deposits
 where restaurant_id=p_restaurant_id and reservation_id=p_reservation_id;
 if p_amount_paise>v_available then raise exception 'Deposit application exceeds unapplied deposit balance' using errcode='22003'; end if;
 if p_amount_paise>v_folio.total_paise-v_folio.paid_paise then
  raise exception 'Deposit exceeds folio outstanding balance' using errcode='22003'; end if;
 insert into public.hospitality_reservation_deposits(
  restaurant_id,reservation_id,folio_id,entry_type,amount_paise,payment_method,idempotency_key,reference,received_by
 ) values(p_restaurant_id,p_reservation_id,p_folio_id,'applied',p_amount_paise,p_payment_method,
  p_idempotency_key,nullif(trim(p_reference),''),v_user) returning id into v_id;
 insert into public.hospitality_folio_payments(
  restaurant_id,folio_id,stay_id,idempotency_key,amount_paise,payment_method,reference,notes,received_by
 ) values(p_restaurant_id,p_folio_id,v_folio.stay_id,p_idempotency_key,p_amount_paise,p_payment_method,
  nullif(trim(p_reference),''),'Reservation deposit applied to guest folio',v_user);
 update public.hospitality_guest_folios set paid_paise=paid_paise+p_amount_paise,
  settled_at=case when paid_paise+p_amount_paise=total_paise then now() else null end,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_folio_id;
 return v_id;
end;
$$;

create or replace function public.add_hospitality_folio_extra_charge(
 p_restaurant_id uuid,p_stay_id uuid,p_charge_type text,p_description text,
 p_quantity numeric,p_unit_amount_paise bigint,p_idempotency_key uuid,p_notes text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_stay public.hospitality_guest_stays%rowtype;
 v_folio public.hospitality_guest_folios%rowtype; v_existing public.hospitality_folio_charges%rowtype;
 v_amount bigint; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Folio charge access required' using errcode='42501'; end if;
 if p_charge_type is null or p_charge_type not in ('other','laundry','food_beverage')
  or p_description is null or char_length(trim(p_description)) not between 1 and 240
  or p_quantity is null or p_quantity<=0 or p_quantity>10000
  or p_unit_amount_paise is null or p_unit_amount_paise<0 or p_unit_amount_paise>100000000
  or p_idempotency_key is null then
  raise exception 'Invalid additional charge details' using errcode='22023'; end if;
 v_amount:=round(p_quantity*p_unit_amount_paise)::bigint;
 if v_amount<0 or v_amount>100000000 then raise exception 'Charge amount exceeds limit' using errcode='22003'; end if;
 select * into v_stay from public.hospitality_guest_stays
  where restaurant_id=p_restaurant_id and id=p_stay_id and status='active' for update;
 if not found then raise exception 'Active guest stay not found' using errcode='P0002'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and stay_id=p_stay_id for update;
 if not found then insert into public.hospitality_guest_folios(restaurant_id,stay_id)
  values(p_restaurant_id,p_stay_id) returning * into v_folio; end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;
 select * into v_existing from public.hospitality_folio_charges
  where restaurant_id=p_restaurant_id and folio_id=v_folio.id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.stay_id<>p_stay_id or v_existing.amount_paise<>v_amount or v_existing.charge_type<>p_charge_type then
   raise exception 'Idempotency key already used for a different charge' using errcode='22023'; end if;
  return v_existing.id;
 end if;
 insert into public.hospitality_folio_charges(
  restaurant_id,folio_id,stay_id,charge_type,description,quantity,unit_amount_paise,amount_paise,
  created_by,idempotency_key
 ) values(p_restaurant_id,v_folio.id,p_stay_id,p_charge_type,left(trim(p_description),240),
  p_quantity,p_unit_amount_paise,v_amount,v_user,p_idempotency_key) returning id into v_id;
 update public.hospitality_guest_folios set subtotal_paise=subtotal_paise+v_amount,
  total_paise=total_paise+v_amount,updated_at=now()
 where restaurant_id=p_restaurant_id and id=v_folio.id;
 return v_id;
end;
$$;

create or replace function public.post_hospitality_room_tariff(
 p_restaurant_id uuid,p_stay_id uuid,p_idempotency_key uuid
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_stay public.hospitality_guest_stays%rowtype;
 v_folio public.hospitality_guest_folios%rowtype; v_existing public.hospitality_folio_charges%rowtype;
 v_units bigint; v_amount bigint; v_id uuid; v_unit_label text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Room tariff posting requires manager access' using errcode='42501'; end if;
 if p_idempotency_key is null then raise exception 'Idempotency key required' using errcode='22023'; end if;
 select * into v_stay from public.hospitality_guest_stays
  where restaurant_id=p_restaurant_id and id=p_stay_id for update;
 if not found then raise exception 'Guest stay not found' using errcode='P0002'; end if;
 if v_stay.tariff_paise_snapshot is null or v_stay.tariff_basis_snapshot is null then
  raise exception 'Room tariff snapshot unavailable' using errcode='55000'; end if;
 if v_stay.tariff_basis_snapshot='per_night' then
  v_units:=greatest(1,ceil(extract(epoch from (v_stay.expected_check_out_at-v_stay.actual_check_in_at))/86400.0)::bigint);
  v_unit_label:='night(s)';
 elsif v_stay.tariff_basis_snapshot='per_day' then
  v_units:=greatest(1,ceil(extract(epoch from (v_stay.expected_check_out_at-v_stay.actual_check_in_at))/86400.0)::bigint);
  v_unit_label:='day(s)';
 else
  v_units:=greatest(1,ceil(extract(epoch from (v_stay.expected_check_out_at-v_stay.actual_check_in_at))/3600.0)::bigint);
  v_unit_label:='hour(s)';
 end if;
 v_amount:=v_units*v_stay.tariff_paise_snapshot;
 if v_amount>100000000 then raise exception 'Room tariff exceeds supported limit' using errcode='22003'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and stay_id=p_stay_id for update;
 if not found then insert into public.hospitality_guest_folios(restaurant_id,stay_id)
  values(p_restaurant_id,p_stay_id) returning * into v_folio; end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;
 select * into v_existing from public.hospitality_folio_charges
  where restaurant_id=p_restaurant_id and folio_id=v_folio.id and idempotency_key=p_idempotency_key;
 if found then return v_existing.id; end if;
 insert into public.hospitality_folio_charges(
  restaurant_id,folio_id,stay_id,charge_type,description,quantity,unit_amount_paise,amount_paise,created_by,idempotency_key
 ) values(p_restaurant_id,v_folio.id,p_stay_id,'room_tariff',
  'Room tariff for '||v_units||' '||v_unit_label,v_units,v_stay.tariff_paise_snapshot,v_amount,v_user,p_idempotency_key)
 returning id into v_id;
 update public.hospitality_guest_folios set subtotal_paise=subtotal_paise+v_amount,
  total_paise=total_paise+v_amount,updated_at=now()
 where restaurant_id=p_restaurant_id and id=v_folio.id;
 return v_id;
end;
$$;

revoke all on function public.hospitality_snapshot_room_tariff() from public,anon,authenticated;
revoke all on function public.record_hospitality_reservation_deposit(uuid,uuid,bigint,text,uuid,text,text) from public,anon;
revoke all on function public.apply_hospitality_reservation_deposit(uuid,uuid,uuid,bigint,text,uuid,text) from public,anon;
revoke all on function public.add_hospitality_folio_extra_charge(uuid,uuid,text,text,numeric,bigint,uuid,text) from public,anon;
revoke all on function public.post_hospitality_room_tariff(uuid,uuid,uuid) from public,anon;
grant execute on function public.record_hospitality_reservation_deposit(uuid,uuid,bigint,text,uuid,text,text) to authenticated;
grant execute on function public.apply_hospitality_reservation_deposit(uuid,uuid,uuid,bigint,text,uuid,text) to authenticated;
grant execute on function public.add_hospitality_folio_extra_charge(uuid,uuid,text,text,numeric,bigint,uuid,text) to authenticated;
grant execute on function public.post_hospitality_room_tariff(uuid,uuid,uuid) to authenticated;

commit;
notify pgrst,'reload schema';
