-- Enable tenant-scoped Postgres change events for browser POS workspaces.
begin;
do $$
declare
  v_table text;
  v_tables text[] := array[
    'menu_categories','menu_items','menu_item_options','dining_tables',
    'restaurant_orders','restaurant_order_items','kitchen_tickets','payment_transactions'
  ];
begin
  if not exists(select 1 from pg_publication where pubname='supabase_realtime') then
    raise exception 'Supabase Realtime publication is missing; enable Realtime before applying this migration';
  end if;
  foreach v_table in array v_tables loop
    execute format('alter table public.%I replica identity full',v_table);
    if not exists(
      select 1 from pg_publication_tables
      where pubname='supabase_realtime' and schemaname='public' and tablename=v_table
    ) then
      execute format('alter publication supabase_realtime add table public.%I',v_table);
    end if;
  end loop;
end $$;
commit;
