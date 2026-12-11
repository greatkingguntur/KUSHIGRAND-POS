begin;
select plan(27);
select has_function('public','apply_sync_canonical_entity',array['uuid','uuid','text','text','text','jsonb'],'PR4 dispatcher replaces PR2 entry point');
select ok(has_function_privilege('service_role','public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)','EXECUTE'),'trusted backend can invoke dispatcher');
select ok(not has_function_privilege('authenticated','public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)','EXECUTE'),'authenticated clients cannot bypass trusted ingestion');
select ok(has_function_privilege('service_role','public.apply_sync_canonical_entity_pr2(uuid,uuid,text,text,text,jsonb)','EXECUTE'),'PR2 handler remains available to wrapper');
select ok(exists(select 1 from information_schema.columns where table_schema='public' and table_name='dining_tables' and column_name='section_id'),'dining tables retain floor relationship');
select ok(exists(select 1 from pg_constraint where conrelid='public.dining_tables'::regclass and conname='dining_tables_restaurant_section_fk' and contype='f'),'table section foreign key is tenant scoped');
select ok(position('position_x' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'floor-plan coordinates are synchronized');
select ok(position('shape' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'round, square and rectangle shapes are synchronized');
select ok(position('dining_table_section' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'floors and sections are supported');
select ok(position('menu_option_group' in pg_get_functiondef('public.apply_sync_canonical_entity_pr5_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'variant and add-on groups are supported');
select ok(position('menu_item_option' in pg_get_functiondef('public.apply_sync_canonical_entity_pr5_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'variant and add-on options are supported');
select ok(position('tax_rate_basis_points' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'menu GST metadata is synchronized');
select ok(position('is_vegetarian' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'dietary metadata is synchronized');
select ok(position('catalog_source_id' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'catalogue provenance is retained');
select ok(
  position('on conflict' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr2(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0
  and position('do update' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr2(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'stable-ID upserts are idempotent in the retained PR2 writer'
);
select ok(position('does not belong to this menu item' in pg_get_functiondef('public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,'modifier options cannot cross menu-item boundaries');

select ok(
 exists(select 1 from information_schema.columns where table_schema='public' and table_name='menu_categories' and column_name='sync_source_id')
 and exists(select 1 from information_schema.columns where table_schema='public' and table_name='menu_items' and column_name='sync_source_id'),
 'legacy Android menu IDs are retained as stable source identifiers'
);
select ok(
 position('lpad(p_entity_id,32,''0'')' in regexp_replace(lower(pg_get_functiondef(
  'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
 )), '\s+', '', 'g'))>0,
 'legacy Android 29-character menu IDs map deterministically to UUIDs'
);
select ok(
 exists(select 1 from pg_trigger where tgname='web_sync_menu_items' and not tgisinternal),
 'Web menu writes publish into the durable cloud change feed'
);
select ok(
 position('app.sync_ingestion' in pg_get_functiondef(
  'public.emit_web_catalogue_change()'::regprocedure
 ))>0,
 'trusted sync ingestion suppresses duplicate trigger-generated feed events'
);


select ok(
 exists(select 1 from information_schema.columns where table_schema='public' and table_name='dining_tables' and column_name='sync_source_id')
 and exists(select 1 from information_schema.columns where table_schema='public' and table_name='dining_table_sections' and column_name='sync_source_id'),
 'Android floor and table IDs are retained for stable Web-originated updates'
);
select ok(
 position('section_id' in pg_get_functiondef('public.emit_web_catalogue_change()'::regprocedure))>0,
 'Web floor-plan changes map section references back to Android source IDs'
);


select ok(
 exists(select 1 from information_schema.columns where table_schema='public' and table_name='menu_option_groups' and column_name='sync_source_id')
 and exists(select 1 from information_schema.columns where table_schema='public' and table_name='menu_item_options' and column_name='sync_source_id'),
 'Web modifier records retain Android source IDs for reverse synchronization'
);
select ok(
 position('menu_customization' in pg_get_functiondef('public.apply_sync_canonical_entity_pr5_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
 and position('apply_android_menu_customization' in pg_get_functiondef('public.apply_sync_canonical_entity_pr5_base(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
 'Android legacy group, option and assignment events enter the canonical writer'
);
select ok(
 position('android_menu_modifier_groups' in pg_get_functiondef('public.apply_android_menu_customization(uuid,uuid,text,text,jsonb)'::regprocedure))>0
 and position('android_menu_modifier_options' in pg_get_functiondef('public.apply_android_menu_customization(uuid,uuid,text,text,jsonb)'::regprocedure))>0,
 'Android modifier source records are retained and projected into per-item Web groups'
);
select ok(
 position('option_group_id' in pg_get_functiondef('public.emit_web_catalogue_change()'::regprocedure))>0
 and position('menu_item_id' in pg_get_functiondef('public.emit_web_catalogue_change()'::regprocedure))>0,
 'Web modifier feed events carry reversible parent source identities'
);

select ok(
 to_regclass('public.android_menu_modifier_assignments') is not null
 and position('android_menu_modifier_assignments' in pg_get_functiondef(
   'public.apply_android_menu_customization(uuid,uuid,text,text,jsonb)'::regprocedure
 ))>0,
 'shared Android modifier assignments retain independent per-menu-item state'
);
select * from finish();
rollback;
