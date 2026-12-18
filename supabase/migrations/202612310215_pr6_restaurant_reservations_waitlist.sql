begin;

alter table public.dining_tables
  add column if not exists seating_capacity integer not null default 2 check (seating_capacity between 1 and 50);

alter table public.dining_table_reservations
  add column if not exists booking_reference text,
  add column if not exists guest_email text,
  add column if not exists source text not null default 'staff' check (source in ('staff','walk_in','public')),
  add column if not exists deposit_amount_paise bigint not null default 0 check (deposit_amount_paise >= 0),
  add column if not exists deposit_payment_mode text check (deposit_payment_mode is null or deposit_payment_mode in ('cash','upi','card','online')),
  add column if not exists estimated_wait_minutes integer check (estimated_wait_minutes is null or estimated_wait_minutes between 0 and 1440),
  add column if not exists reminder_sent_at timestamptz,
  add column if not exists order_id uuid,
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_reason text,
  add column if not exists seated_at timestamptz,
  add column if not exists no_show_at timestamptz;

update public.dining_table_reservations
set booking_reference = 'RSV-' || upper(substr(replace(id::text,'-',''),1,10))
where booking_reference is null;
alter table public.dining_table_reservations alter column booking_reference set not null;
create unique index if not exists dining_table_reservations_reference_uidx
  on public.dining_table_reservations(restaurant_id,booking_reference);
create index if not exists dining_table_reservations_calendar_idx
  on public.dining_table_reservations(restaurant_id,reservation_at,status);
create index if not exists dining_table_reservations_guest_phone_idx
  on public.dining_table_reservations(restaurant_id,guest_phone,reservation_at desc);

do $$
begin
 if not exists(select 1 from pg_constraint where conname='dining_table_reservations_order_fk' and conrelid='public.dining_table_reservations'::regclass) then
  alter table public.dining_table_reservations add constraint dining_table_reservations_order_fk
   foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete set null;
 end if;
end $$;

create table if not exists public.dining_table_waitlist (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 guest_name text not null check(char_length(trim(guest_name)) between 1 and 120),
 guest_phone text not null check(char_length(trim(guest_phone)) between 5 and 25),
 guest_email text,
 party_size integer not null check(party_size between 1 and 50),
 quoted_wait_minutes integer not null check(quoted_wait_minutes between 0 and 1440),
 status text not null default 'waiting' check(status in ('waiting','notified','seated','cancelled','expired')),
 notes text not null default '',
 source text not null default 'staff' check(source in ('staff','walk_in','public')),
 position_number integer,
 notified_at timestamptz,
 seated_at timestamptz,
 expires_at timestamptz not null default (now()+interval '4 hours'),
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id)
);
create index if not exists dining_table_waitlist_queue_idx
 on public.dining_table_waitlist(restaurant_id,status,created_at)
 where status in ('waiting','notified');
alter table public.dining_table_waitlist enable row level security;
revoke all on public.dining_table_waitlist from anon,public;
grant select,insert,update,delete on public.dining_table_waitlist to authenticated;
drop policy if exists dining_table_waitlist_read on public.dining_table_waitlist;
create policy dining_table_waitlist_read on public.dining_table_waitlist for select to authenticated
 using(public.is_restaurant_member(restaurant_id));
drop policy if exists dining_table_waitlist_manage on public.dining_table_waitlist;
create policy dining_table_waitlist_manage on public.dining_table_waitlist for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier']));

create table if not exists public.dining_table_reservation_deposits (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 reservation_id uuid not null,
 amount_paise bigint not null check(amount_paise>0),
 payment_mode text not null check(payment_mode in ('cash','upi','card','online')),
 reference text,
 recorded_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,reservation_id) references public.dining_table_reservations(restaurant_id,id) on delete restrict
);
alter table public.dining_table_reservation_deposits enable row level security;
revoke all on public.dining_table_reservation_deposits from anon,public;
grant select,insert on public.dining_table_reservation_deposits to authenticated;
drop policy if exists dining_table_reservation_deposits_read on public.dining_table_reservation_deposits;
create policy dining_table_reservation_deposits_read on public.dining_table_reservation_deposits for select to authenticated
 using(public.is_restaurant_member(restaurant_id));
drop policy if exists dining_table_reservation_deposits_insert on public.dining_table_reservation_deposits;
create policy dining_table_reservation_deposits_insert on public.dining_table_reservation_deposits for insert to authenticated
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier']) and recorded_by=auth.uid());

create or replace function public.restaurant_reservation_availability(
 p_restaurant_id uuid,p_reservation_at timestamptz,p_duration_minutes integer,p_party_size integer
) returns table(table_id uuid,table_name text,seating_capacity integer)
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if p_duration_minutes not between 15 and 720 or p_party_size not between 1 and 50 then raise exception 'invalid_reservation_parameters'; end if;
 if not public.is_restaurant_member(p_restaurant_id) then raise exception 'restaurant_access_denied'; end if;
 return query
 select t.id,t.name,t.seating_capacity
 from public.dining_tables t
 where t.restaurant_id=p_restaurant_id and coalesce(t.is_active,true)
 and t.seating_capacity>=p_party_size
 and coalesce(t.operational_status,'ready')='ready'
 and not exists(
  select 1 from public.dining_table_reservation_assignments a
  join public.dining_table_reservations r on r.restaurant_id=a.restaurant_id and r.id=a.reservation_id
  where a.restaurant_id=t.restaurant_id and a.table_id=t.id
   and r.status in ('booked','seated')
   and tstzrange(r.reservation_at,r.reservation_at+make_interval(mins=>r.duration_minutes),'[)')
       && tstzrange(p_reservation_at,p_reservation_at+make_interval(mins=>p_duration_minutes),'[)')
 )
 order by t.seating_capacity,t.name;
end $$;
revoke all on function public.restaurant_reservation_availability(uuid,timestamptz,integer,integer) from public,anon;
grant execute on function public.restaurant_reservation_availability(uuid,timestamptz,integer,integer) to authenticated;

create or replace function public.create_restaurant_reservation(
 p_restaurant_id uuid,p_guest_name text,p_guest_phone text,p_guest_email text,p_party_size integer,
 p_reservation_at timestamptz,p_duration_minutes integer,p_table_id uuid,p_notes text,
 p_deposit_amount_paise bigint default 0,p_deposit_payment_mode text default null,p_source text default 'staff'
) returns table(reservation_id uuid,booking_reference text)
language plpgsql security definer set search_path=public,pg_temp as $$
declare v_id uuid; v_ref text; v_capacity integer; v_name text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then raise exception 'restaurant_access_denied'; end if;
 if length(trim(coalesce(p_guest_name,''))) not between 1 and 120 or length(trim(coalesce(p_guest_phone,''))) not between 5 and 25 then raise exception 'guest_details_required'; end if;
 if p_party_size not between 1 and 50 or p_duration_minutes not between 15 and 720 or p_reservation_at < now()-interval '5 minutes' then raise exception 'invalid_reservation_parameters'; end if;
 if p_deposit_amount_paise<0 or (p_deposit_amount_paise>0 and p_deposit_payment_mode not in ('cash','upi','card','online')) then raise exception 'invalid_deposit'; end if;
 if p_source not in ('staff','walk_in','public') then raise exception 'invalid_source'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||date_trunc('minute',p_reservation_at)::text,0));
 select t.seating_capacity,t.name into v_capacity,v_name from public.dining_tables t
 where t.id=p_table_id and t.restaurant_id=p_restaurant_id and t.seating_capacity>=p_party_size
 and coalesce(t.is_active,true) and coalesce(t.operational_status,'ready')='ready'
 and not exists(select 1 from public.dining_table_reservation_assignments a
 join public.dining_table_reservations r on r.restaurant_id=a.restaurant_id and r.id=a.reservation_id
 where a.restaurant_id=p_restaurant_id and a.table_id=p_table_id and r.status in ('booked','seated')
 and tstzrange(r.reservation_at,r.reservation_at+make_interval(mins=>r.duration_minutes),'[)')
 && tstzrange(p_reservation_at,p_reservation_at+make_interval(mins=>p_duration_minutes),'[)')
 ) for update;
 if v_capacity is null then raise exception 'table_unavailable'; end if;
 v_id:=gen_random_uuid(); v_ref:='RSV-'||upper(substr(replace(v_id::text,'-',''),1,10));
 insert into public.dining_table_reservations(id,restaurant_id,guest_name,guest_phone,guest_email,party_size,reservation_at,duration_minutes,status,notes,idempotency_key,created_by,booking_reference,source,deposit_amount_paise,deposit_payment_mode)
 values(v_id,p_restaurant_id,trim(p_guest_name),trim(p_guest_phone),nullif(trim(coalesce(p_guest_email,'')),''),p_party_size,p_reservation_at,p_duration_minutes,'booked',coalesce(p_notes,''),gen_random_uuid()::text,auth.uid(),v_ref,p_source,p_deposit_amount_paise,p_deposit_payment_mode);
 insert into public.dining_table_reservation_assignments(restaurant_id,reservation_id,table_id) values(p_restaurant_id,v_id,p_table_id);
 if p_deposit_amount_paise>0 then
  insert into public.dining_table_reservation_deposits(restaurant_id,reservation_id,amount_paise,payment_mode,recorded_by)
  values(p_restaurant_id,v_id,p_deposit_amount_paise,p_deposit_payment_mode,auth.uid());
 end if;
 return query select v_id,v_ref;
end $$;
revoke all on function public.create_restaurant_reservation(uuid,text,text,text,integer,timestamptz,integer,uuid,text,bigint,text,text) from public,anon;
grant execute on function public.create_restaurant_reservation(uuid,text,text,text,integer,timestamptz,integer,uuid,text,bigint,text,text) to authenticated;

create or replace function public.add_restaurant_waitlist(
 p_restaurant_id uuid,p_guest_name text,p_guest_phone text,p_party_size integer,p_quoted_wait_minutes integer,p_notes text default ''
) returns table(waitlist_id uuid,position_number integer)
language plpgsql security definer set search_path=public,pg_temp as $$
declare v_id uuid; v_position integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then raise exception 'restaurant_access_denied'; end if;
 if length(trim(coalesce(p_guest_name,''))) not between 1 and 120 or length(trim(coalesce(p_guest_phone,''))) not between 5 and 25 or p_party_size not between 1 and 50 or p_quoted_wait_minutes not between 0 and 1440 then raise exception 'invalid_waitlist_entry'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||'waitlist',0));
 select coalesce(max(w.position_number),0)+1 into v_position from public.dining_table_waitlist w where w.restaurant_id=p_restaurant_id and w.status in ('waiting','notified');
 insert into public.dining_table_waitlist(restaurant_id,guest_name,guest_phone,party_size,quoted_wait_minutes,position_number,notes,created_by)
 values(p_restaurant_id,trim(p_guest_name),trim(p_guest_phone),p_party_size,p_quoted_wait_minutes,v_position,coalesce(p_notes,''),auth.uid()) returning id into v_id;
 return query select v_id,v_position;
end $$;
revoke all on function public.add_restaurant_waitlist(uuid,text,text,integer,integer,text) from public,anon;
grant execute on function public.add_restaurant_waitlist(uuid,text,text,integer,integer,text) to authenticated;

create or replace function public.update_restaurant_reservation_status(
 p_restaurant_id uuid,p_reservation_id uuid,p_status text,p_reason text default null
) returns void language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then raise exception 'restaurant_access_denied'; end if;
 if p_status not in ('seated','completed','cancelled','no_show') then raise exception 'invalid_reservation_status'; end if;
 update public.dining_table_reservations set status=p_status,updated_at=now(),
  seated_at=case when p_status='seated' then now() else seated_at end,
  cancelled_at=case when p_status='cancelled' then now() else cancelled_at end,
  cancellation_reason=case when p_status='cancelled' then left(coalesce(p_reason,''),500) else cancellation_reason end,
  no_show_at=case when p_status='no_show' then now() else no_show_at end
 where restaurant_id=p_restaurant_id and id=p_reservation_id and status='booked';
 if not found then raise exception 'reservation_not_found_or_not_booked'; end if;
end $$;
revoke all on function public.update_restaurant_reservation_status(uuid,uuid,text,text) from public,anon;
grant execute on function public.update_restaurant_reservation_status(uuid,uuid,text,text) to authenticated;

commit;
