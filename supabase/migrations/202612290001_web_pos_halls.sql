begin;

create table if not exists public.web_pos_halls (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(length(trim(name)) between 1 and 120),
 description text check(description is null or length(description)<=1000),
 capacity integer not null check(capacity between 1 and 10000),
 facilities jsonb not null default '[]'::jsonb check(jsonb_typeof(facilities)='array'),
 seating_arrangements text[] not null default '{}'::text[] check(seating_arrangements <@ array['theatre','classroom','u_shape','conference','birthday_party']::text[]),
 hourly_rent_paise bigint not null default 0 check(hourly_rent_paise>=0),
 half_day_rent_paise bigint not null default 0 check(half_day_rent_paise>=0),
 full_day_rent_paise bigint not null default 0 check(full_day_rent_paise>=0),
 is_active boolean not null default true,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id)
);
create unique index if not exists web_pos_halls_tenant_name_active_idx on public.web_pos_halls(restaurant_id,lower(name)) where is_active;
create index if not exists web_pos_halls_tenant_active_idx on public.web_pos_halls(restaurant_id,is_active,name);
alter table public.web_pos_halls enable row level security;
revoke all on public.web_pos_halls from anon,authenticated;
grant select,insert,update,delete on public.web_pos_halls to service_role;
comment on table public.web_pos_halls is 'Tenant-scoped Web POS function halls. All access is mediated by hospitality-hall-management with membership and role validation.';

commit;
