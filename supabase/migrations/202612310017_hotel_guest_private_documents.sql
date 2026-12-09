-- PR3C: private hotel guest identity document vault.
begin;

create table if not exists public.hotel_guest_documents (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  guest_id uuid not null,
  document_type text not null check(document_type in ('passport','national_id','driving_license','voter_id','visa','other')),
  display_name text not null check(char_length(trim(display_name)) between 1 and 160),
  object_path text not null unique,
  mime_type text not null check(mime_type in ('application/pdf','image/jpeg','image/png')),
  file_size_bytes bigint not null check(file_size_bytes between 1 and 10485760),
  masked_reference text,
  expiry_date date,
  verification_status text not null default 'pending'
    check(verification_status in ('pending','verified','rejected','expired','replaced')),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  rejection_reason text,
  replaced_by_document_id uuid,
  uploaded_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key(hotel_id,replaced_by_document_id) references public.hotel_guest_documents(hotel_id,id) on delete restrict,
  check(replaced_by_document_id is null or replaced_by_document_id <> id),
  check((verification_status='verified' and verified_by is not null and verified_at is not null)
    or verification_status<>'verified'),
  check(verification_status<>'rejected' or nullif(trim(rejection_reason),'') is not null)
);

create index if not exists hotel_guest_documents_guest_idx
  on public.hotel_guest_documents(hotel_id,guest_id,created_at desc);
create index if not exists hotel_guest_documents_expiry_idx
  on public.hotel_guest_documents(hotel_id,expiry_date)
  where expiry_date is not null and verification_status not in ('replaced','rejected');

alter table public.hotel_guest_documents enable row level security;
revoke all on public.hotel_guest_documents from anon;
grant select,insert,update on public.hotel_guest_documents to authenticated;
drop policy if exists hotel_guest_documents_admin_read on public.hotel_guest_documents;
create policy hotel_guest_documents_admin_read on public.hotel_guest_documents
  for select to authenticated using (public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_guest_documents_admin_insert on public.hotel_guest_documents;
create policy hotel_guest_documents_admin_insert on public.hotel_guest_documents
  for insert to authenticated with check (
    public.has_hotel_admin_access(hotel_id) and uploaded_by=(select auth.uid())
  );
drop policy if exists hotel_guest_documents_admin_update on public.hotel_guest_documents;
create policy hotel_guest_documents_admin_update on public.hotel_guest_documents
  for update to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('hotel-guest-identity','hotel-guest-identity',false,10485760,
  array['application/pdf','image/jpeg','image/png'])
on conflict(id) do update set public=false,file_size_limit=10485760,
  allowed_mime_types=excluded.allowed_mime_types;

-- Path layout: {hotel_uuid}/{guest_uuid}/{document_uuid}.{extension}
create or replace function public.can_access_hotel_guest_document_path(p_path text)
returns boolean language plpgsql stable security definer set search_path=''
as $path$
declare v_hotel text; v_guest text;
begin
  if p_path is null then return false; end if;
  v_hotel:=split_part(p_path,'/',1);
  v_guest:=split_part(p_path,'/',2);
  if v_hotel !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    or v_guest !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    or split_part(p_path,'/',3)='' or split_part(p_path,'/',4)<>'' then
    return false;
  end if;
  return exists(
    select 1 from public.hotel_guests g
    where g.hotel_id=v_hotel::uuid and g.id=v_guest::uuid
      and public.has_hotel_admin_access(g.hotel_id)
  );
exception when others then return false;
end
$path$;

revoke all on function public.can_access_hotel_guest_document_path(text) from public,anon;
grant execute on function public.can_access_hotel_guest_document_path(text) to authenticated;

drop policy if exists hotel_guest_identity_admin_read on storage.objects;
create policy hotel_guest_identity_admin_read on storage.objects
  for select to authenticated using (
    bucket_id='hotel-guest-identity'
    and public.can_access_hotel_guest_document_path(name)
  );
drop policy if exists hotel_guest_identity_admin_insert on storage.objects;
create policy hotel_guest_identity_admin_insert on storage.objects
  for insert to authenticated with check (
    bucket_id='hotel-guest-identity'
    and public.can_access_hotel_guest_document_path(name)
  );
drop policy if exists hotel_guest_identity_admin_update on storage.objects;
create policy hotel_guest_identity_admin_update on storage.objects
  for update to authenticated using (
    bucket_id='hotel-guest-identity'
    and public.can_access_hotel_guest_document_path(name)
  ) with check (
    bucket_id='hotel-guest-identity'
    and public.can_access_hotel_guest_document_path(name)
  );
drop policy if exists hotel_guest_identity_admin_delete on storage.objects;
create policy hotel_guest_identity_admin_delete on storage.objects
  for delete to authenticated using (
    bucket_id='hotel-guest-identity'
    and public.can_access_hotel_guest_document_path(name)
  );

create or replace function public.hotel_set_guest_document_status(
  p_document_id uuid,
  p_status text,
  p_rejection_reason text default null
) returns public.hotel_guest_documents
language plpgsql security invoker set search_path=''
as $status$
declare v_doc public.hotel_guest_documents;
begin
  if p_status not in ('verified','rejected','expired') then
    raise exception 'Unsupported document status' using errcode='22023';
  end if;
  select * into v_doc from public.hotel_guest_documents where id=p_document_id for update;
  if not found then raise exception 'Guest document not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_doc.hotel_id) then
    raise exception 'Hotel owner or manager access required' using errcode='42501';
  end if;
  if v_doc.verification_status='replaced' then
    raise exception 'A replaced document cannot be updated' using errcode='22023';
  end if;
  if p_status='rejected' and length(trim(coalesce(p_rejection_reason,'')))<5 then
    raise exception 'A rejection reason of at least 5 characters is required' using errcode='22023';
  end if;
  update public.hotel_guest_documents
    set verification_status=p_status,
        verified_by=case when p_status='verified' then (select auth.uid()) else null end,
        verified_at=case when p_status='verified' then now() else null end,
        rejection_reason=case when p_status='rejected' then trim(p_rejection_reason) else null end,
        updated_at=now()
    where id=v_doc.id returning * into v_doc;
  insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
  values(v_doc.hotel_id,(select auth.uid()),'document_'||p_status,'guest_document',v_doc.id::text,
    jsonb_build_object('guest_id',v_doc.guest_id,'document_type',v_doc.document_type,
      'expiry_date',v_doc.expiry_date));
  return v_doc;
end
$status$;

revoke all on function public.hotel_set_guest_document_status(uuid,text,text) from public,anon;
grant execute on function public.hotel_set_guest_document_status(uuid,text,text) to authenticated;

commit;
