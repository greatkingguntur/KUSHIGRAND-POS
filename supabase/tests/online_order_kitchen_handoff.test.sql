begin;
select plan(10);

select has_table('public', 'online_order_kitchen_handoffs',
  'online order kitchen handoff ledger exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.online_order_kitchen_handoffs'::regclass),
  'online order kitchen handoff ledger has RLS enabled'
);
select ok(
  has_function_privilege('authenticated',
    'public.handoff_online_order_to_kitchen(uuid,uuid)', 'EXECUTE'),
  'authenticated restaurant staff can use the guarded kitchen handoff RPC'
);
select ok(
  not has_function_privilege('anon',
    'public.handoff_online_order_to_kitchen(uuid,uuid)', 'EXECUTE'),
  'anonymous users cannot send orders to the kitchen'
);
select ok(
  (select prosecdef from pg_proc where oid =
    'public.handoff_online_order_to_kitchen(uuid,uuid)'::regprocedure),
  'kitchen handoff runs in a controlled security-definer context'
);
select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.online_order_kitchen_handoffs'::regclass
       and conname = 'online_order_kitchen_handoffs_restaurant_id_online_order_id_key'
       and contype = 'u'
  ),
  'one marketplace order can create at most one kitchen handoff per restaurant'
);
select ok(
  exists (
    select 1 from pg_proc
     where oid = 'public.handoff_online_order_to_kitchen(uuid,uuid)'::regprocedure
       and proconfig @> array['search_path=""']
  ) or exists (
    select 1 from pg_proc
     where oid = 'public.handoff_online_order_to_kitchen(uuid,uuid)'::regprocedure
       and exists (select 1 from unnest(coalesce(proconfig,array[]::text[])) setting where setting like 'search_path=%')
  ),
  'kitchen handoff pins its search path'
);

select ok(
  exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime'
       and schemaname = 'public'
       and tablename = 'online_order_kitchen_handoffs'
  ),
  'kitchen handoff changes are published for realtime subscribers'
);

select ok(
  not has_table_privilege('authenticated','public.online_order_kitchen_handoffs','INSERT'),
  'authenticated clients cannot create handoff ledger rows directly'
);
select ok(
  not has_table_privilege('authenticated','public.online_order_kitchen_handoffs','UPDATE'),
  'authenticated clients cannot mutate handoff ledger rows directly'
);

select * from finish();
rollback;
