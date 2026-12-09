begin;
select plan(4);

select has_column('public','restaurants','business_type','restaurants has a business profile type');
select col_type_is('public','restaurants','business_type','text','business profile type is text');
select col_default_is('public','restaurants','business_type', '''restaurant''','existing profiles default to Restaurant');
select function_privs_are('public','set_business_profile_type','{uuid,text}','authenticated',array['EXECUTE'],'authenticated owners can classify business profiles');

select * from finish();
rollback;
