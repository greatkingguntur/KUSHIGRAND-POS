-- Repair deployments where the table-operations migration was not applied.
-- Keep this additive and safe to run on databases with or without the column.
begin;
alter table public.dining_tables
  add column if not exists operational_status text not null default 'ready';
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.dining_tables'::regclass
      and conname = 'dining_tables_operational_status_check'
  ) then
    alter table public.dining_tables
      add constraint dining_tables_operational_status_check
      check (operational_status in ('ready','cleaning','blocked'));
  end if;
end
$$;
update public.dining_tables
set operational_status = 'ready'
where operational_status is null;
alter table public.dining_tables
  alter column operational_status set default 'ready',
  alter column operational_status set not null;
commit;
