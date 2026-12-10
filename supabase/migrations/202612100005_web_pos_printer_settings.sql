-- Restaurant-scoped browser printer preferences for Web POS.
-- This migration must be self-contained: a clean database may not have the
-- settings table yet.
begin;

create table if not exists public.web_pos_settings (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.web_pos_settings
  add column if not exists printer_name text not null default '' check (char_length(printer_name) <= 120),
  add column if not exists receipt_paper_width text not null default '80mm' check (receipt_paper_width in ('58mm','80mm','a4')),
  add column if not exists auto_print_receipt boolean not null default false,
  add column if not exists print_receipt_logo boolean not null default true;

alter table public.web_pos_settings enable row level security;
revoke all on public.web_pos_settings from anon;
grant select, insert, update, delete on public.web_pos_settings to authenticated;

drop policy if exists "web pos printer settings read admins" on public.web_pos_settings;
create policy "web pos printer settings read admins"
  on public.web_pos_settings for select to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner','manager']));

drop policy if exists "web pos printer settings manage admins" on public.web_pos_settings;
create policy "web pos printer settings manage admins"
  on public.web_pos_settings for all to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id, array['owner','manager']));

commit;
