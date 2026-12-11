-- Hotel-native guest folio: consolidated room charges and payment ledger.
begin;
create table if not exists public.hotel_guest_folios(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
 reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
 room_id uuid not null references public.hotel_rooms(id) on delete restrict,
 guest_id uuid not null references public.hotel_guests(id) on delete restrict,
 status text not null default 'open' check(status in ('open','closed')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(hotel_id,reservation_id)
);
create table if not exists public.hotel_guest_folio_charges(
 id uuid primary key default gen_random_uuid(),
 folio_id uuid not null references public.hotel_guest_folios(id) on delete restrict,
 source_type text not null check(source_type in ('food','laundry','room','other')),
 source_id uuid,
 description text not null,
 quantity numeric(10,3) not null default 1 check(quantity>0),
 unit_amount_paise bigint not null check(unit_amount_paise>=0),
 amount_paise bigint not null check(amount_paise>=0),
 created_at timestamptz not null default now(),
 unique(folio_id,source_type,source_id)
);
create index if not exists hotel_guest_folio_charges_history_idx
 on public.hotel_guest_folio_charges(folio_id,created_at);
create table if not exists public.hotel_guest_folio_payments(
 id uuid primary key default gen_random_uuid(),
 folio_id uuid not null references public.hotel_guest_folios(id) on delete restrict,
 amount_paise bigint not null check(amount_paise>0),
 payment_method text not null check(payment_method in ('cash','upi','card','bank_transfer')),
 reference text,
 notes text,
 received_by uuid references auth.users(id) on delete set null,
 received_at timestamptz not null default now()
);
create index if not exists hotel_guest_folio_payments_history_idx
 on public.hotel_guest_folio_payments(folio_id,received_at desc);
alter table public.hotel_guest_folios enable row level security;
alter table public.hotel_guest_folio_charges enable row level security;
alter table public.hotel_guest_folio_payments enable row level security;
revoke all on public.hotel_guest_folios,public.hotel_guest_folio_charges,public.hotel_guest_folio_payments from anon,authenticated;
grant all on public.hotel_guest_folios,public.hotel_guest_folio_charges,public.hotel_guest_folio_payments to service_role;

-- Staff can read folios/charges/payments for their hotel; only hotel admins
-- may create folio headers. Payment posting remains restricted to the RPC.
create policy hotel_guest_folios_member_read on public.hotel_guest_folios
 for select to authenticated using(public.is_hotel_member(hotel_id));
create policy hotel_guest_folios_admin_insert on public.hotel_guest_folios
 for insert to authenticated with check(public.has_hotel_admin_access(hotel_id));
create policy hotel_guest_folio_charges_member_read on public.hotel_guest_folio_charges
 for select to authenticated using(exists(select 1 from public.hotel_guest_folios f
  where f.id=folio_id and public.is_hotel_member(f.hotel_id)));
create policy hotel_guest_folio_payments_member_read on public.hotel_guest_folio_payments
 for select to authenticated using(exists(select 1 from public.hotel_guest_folios f
  where f.id=folio_id and public.is_hotel_member(f.hotel_id)));
grant select,insert on public.hotel_guest_folios to authenticated;
grant select on public.hotel_guest_folio_charges,public.hotel_guest_folio_payments to authenticated;

-- Backfill existing hotel food orders into the consolidated room folio.
insert into public.hotel_guest_folios(hotel_id,reservation_id,room_id,guest_id)
select distinct c.hotel_id,c.reservation_id,c.room_id,r.guest_id
from public.hotel_guest_folio_food_charges c
join public.hotel_reservations r on r.id=c.reservation_id and r.hotel_id=c.hotel_id
on conflict(hotel_id,reservation_id) do nothing;

insert into public.hotel_guest_folio_charges(folio_id,source_type,source_id,description,quantity,unit_amount_paise,amount_paise,created_at)
select f.id,'food',c.id,c.description,1,c.amount_paise,c.amount_paise,c.created_at
from public.hotel_guest_folio_food_charges c
join public.hotel_guest_folios f on f.hotel_id=c.hotel_id and f.reservation_id=c.reservation_id
on conflict(folio_id,source_type,source_id) do nothing;

-- Automatically mirror every new hotel food-order ledger entry into the
-- consolidated guest folio, so Kitchen orders immediately appear on the room bill.
create or replace function public.sync_hotel_food_charge_to_guest_folio()
returns trigger language plpgsql security definer set search_path=public,pg_temp
as $$
declare v_folio uuid; v_guest uuid;
begin
 select guest_id into v_guest from public.hotel_reservations
  where id=new.reservation_id and hotel_id=new.hotel_id;
 if v_guest is null then raise exception 'Hotel reservation guest not found'; end if;
 insert into public.hotel_guest_folios(hotel_id,reservation_id,room_id,guest_id)
 values(new.hotel_id,new.reservation_id,new.room_id,v_guest)
 on conflict(hotel_id,reservation_id) do update set updated_at=now()
 returning id into v_folio;
 insert into public.hotel_guest_folio_charges(folio_id,source_type,source_id,description,quantity,unit_amount_paise,amount_paise,created_at)
 values(v_folio,'food',new.id,new.description,1,new.amount_paise,new.amount_paise,new.created_at)
 on conflict(folio_id,source_type,source_id) do nothing;
 return new;
end $$;
drop trigger if exists hotel_food_charge_to_guest_folio on public.hotel_guest_folio_food_charges;
create trigger hotel_food_charge_to_guest_folio
 after insert on public.hotel_guest_folio_food_charges
 for each row execute function public.sync_hotel_food_charge_to_guest_folio();

-- Mirror posted laundry charges into the same guest room bill.
create or replace function public.sync_hotel_laundry_charge_to_guest_folio()
returns trigger language plpgsql security definer set search_path=public,pg_temp
as $$
declare v_folio uuid; v_room uuid; v_amount bigint;
begin
 if new.posting_status<>'posted' then return new; end if;
 select room_id into v_room from public.hotel_reservations
  where id=new.reservation_id and hotel_id=new.hotel_id;
 if v_room is null then raise exception 'Laundry folio reservation room not found'; end if;
 v_amount:=round(new.amount*100)::bigint;
 insert into public.hotel_guest_folios(hotel_id,reservation_id,room_id,guest_id)
 values(new.hotel_id,new.reservation_id,v_room,new.guest_id)
 on conflict(hotel_id,reservation_id) do update set updated_at=now()
 returning id into v_folio;
 insert into public.hotel_guest_folio_charges(folio_id,source_type,source_id,description,quantity,unit_amount_paise,amount_paise,created_at)
 values(v_folio,'laundry',new.id,'Laundry service',1,v_amount,v_amount,new.posted_at)
 on conflict(folio_id,source_type,source_id) do nothing;
 return new;
end $$;
drop trigger if exists hotel_laundry_charge_to_guest_folio on public.hotel_laundry_folio_charges;
create trigger hotel_laundry_charge_to_guest_folio
 after insert or update of posting_status on public.hotel_laundry_folio_charges
 for each row execute function public.sync_hotel_laundry_charge_to_guest_folio();

create or replace function public.record_hotel_guest_folio_payment(
 p_folio_id uuid,p_amount_paise bigint,p_payment_method text,p_reference text default null,p_notes text default null
) returns uuid
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
 v_user uuid:=auth.uid(); v_folio public.hotel_guest_folios%rowtype; v_total bigint; v_paid bigint; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select f.* into v_folio from public.hotel_guest_folios f
 join public.hotel_properties h on h.id=f.hotel_id
 where f.id=p_folio_id and exists(select 1 from public.restaurant_memberships m
  where m.restaurant_id=h.restaurant_id and m.user_id=v_user and m.status='active'
  and m.role in ('owner','manager','server')) for update;
 if not found then raise exception 'Hotel folio not found or access denied' using errcode='42501'; end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_payment_method not in ('cash','upi','card','bank_transfer')
  or coalesce(length(p_reference),0)>120 or coalesce(length(p_notes),0)>500 then
  raise exception 'Invalid payment details' using errcode='22023';
 end if;
 select coalesce(sum(amount_paise),0) into v_total from public.hotel_guest_folio_charges where folio_id=p_folio_id;
 select coalesce(sum(amount_paise),0) into v_paid from public.hotel_guest_folio_payments where folio_id=p_folio_id;
 if p_amount_paise>v_total-v_paid then raise exception 'Payment exceeds outstanding room bill' using errcode='22003'; end if;
 insert into public.hotel_guest_folio_payments(folio_id,amount_paise,payment_method,reference,notes,received_by)
 values(p_folio_id,p_amount_paise,p_payment_method,nullif(trim(p_reference),''),nullif(trim(p_notes),''),v_user)
 returning id into v_id;
 return v_id;
end $$;
revoke all on function public.record_hotel_guest_folio_payment(uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_hotel_guest_folio_payment(uuid,bigint,text,text,text) to authenticated;
commit;
notify pgrst,'reload schema';
