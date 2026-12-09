begin;
create table if not exists public.web_pos_event_packages (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(length(trim(name)) between 1 and 120),
 package_type text not null check(package_type in ('breakfast','lunch','dinner','snacks','beverages','bni_meeting','doctor_meeting','birthday_party','custom')),
 description text, items jsonb not null default '[]'::jsonb check(jsonb_typeof(items)='array'),
 price_per_person_paise bigint not null check(price_per_person_paise>=0),
 min_guests integer not null default 1 check(min_guests between 1 and 10000),
 max_guests integer not null check(max_guests between min_guests and 10000),
 is_active boolean not null default true, created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(), unique(restaurant_id,id)
);
create unique index if not exists web_pos_event_packages_tenant_name_active_idx on public.web_pos_event_packages(restaurant_id,lower(name)) where is_active;
create index if not exists web_pos_event_packages_tenant_type_idx on public.web_pos_event_packages(restaurant_id,package_type,is_active);
alter table public.web_pos_event_packages enable row level security;
revoke all on public.web_pos_event_packages from anon,authenticated;
grant select,insert,update,delete on public.web_pos_event_packages to service_role;
commit;