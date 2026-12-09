begin;
create extension if not exists btree_gist with schema extensions;
create table if not exists public.web_pos_hall_bookings (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict, hall_id uuid not null,
 booking_reference text not null default ('FH-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,10))),
 event_name text not null check(length(trim(event_name)) between 1 and 160),
 event_type text not null check(event_type in ('bni_meeting','doctor_meeting','birthday_party','business_meeting','conference','other')),
 organiser_name text not null check(length(trim(organiser_name)) between 1 and 160),
 organiser_mobile text check(organiser_mobile is null or length(trim(organiser_mobile)) between 5 and 25),
 organiser_email text check(organiser_email is null or length(trim(organiser_email))<=254),
 starts_at timestamptz not null, ends_at timestamptz not null,
 expected_guests integer not null check(expected_guests between 1 and 10000),
 event_requirements text, total_amount_paise bigint not null default 0 check(total_amount_paise>=0),
 advance_amount_paise bigint not null default 0 check(advance_amount_paise>=0 and advance_amount_paise<=total_amount_paise),
 outstanding_amount_paise bigint generated always as (total_amount_paise-advance_amount_paise) stored,
 status text not null default 'pending' check(status in ('pending','confirmed','cancelled','completed')),
 created_by uuid references auth.users(id) on delete set null, updated_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,booking_reference),
 constraint web_pos_hall_bookings_valid_period check(ends_at>starts_at),
 constraint web_pos_hall_bookings_hall_same_tenant_fk foreign key(restaurant_id,hall_id) references public.web_pos_halls(restaurant_id,id) on delete restrict,
 constraint web_pos_hall_bookings_no_overlap exclude using gist (restaurant_id with =,hall_id with =,tstzrange(starts_at,ends_at,'[)') with &&) where(status in ('pending','confirmed'))
);
create index if not exists web_pos_hall_bookings_tenant_start_idx on public.web_pos_hall_bookings(restaurant_id,starts_at desc);
create index if not exists web_pos_hall_bookings_hall_start_idx on public.web_pos_hall_bookings(restaurant_id,hall_id,starts_at);
alter table public.web_pos_hall_bookings enable row level security;
revoke all on public.web_pos_hall_bookings from anon,authenticated;
grant select,insert,update,delete on public.web_pos_hall_bookings to service_role;
commit;