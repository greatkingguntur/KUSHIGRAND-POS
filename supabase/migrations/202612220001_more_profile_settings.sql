begin;
create table if not exists public.restaurant_profiles (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  display_name text not null check (char_length(trim(display_name)) between 1 and 160),
  phone text,
  email text,
  address text,
  business_type text not null default 'full_service' check (business_type in ('full_service','quick_service','cafe','bakery_sweets','cloud_kitchen','catering','other')),
  gstin text,
  gst_treatment text not null default 'not_registered' check (gst_treatment in ('not_registered','restaurant_5','specified_premises_18','exempt')),
  tax_mode text not null default 'exclusive' check (tax_mode in ('inclusive','exclusive')),
  updated_by uuid not null default auth.uid() references auth.users(id),
  updated_at timestamptz not null default now()
);
alter table public.restaurant_profiles enable row level security;
revoke all on public.restaurant_profiles from anon;
grant select,insert,update on public.restaurant_profiles to authenticated;
drop policy if exists restaurant_profiles_member_read on public.restaurant_profiles;
create policy restaurant_profiles_member_read on public.restaurant_profiles for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists restaurant_profiles_admin_write on public.restaurant_profiles;
create policy restaurant_profiles_admin_write on public.restaurant_profiles for all to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and updated_by=auth.uid());

create table if not exists public.restaurant_pos_settings (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  receipt_footer text not null default '' check (char_length(receipt_footer)<=500),
  timezone text not null default 'Asia/Kolkata',
  default_order_type text not null default 'dine_in' check (default_order_type in ('dine_in','pickup','delivery')),
  require_table_for_dine_in boolean not null default true,
  updated_by uuid not null default auth.uid() references auth.users(id),
  updated_at timestamptz not null default now()
);
alter table public.restaurant_pos_settings enable row level security;
revoke all on public.restaurant_pos_settings from anon;
grant select,insert,update on public.restaurant_pos_settings to authenticated;
drop policy if exists restaurant_pos_settings_member_read on public.restaurant_pos_settings;
create policy restaurant_pos_settings_member_read on public.restaurant_pos_settings for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists restaurant_pos_settings_admin_write on public.restaurant_pos_settings;
create policy restaurant_pos_settings_admin_write on public.restaurant_pos_settings for all to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and updated_by=auth.uid());
commit;