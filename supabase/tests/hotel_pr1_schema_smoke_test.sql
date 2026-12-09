-- PR1 schema smoke test.
-- Run against a disposable Supabase database after applying the Hotel foundation migration.
-- This is intentionally read-only and fails fast when required schema objects are absent.
do $$
declare
  required_table text;
  required_tables text[] := array[
    'hotel_properties','hotel_buildings','hotel_floors','hotel_room_types',
    'hotel_amenities','hotel_room_type_amenities','hotel_rooms','hotel_tariffs',
    'hotel_staff_profiles','hotel_roles','hotel_permissions',
    'hotel_role_permissions','hotel_staff_role_assignments','hotel_audit_events'
  ];
  required_function text;
  required_functions text[] := array[
    'is_hotel_member','has_hotel_admin_access','can_manage_hotel_business'
  ];
begin
  foreach required_table in array required_tables loop
    if to_regclass('public.' || required_table) is null then
      raise exception 'PR1 schema smoke test failed: missing table public.%', required_table;
    end if;
  end loop;

  foreach required_function in array required_functions loop
    if not exists (
      select 1 from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = required_function
    ) then
      raise exception 'PR1 schema smoke test failed: missing function public.%', required_function;
    end if;
  end loop;

  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='restaurants'
      and column_name='business_type'
  ) then
    raise exception 'PR1 schema smoke test failed: restaurants.business_type is missing';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='hotel_rooms'
      and column_name='housekeeping_status'
  ) then
    raise exception 'PR1 schema smoke test failed: hotel_rooms.housekeeping_status is missing';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='hotel_properties'
      and policyname='hotel_properties_owner_insert'
  ) then
    raise exception 'PR1 schema smoke test failed: hotel property insert policy is missing';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='hotel_rooms'
      and policyname='hotel_rooms_admin_manage'
  ) then
    raise exception 'PR1 schema smoke test failed: hotel room admin policy is missing';
  end if;

  raise notice 'PR1 schema smoke test passed: required tables, functions, columns and policies exist.';
end $$;
