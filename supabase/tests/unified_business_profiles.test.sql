begin;
select plan(5);

select has_column('public','restaurants','business_type','restaurants has a business profile type');
select col_type_is('public','restaurants','business_type','text','business profile type is text');
select col_default_is('public','restaurants','business_type','''restaurant''','existing profiles default to Restaurant');
select ok(has_function_privilege('authenticated','public.set_business_profile_type(uuid,text)','EXECUTE'),'authenticated role can invoke the guarded profile type function');
select ok(not has_function_privilege('anon','public.set_business_profile_type(uuid,text)','EXECUTE'),'anonymous role cannot change profile type');

select * from finish();
rollback;
