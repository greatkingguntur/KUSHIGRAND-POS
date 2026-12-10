-- Keep standard "Table N" names compact after permanent deletes.
-- Custom names (for example VIP Room or Patio) are never changed.
-- The Flutter repository handles its local soft-delete workflow and syncs
-- the resulting names to cloud; this trigger covers hard deletes on cloud.
begin;

create or replace function public.renumber_standard_dining_tables_after_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(old.restaurant_id::text, 0));

  -- Preserve each original numeric suffix while temporarily freeing unique names.
  update public.dining_tables
     set name = '__table_sequence_tmp__'
                || substring(name from '^Table ([0-9]+)$')
                || '__' || id::text
   where restaurant_id = old.restaurant_id
     and name ~ '^Table [0-9]+$';

  with numbered as (
    select id,
           row_number() over (
             order by substring(name from '^__table_sequence_tmp__([0-9]+)__')::numeric,
                      sort_order,
                      id
           ) as new_number
      from public.dining_tables
     where restaurant_id = old.restaurant_id
       and name like '__table_sequence_tmp__%'
  )
  update public.dining_tables t
     set name = 'Table ' || numbered.new_number::text
    from numbered
   where t.id = numbered.id
     and t.restaurant_id = old.restaurant_id;

  return old;
end;
$$;

drop trigger if exists dining_tables_renumber_standard_names_after_delete
  on public.dining_tables;
create trigger dining_tables_renumber_standard_names_after_delete
after delete on public.dining_tables
for each row
execute function public.renumber_standard_dining_tables_after_delete();

commit;
