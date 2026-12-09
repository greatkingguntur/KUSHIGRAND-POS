begin;
select plan(4);
select ok(not has_function_privilege('authenticated','public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean)','EXECUTE'),'clients cannot create or edit subscription plans');
select ok(not has_function_privilege('authenticated','public.set_restaurant_subscription(uuid,uuid,uuid,text,timestamp with time zone,timestamp with time zone,timestamp with time zone,text)','EXECUTE'),'clients cannot alter subscriptions');
select ok(has_function_privilege('service_role','public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean)','EXECUTE'),'trusted backend can save plans');
select ok(has_function_privilege('service_role','public.set_restaurant_subscription(uuid,uuid,uuid,text,timestamp with time zone,timestamp with time zone,timestamp with time zone,text)','EXECUTE'),'trusted backend can manage subscriptions');
select * from finish();
rollback;
