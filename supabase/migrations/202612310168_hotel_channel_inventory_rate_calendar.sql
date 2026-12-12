-- HCM-PR2: central room inventory and rate calendar.
begin;

alter table public.hotel_tariffs
  add column if not exists is_refundable boolean not null default true,
  add column if not exists minimum_stay_nights integer not null default 1,
  add column if not exists maximum_stay_nights integer,
  add column if not exists closed_to_arrival boolean not null default false,
  add column if not exists closed_to_departure boolean not null default false;

do $$
begin
  if not exists (select 1 from pg_constraint where conname='hotel_tariffs_minimum_stay_positive') then
    alter table public.hotel_tariffs add constraint hotel_tariffs_minimum_stay_positive check (minimum_stay_nights between 1 and 365);
  end if;
  if not exists (select 1 from pg_constraint where conname='hotel_tariffs_maximum_stay_valid') then
    alter table public.hotel_tariffs add constraint hotel_tariffs_maximum_stay_valid check (maximum_stay_nights is null or maximum_stay_nights between minimum_stay_nights and 365);
  end if;
end $$;

update public.hotel_tariffs set is_refundable=false where rate_plan='non_refundable' and is_refundable=true;

create or replace function public.hotel_enforce_non_refundable_tariff()
returns trigger language plpgsql set search_path=''
as $function$
begin
  if new.rate_plan='non_refundable' then new.is_refundable:=false; end if;
  return new;
end;
$function$;

drop trigger if exists hotel_tariffs_non_refundable_guard on public.hotel_tariffs;
create trigger hotel_tariffs_non_refundable_guard
before insert or update of rate_plan,is_refundable on public.hotel_tariffs
for each row execute function public.hotel_enforce_non_refundable_tariff();

create table if not exists public.hotel_channel_inventory (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  room_type_id uuid not null,
  scope_type text not null default 'room_type' check (scope_type in ('room_type','room')),
  scope_id uuid not null,
  room_id uuid,
  stay_date date not null,
  allotment integer check (allotment is null or allotment between 0 and 10000),
  stop_sell boolean not null default false,
  status_override text check (status_override is null or status_override in ('blocked','out_of_service')),
  minimum_stay_nights integer check (minimum_stay_nights is null or minimum_stay_nights between 1 and 365),
  maximum_stay_nights integer check (maximum_stay_nights is null or maximum_stay_nights between 1 and 365),
  closed_to_arrival boolean not null default false,
  closed_to_departure boolean not null default false,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade,
  foreign key (hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete cascade,
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete cascade,
  check (
    (scope_type='room_type' and scope_id=room_type_id and room_id is null) or
    (scope_type='room' and room_id is not null and scope_id=room_id)
  ),
  check (maximum_stay_nights is null or minimum_stay_nights is null or maximum_stay_nights>=minimum_stay_nights),
  unique (hotel_id,connection_id,room_type_id,scope_type,scope_id,stay_date)
);

create table if not exists public.hotel_rate_calendar (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  tariff_id uuid not null,
  stay_date date not null,
  nightly_rate numeric(12,2) not null check (nightly_rate between 0 and 100000000),
  extra_adult_rate numeric(12,2) not null default 0 check (extra_adult_rate between 0 and 100000000),
  extra_child_rate numeric(12,2) not null default 0 check (extra_child_rate between 0 and 100000000),
  is_refundable boolean not null default true,
  minimum_stay_nights integer not null default 1 check (minimum_stay_nights between 1 and 365),
  maximum_stay_nights integer check (maximum_stay_nights is null or maximum_stay_nights between 1 and 365),
  closed_to_arrival boolean not null default false,
  closed_to_departure boolean not null default false,
  season_label text,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (hotel_id,tariff_id) references public.hotel_tariffs(hotel_id,id) on delete cascade,
  check (maximum_stay_nights is null or maximum_stay_nights>=minimum_stay_nights),
  unique (hotel_id,tariff_id,stay_date)
);

create table if not exists public.hotel_channel_rate_mappings (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  tariff_id uuid not null,
  external_rate_plan_id text not null check (char_length(trim(external_rate_plan_id)) between 1 and 160),
  external_rate_plan_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade,
  foreign key (hotel_id,tariff_id) references public.hotel_tariffs(hotel_id,id) on delete cascade,
  unique (hotel_id,id),
  unique (connection_id,tariff_id)
);

create index if not exists hotel_channel_inventory_calendar_idx
  on public.hotel_channel_inventory(hotel_id,connection_id,stay_date,room_type_id);
create index if not exists hotel_rate_calendar_dates_idx
  on public.hotel_rate_calendar(hotel_id,tariff_id,stay_date);
create index if not exists hotel_channel_rate_mappings_connection_idx
  on public.hotel_channel_rate_mappings(hotel_id,connection_id);

alter table public.hotel_channel_inventory enable row level security;
alter table public.hotel_rate_calendar enable row level security;
alter table public.hotel_channel_rate_mappings enable row level security;

revoke all on public.hotel_channel_inventory,public.hotel_rate_calendar,public.hotel_channel_rate_mappings from anon;
grant select,insert,update,delete on public.hotel_channel_inventory,public.hotel_rate_calendar,public.hotel_channel_rate_mappings to authenticated;
grant all on public.hotel_channel_inventory,public.hotel_rate_calendar,public.hotel_channel_rate_mappings to service_role;

drop policy if exists hotel_channel_inventory_member_read on public.hotel_channel_inventory;
create policy hotel_channel_inventory_member_read on public.hotel_channel_inventory
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_channel_inventory_admin_manage on public.hotel_channel_inventory;
create policy hotel_channel_inventory_admin_manage on public.hotel_channel_inventory
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_rate_calendar_member_read on public.hotel_rate_calendar;
create policy hotel_rate_calendar_member_read on public.hotel_rate_calendar
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_rate_calendar_admin_manage on public.hotel_rate_calendar;
create policy hotel_rate_calendar_admin_manage on public.hotel_rate_calendar
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_channel_rate_mappings_member_read on public.hotel_channel_rate_mappings;
create policy hotel_channel_rate_mappings_member_read on public.hotel_channel_rate_mappings
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_channel_rate_mappings_admin_manage on public.hotel_channel_rate_mappings;
create policy hotel_channel_rate_mappings_admin_manage on public.hotel_channel_rate_mappings
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

comment on table public.hotel_channel_inventory is
  'Per-channel per-date inventory controls. Available units are calculated from actual hotel rooms and active reservations, not stored as a stale counter.';
comment on table public.hotel_rate_calendar is
  'Per-tariff nightly overrides. Missing dates fall back to the matching hotel_tariffs base rate and restrictions.';
comment on table public.hotel_channel_rate_mappings is
  'Validated mapping between a channel connection and a Funtastik hotel tariff/rate plan.';

commit;
