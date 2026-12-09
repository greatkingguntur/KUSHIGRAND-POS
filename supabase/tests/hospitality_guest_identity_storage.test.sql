begin;
select plan(3);
select ok(exists(select 1 from storage.buckets where id='hospitality-guest-identity' and public=false),'Guest identity bucket is private');
select ok((select file_size_limit=10485760 from storage.buckets where id='hospitality-guest-identity'),'Guest identity uploads limited to 10 MB');
select ok((select allowed_mime_types @> array['image/jpeg','image/png','application/pdf']::text[] from storage.buckets where id='hospitality-guest-identity'),'Only PDF, JPEG and PNG files are allowed');
select * from finish();
rollback;