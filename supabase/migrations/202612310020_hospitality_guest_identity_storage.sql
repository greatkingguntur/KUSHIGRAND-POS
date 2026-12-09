begin;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('hospitality-guest-identity','hospitality-guest-identity',false,10485760,array['image/jpeg','image/png','application/pdf'])
on conflict(id) do update set public=false,file_size_limit=10485760,allowed_mime_types=array['image/jpeg','image/png','application/pdf'];
commit;