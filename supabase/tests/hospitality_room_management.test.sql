begin;
select plan(17);

select has_table('public','hospitality_room_types','room types table exists');
select has_table('public','hospitality_rooms','rooms table exists');
select has_column('public','hospitality_rooms','restaurant_id','rooms are tenant scoped');
select has_column('public','hospitality_rooms','room_number','rooms have room numbers');
select has_column('public','hospitality_rooms','floor_number','rooms support floors');
select has_column('public','hospitality_rooms','room_type_id','rooms link to a type');
select has_column('public','hospitality_rooms','capacity','rooms store capacity');
select has_column('public','hospitality_rooms','amenities','rooms store amenities');
select has_column('public','hospitality_rooms','tariff_paise','rooms store tariff in paise');
select has_column('public','hospitality_rooms','tariff_basis','rooms store tariff basis');
select has_column('public','hospitality_rooms','status','rooms store lifecycle status');
select ok((select relrowsecurity from pg_class where oid='public.hospitality_rooms'::regclass),'rooms enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.hospitality_room_types'::regclass),'room types enable RLS');
select ok(not has_table_privilege('authenticated','public.hospitality_rooms','SELECT'),'authenticated clients cannot directly read rooms');
select ok(not has_table_privilege('authenticated','public.hospitality_rooms','INSERT'),'authenticated clients cannot directly insert rooms');
select ok(not has_table_privilege('anon','public.hospitality_rooms','SELECT'),'anonymous clients cannot read rooms');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='hospitality_rooms_tenant_status_idx'),'room status index exists');

select * from finish();
rollback;
