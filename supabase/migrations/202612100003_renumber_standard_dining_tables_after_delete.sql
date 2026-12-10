-- Keep standard "Table N" names compact after permanent deletes and soft deletes.
-- Custom names (for example VIP Room or Patio) are never changed.
begin;

create or replace function public.renumber_standard_dining_tables_after_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  -- Serialize renumbering for this restaurant when deletes happen concurrently.
  perform pg_advisory_xact_lock(hashtextextended(old.restaurant_id::text, 0));

  -- Retain the old numeric position in a temporary name. The two-phase rename
  -- avoids collisions with a unique (restaurant_id, name) constraint.
  update public.dining_tables
     set name = '__table_sequence_tmp__' || lpad(substring(name from '[0-9]+$'), 20, '0')
   where restaurant_id = old.restaurant_id
     and is_active = true
     and name ~* '^Table [0-9]+

  with numbered as (
    select id,
           row_number() over (
             order by substring(name from '[0-9]+$')::numeric,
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
;

  with numbered as (
    select id,
           row_number() over (
             order by substring(name from '[0-9]+$')::numeric,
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

-- Native terminals soft-delete rows (is_active=false), so also compact the
-- remaining active standard names when that transition reaches Supabase.
drop trigger if exists dining_tables_renumber_standard_names_after_soft_delete
  on public.dining_tables;

create trigger dining_tables_renumber_standard_names_after_soft_delete
after update of is_active on public.dining_tables
for each row
when (old.is_active is true and new.is_active is false)
execute function public.renumber_standard_dining_tables_after_delete();
