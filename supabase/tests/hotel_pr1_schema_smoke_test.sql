begin;

select plan(19);

select has_table('public','hotel_properties','hotel properties table exists');
select has_table('public','hotel_buildings','hotel buildings table exists');
select has_table('public','hotel_floors','hotel floors table exists');
select has_table('public','hotel_room_types','hotel room types table exists');
select has_table('public','hotel_amenities','hotel amenities table exists');
select has_table('public','hotel_room_type_amenities','room type amenity mapping exists');
select has_table('public','hotel_rooms','hotel rooms table exists');
select has_table('public','hotel_tariffs','hotel tariffs table exists');
select has_table('public','hotel_staff_profiles','hotel staff profiles table exists');
select has_table('public','hotel_roles','hotel roles table exists');
select has_table('public','hotel_permissions','hotel permissions catalogue exists');
select has_table('public','hotel_role_permissions','role permission mapping exists');
select has_table('public','hotel_staff_role_assignments','staff role assignments exist');
select has_table('public','hotel_audit_events','hotel audit ledger exists');

select has_function('public','is_hotel_member',array['uuid'],'hotel membership helper exists');
select has_function('public','has_hotel_admin_access',array['uuid'],'hotel admin helper exists');
select has_function('public','can_manage_hotel_business',array['uuid'],'business admin helper exists');

select has_column('public','restaurants','business_type','business type discriminator exists');
select has_column('public','hotel_rooms','housekeeping_status','housekeeping status exists');

select * from finish();
rollback;
