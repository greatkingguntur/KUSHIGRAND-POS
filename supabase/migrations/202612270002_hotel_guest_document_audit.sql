-- PR3C hardening: audit every guest identity document lifecycle change without copying file contents.
begin;
create or replace function public.hotel_audit_guest_document_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
declare v_action text;
begin
 if tg_op='INSERT' then v_action:='document_uploaded';
 else
  v_action:=case
   when old.verification_status is distinct from new.verification_status then 'document_'||new.verification_status
   when old.replaced_by_document_id is distinct from new.replaced_by_document_id then 'document_replaced'
   else 'document_metadata_updated'
  end;
 end if;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(new.hotel_id,(select auth.uid()),v_action,'guest_document',new.id::text,
  jsonb_build_object('guest_id',new.guest_id,'document_type',new.document_type,
   'verification_status',new.verification_status,'expiry_date',new.expiry_date));
 return new;
end
$audit$;
drop trigger if exists hotel_guest_document_audit on public.hotel_guest_documents;
create trigger hotel_guest_document_audit
after insert or update on public.hotel_guest_documents
for each row execute function public.hotel_audit_guest_document_change();
revoke all on function public.hotel_audit_guest_document_change() from public,anon;
commit;
