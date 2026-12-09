begin;
select plan(13);
select has_table('public','hotel_housekeeping_inspections',
  'housekeeping inspections are persisted');
select has_function('public','hotel_submit_housekeeping_inspection',
  array['uuid','text','jsonb','text'],
  'inspection submission is exposed through a transactional RPC');
select has_column('public','hotel_housekeeping_inspections','checklist',
  'inspection checklist snapshot is retained');
select has_column('public','hotel_housekeeping_inspections','inspected_by',
  'inspection actor is recorded');
select has_column('public','hotel_housekeeping_inspections','inspected_at',
  'inspection timestamp is recorded');
select has_index('public','hotel_housekeeping_inspections',
  'hotel_housekeeping_inspections_room_history_idx',
  'room inspection history is indexed');
select ok((select relrowsecurity from pg_class
  where oid='public.hotel_housekeeping_inspections'::regclass),
  'inspection records enforce row level security');
select ok(has_table_privilege('authenticated',
  'public.hotel_housekeeping_inspections','insert'),
  'authenticated insert is available to the admin-guarded RPC');
select ok(not has_table_privilege('anon',
  'public.hotel_housekeeping_inspections','select'),
  'anonymous users cannot read inspection records');
select ok(has_function_privilege('authenticated',
  'public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)','execute'),
  'authenticated users can invoke the guarded inspection RPC');
select ok(not has_function_privilege('anon',
  'public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)','execute'),
  'anonymous users cannot invoke the inspection RPC');
select ok((select prosecdef = false from pg_proc
  where oid='public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)'::regprocedure),
  'inspection RPC runs with caller privileges and RLS');
select ok((select exists (
    select 1 from unnest(coalesce(proconfig, array[]::text[])) as setting
    where setting like 'search_path=%'
      and replace(split_part(setting, '=', 2), '"', '') = ''
  ) from pg_proc
  where oid='public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)'::regprocedure),
  'inspection RPC pins an empty search path');
select * from finish();
rollback;
