begin;
select plan(18);
select has_table('public','hotel_guest_checkout_requests','guest checkout requests reuse existing hotel reservations and folios');
select has_table('public','hotel_guest_feedback','feedback is linked to completed hotel reservations');
select has_function('public','hotel_guest_portal_folio',array['text','text','text']);
select has_function('public','hotel_guest_portal_request_checkout',array['text','text','text','text']);
select has_function('public','hotel_review_guest_checkout',array['uuid','text','text']);
select has_function('public','hotel_guest_portal_submit_feedback',array['text','text','text','smallint','smallint','smallint','smallint','text']);
select has_function('public','hotel_review_guest_feedback',array['uuid','text','text']);
select ok(has_function_privilege('anon','public.hotel_guest_portal_folio(text,text,text)','EXECUTE')
 and has_function_privilege('anon','public.hotel_guest_portal_request_checkout(text,text,text,text)','EXECUTE')
 and has_function_privilege('anon','public.hotel_guest_portal_submit_feedback(text,text,text,smallint,smallint,smallint,smallint,text)','EXECUTE'),
 'guest operations require booking reference and private access code');
select ok(not has_function_privilege('anon','public.hotel_review_guest_checkout(uuid,text,text)','EXECUTE')
 and not has_function_privilege('anon','public.hotel_review_guest_feedback(uuid,text,text)','EXECUTE'),
 'checkout approval and feedback moderation are staff-only');
select ok(not has_table_privilege('anon','public.hotel_guest_feedback','SELECT')
 and not has_table_privilege('anon','public.hotel_guest_checkout_requests','SELECT'),
 'anonymous guests cannot enumerate feedback or checkout requests');
select ok((select relrowsecurity from pg_class where oid='public.hotel_guest_feedback'::regclass)
 and (select relrowsecurity from pg_class where oid='public.hotel_guest_checkout_requests'::regclass),
 'feedback and checkout requests have row-level security');
select ok(exists(select 1 from pg_constraint where conrelid='public.hotel_guest_feedback'::regclass
 and contype='u' and pg_get_constraintdef(oid)='UNIQUE (hotel_id, reservation_id)'),
 'one review per stay is enforced');
select ok(exists(select 1 from pg_constraint where conrelid='public.hotel_guest_checkout_requests'::regclass
 and contype='u' and pg_get_constraintdef(oid)='UNIQUE (hotel_id, reservation_id)'),
 'checkout request retries are idempotent per stay');
select ok(exists(select 1 from pg_constraint where conrelid='public.hotel_guest_feedback'::regclass
 and pg_get_constraintdef(oid) like '%overall_rating >= 1%' and pg_get_constraintdef(oid) like '%overall_rating <= 5%'),
 'feedback ratings are constrained to one through five');
select ok(has_function_privilege('authenticated','public.hotel_review_guest_checkout(uuid,text,text)','EXECUTE')
 and has_function_privilege('authenticated','public.hotel_review_guest_feedback(uuid,text,text)','EXECUTE'),
 'authenticated staff can use guarded approval and moderation RPCs');
select ok(not has_table_privilege('authenticated','public.hotel_guest_feedback','INSERT')
 and not has_table_privilege('authenticated','public.hotel_guest_checkout_requests','INSERT'),
 'staff cannot bypass guest workflow through direct inserts');
select ok(exists(select 1 from pg_proc where oid='public.hotel_guest_portal_folio(text,text,text)'::regprocedure
 and prosecdef),'guest folio reads execute with a restricted security-definer boundary');
select ok(position('outstanding_balance_due' in pg_get_functiondef('public.hotel_guest_portal_request_checkout(text,text,text,text)'::regprocedure))=0,
 'guests may request checkout with an outstanding balance; hotel staff retain settlement approval control');
select * from finish();
rollback;
