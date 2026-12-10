-- PR3D: guest CRM, service recovery, consent, timeline and reporting.
begin;

create table if not exists public.hotel_guest_preferences (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  guest_id uuid not null,
  preference_type text not null check(preference_type in ('room','dietary','accessibility','amenity','communication','other')),
  preference_value text not null check(char_length(trim(preference_value)) between 1 and 240),
  notes text,
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict
);
create index if not exists hotel_guest_preferences_guest_idx
 on public.hotel_guest_preferences(hotel_id,guest_id,created_at desc);

create table if not exists public.hotel_guest_service_cases (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  guest_id uuid not null,
  case_number text not null,
  category text not null check(category in ('complaint','request','compliment','service_recovery','incident','follow_up')),
  subject text not null check(char_length(trim(subject)) between 3 and 160),
  description text not null check(char_length(trim(description)) between 3 and 5000),
  priority text not null default 'normal' check(priority in ('low','normal','high','urgent')),
  status text not null default 'open' check(status in ('open','in_progress','waiting_guest','resolved','closed')),
  assigned_staff_id uuid,
  resolution_notes text,
  follow_up_at timestamptz,
  resolved_at timestamptz,
  closed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,case_number),
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key(hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete set null (assigned_staff_id)
);
create index if not exists hotel_guest_service_cases_queue_idx
 on public.hotel_guest_service_cases(hotel_id,status,priority,follow_up_at);
create index if not exists hotel_guest_service_cases_guest_idx
 on public.hotel_guest_service_cases(hotel_id,guest_id,created_at desc);

create table if not exists public.hotel_guest_tags (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 48),
  color text not null default 'blue' check(color in ('blue','green','amber','red','purple','gray')),
  created_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,name)
);
create table if not exists public.hotel_guest_tag_assignments (
  hotel_id uuid not null,
  guest_id uuid not null,
  tag_id uuid not null,
  assigned_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key(hotel_id,guest_id,tag_id),
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key(hotel_id,tag_id) references public.hotel_guest_tags(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_guest_consents (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  guest_id uuid not null,
  consent_type text not null check(consent_type in ('marketing','email','sms','whatsapp','data_processing')),
  consent_status text not null check(consent_status in ('granted','withdrawn')),
  capture_method text not null default 'front_desk' check(capture_method in ('front_desk','website','email','phone','import','other')),
  notes text,
  captured_by uuid references auth.users(id) on delete set null,
  captured_at timestamptz not null default now(),
  unique(hotel_id,id),
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict
);
create index if not exists hotel_guest_consents_latest_idx
 on public.hotel_guest_consents(hotel_id,guest_id,consent_type,captured_at desc);

alter table public.hotel_guest_preferences enable row level security;
alter table public.hotel_guest_service_cases enable row level security;
alter table public.hotel_guest_tags enable row level security;
alter table public.hotel_guest_tag_assignments enable row level security;
alter table public.hotel_guest_consents enable row level security;
revoke all on public.hotel_guest_preferences,public.hotel_guest_service_cases,
 public.hotel_guest_tags,public.hotel_guest_tag_assignments,public.hotel_guest_consents from anon;
grant select,insert,update,delete on public.hotel_guest_preferences,public.hotel_guest_service_cases,
 public.hotel_guest_tags,public.hotel_guest_tag_assignments,public.hotel_guest_consents to authenticated;

do $policies$
declare t text;
begin
 foreach t in array array['hotel_guest_preferences','hotel_guest_service_cases','hotel_guest_tags','hotel_guest_tag_assignments','hotel_guest_consents'] loop
  execute format('drop policy if exists %I on public.%I',t||'_admin_all',t);
  execute format('create policy %I on public.%I for all to authenticated using (public.has_hotel_admin_access(hotel_id)) with check (public.has_hotel_admin_access(hotel_id))',t||'_admin_all',t);
 end loop;
end
$policies$;

-- Consent is append-only: a withdrawal is a new event, never an overwrite.
revoke update,delete on public.hotel_guest_consents from authenticated;
drop policy if exists hotel_guest_consents_admin_all on public.hotel_guest_consents;
drop policy if exists hotel_guest_consents_admin_read on public.hotel_guest_consents;
drop policy if exists hotel_guest_consents_admin_insert on public.hotel_guest_consents;
create policy hotel_guest_consents_admin_read on public.hotel_guest_consents
 for select to authenticated using (public.has_hotel_admin_access(hotel_id));
create policy hotel_guest_consents_admin_insert on public.hotel_guest_consents
 for insert to authenticated with check (
  public.has_hotel_admin_access(hotel_id) and captured_by=(select auth.uid())
 );

create or replace function public.hotel_audit_guest_crm_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
declare v_row jsonb; v_guest_id text; v_entity_id text; v_action text;
begin
 v_row:=to_jsonb(new);
 v_guest_id:=v_row->>'guest_id';
 v_entity_id:=coalesce(v_row->>'id',v_row->>'tag_id',v_guest_id);
 v_action:=case
  when tg_table_name='hotel_guest_preferences' then 'guest_preference_'||lower(tg_op)
  when tg_table_name='hotel_guest_service_cases' then 'guest_service_case_'||lower(tg_op)
  when tg_table_name='hotel_guest_consents' then 'guest_consent_recorded'
  else 'guest_tag_assigned'
 end;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(new.hotel_id,(select auth.uid()),v_action,tg_table_name,v_entity_id,
  jsonb_build_object('guest_id',v_guest_id,'status',v_row->>'status',
   'preference_type',v_row->>'preference_type','consent_type',v_row->>'consent_type',
   'consent_status',v_row->>'consent_status'));
 return new;
end
$audit$;
drop trigger if exists hotel_guest_preference_audit on public.hotel_guest_preferences;
create trigger hotel_guest_preference_audit after insert or update on public.hotel_guest_preferences
 for each row execute function public.hotel_audit_guest_crm_change();
drop trigger if exists hotel_guest_service_case_audit on public.hotel_guest_service_cases;
create trigger hotel_guest_service_case_audit after insert or update on public.hotel_guest_service_cases
 for each row execute function public.hotel_audit_guest_crm_change();
drop trigger if exists hotel_guest_consent_audit on public.hotel_guest_consents;
create trigger hotel_guest_consent_audit after insert on public.hotel_guest_consents
 for each row execute function public.hotel_audit_guest_crm_change();
drop trigger if exists hotel_guest_tag_assignment_audit on public.hotel_guest_tag_assignments;
create trigger hotel_guest_tag_assignment_audit after insert on public.hotel_guest_tag_assignments
 for each row execute function public.hotel_audit_guest_crm_change();
revoke all on function public.hotel_audit_guest_crm_change() from public,anon;

-- Guest value is derived from completed stays, not bookings or uncollected estimates.
create or replace view public.hotel_guest_crm_summary
with (security_invoker=true)
as
select g.hotel_id,g.id as guest_id,g.full_name,g.city,g.nationality,g.company_name,
 count(r.id) filter(where r.status='checked_out')::integer as lifetime_stay_count,
 coalesce(sum(greatest(0,r.check_out_date-r.check_in_date)) filter(where r.status='checked_out'),0)::integer as lifetime_nights,
 coalesce(sum(r.total_amount) filter(where r.status='checked_out'),0)::numeric(14,2) as lifetime_spend,
 max(r.checked_out_at) as last_checkout_at,
 count(r.id) filter(where r.status in ('pending','confirmed','checked_in'))::integer as active_reservations
from public.hotel_guests g
left join public.hotel_reservations r on r.hotel_id=g.hotel_id and r.guest_id=g.id
where g.merged_into_guest_id is null
group by g.hotel_id,g.id,g.full_name,g.city,g.nationality,g.company_name;
grant select on public.hotel_guest_crm_summary to authenticated;

create or replace view public.hotel_guest_timeline
with (security_invoker=true)
as
select r.hotel_id,r.guest_id,r.created_at as event_at,'reservation'::text as event_type,
 'Reservation '||r.reservation_number as title,
 'Stay '||r.check_in_date::text||' to '||r.check_out_date::text as description,
 r.status as status,r.total_amount as amount,r.id::text as source_id
from public.hotel_reservations r
union all
select r.hotel_id,r.guest_id,r.checked_in_at,'check_in'::text,
 'Guest checked in','Reservation '||r.reservation_number,r.status,null::numeric,r.id::text
from public.hotel_reservations r where r.checked_in_at is not null
union all
select r.hotel_id,r.guest_id,r.checked_out_at,'check_out'::text,
 'Guest checked out','Reservation '||r.reservation_number,r.status,r.total_amount,r.id::text
from public.hotel_reservations r where r.checked_out_at is not null
union all
select e.hotel_id,r.guest_id,e.created_at,'room'::text,
 'Room operation: '||e.event_type,coalesce(e.notes,'Room status updated'),
 e.to_status,null::numeric,e.id::text
from public.hotel_room_operation_events e
join public.hotel_reservations r on r.hotel_id=e.hotel_id and r.id=e.reservation_id
union all
select p.hotel_id,p.guest_id,p.created_at,'preference'::text,
 'Preference recorded: '||p.preference_type,p.preference_value,
 case when p.is_active then 'active' else 'inactive' end,null::numeric,p.id::text
from public.hotel_guest_preferences p
union all
select c.hotel_id,c.guest_id,c.created_at,'service_case'::text,
 'Service case: '||c.case_number,c.subject||' — '||c.description,
 c.status,null::numeric,c.id::text
from public.hotel_guest_service_cases c
union all
select a.hotel_id,a.guest_id,a.created_at,'tag'::text,
 'Guest tag assigned',t.name,'active',null::numeric,t.id::text
from public.hotel_guest_tag_assignments a
join public.hotel_guest_tags t on t.hotel_id=a.hotel_id and t.id=a.tag_id
union all
select c.hotel_id,c.guest_id,c.captured_at,'consent'::text,
 'Consent updated: '||c.consent_type,c.consent_status,c.consent_status,null::numeric,c.id::text
from public.hotel_guest_consents c;
grant select on public.hotel_guest_timeline to authenticated;

-- Complete merge behavior across reservations, documents and CRM records.
alter table public.hotel_guest_merge_events
 add column if not exists moved_crm_records integer not null default 0,
 add column if not exists moved_documents integer not null default 0,
 add column if not exists moved_service_cases integer not null default 0;

create or replace function public.hotel_merge_guest_profiles(
  p_source_guest_id uuid,
  p_target_guest_id uuid,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path=''
as $merge$
declare
 v_source public.hotel_guests;
 v_target public.hotel_guests;
 v_reservations integer:=0;
 v_documents integer:=0;
 v_cases integer:=0;
 v_consents integer:=0;
 v_crm integer:=0;
begin
 if p_source_guest_id is null or p_target_guest_id is null or p_source_guest_id=p_target_guest_id then
  raise exception 'Choose two different guest profiles' using errcode='22023';
 end if;
 if nullif(trim(p_reason),'') is null or length(trim(p_reason))<8 then
  raise exception 'A merge reason of at least 8 characters is required' using errcode='22023';
 end if;
 select * into v_source from public.hotel_guests where id=p_source_guest_id for update;
 if not found then raise exception 'Source guest not found' using errcode='P0002'; end if;
 select * into v_target from public.hotel_guests where id=p_target_guest_id and hotel_id=v_source.hotel_id for update;
 if not found then raise exception 'Target guest not found in the same hotel' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_source.hotel_id) then
  raise exception 'Hotel owner or manager access required' using errcode='42501';
 end if;
 if v_source.merged_into_guest_id is not null or v_source.archived_at is not null then
  raise exception 'Source profile is already merged or archived' using errcode='22023';
 end if;
 if v_target.merged_into_guest_id is not null or v_target.archived_at is not null then
  raise exception 'Target profile must be active and not merged' using errcode='22023';
 end if;

 update public.hotel_guests set
  phone=coalesce(nullif(v_target.phone,''),v_source.phone),
  email=coalesce(nullif(v_target.email,''),v_source.email),
  address=coalesce(nullif(v_target.address,''),v_source.address),
  city=coalesce(nullif(v_target.city,''),v_source.city),
  state=coalesce(nullif(v_target.state,''),v_source.state),
  country=coalesce(nullif(v_target.country,''),v_source.country),
  date_of_birth=coalesce(v_target.date_of_birth,v_source.date_of_birth),
  gender=coalesce(v_target.gender,v_source.gender),
  nationality=coalesce(nullif(v_target.nationality,''),v_source.nationality),
  company_name=coalesce(nullif(v_target.company_name,''),v_source.company_name),
  preferred_language=coalesce(nullif(v_target.preferred_language,''),v_source.preferred_language),
  emergency_contact_name=coalesce(nullif(v_target.emergency_contact_name,''),v_source.emergency_contact_name),
  emergency_contact_phone=coalesce(nullif(v_target.emergency_contact_phone,''),v_source.emergency_contact_phone),
  id_document_type=coalesce(v_target.id_document_type,v_source.id_document_type),
  id_document_reference=coalesce(v_target.id_document_reference,v_source.id_document_reference),
  accessibility_notes=coalesce(nullif(v_target.accessibility_notes,''),v_source.accessibility_notes),
  notes=case when nullif(v_source.notes,'') is null then v_target.notes
    when nullif(v_target.notes,'') is null then v_source.notes
    when v_target.notes=v_source.notes then v_target.notes
    else v_target.notes||E'\\n--- merged profile notes ---\\n'||v_source.notes end,
  updated_at=now()
  where id=v_target.id and hotel_id=v_source.hotel_id;

 update public.hotel_reservations set guest_id=v_target.id,updated_at=now()
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 get diagnostics v_reservations=row_count;
 update public.hotel_guest_documents set guest_id=v_target.id,updated_at=now()
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 get diagnostics v_documents=row_count;
 update public.hotel_guest_preferences set guest_id=v_target.id,updated_at=now()
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 get diagnostics v_crm=row_count;
 update public.hotel_guest_service_cases set guest_id=v_target.id,updated_at=now()
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 get diagnostics v_cases=row_count;
 v_crm:=v_crm+v_cases;
 update public.hotel_guest_tag_assignments a set guest_id=v_target.id
  where a.hotel_id=v_source.hotel_id and a.guest_id=v_source.id
   and not exists(select 1 from public.hotel_guest_tag_assignments x
     where x.hotel_id=a.hotel_id and x.guest_id=v_target.id and x.tag_id=a.tag_id);
 delete from public.hotel_guest_tag_assignments
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 update public.hotel_guest_consents set guest_id=v_target.id
  where hotel_id=v_source.hotel_id and guest_id=v_source.id;
 get diagnostics v_consents=row_count;
 v_crm:=v_crm+v_consents;

 update public.hotel_guests set merged_into_guest_id=v_target.id,archived_at=now(),
  archived_by=(select auth.uid()),updated_at=now()
  where id=v_source.id and hotel_id=v_source.hotel_id;
 insert into public.hotel_guest_merge_events(hotel_id,source_guest_id,target_guest_id,
  moved_reservations,moved_documents,moved_crm_records,moved_service_cases,actor_user_id,reason)
 values(v_source.hotel_id,v_source.id,v_target.id,v_reservations,v_documents,v_crm,v_cases,
  (select auth.uid()),trim(p_reason));
 return jsonb_build_object('source_guest_id',v_source.id,'target_guest_id',v_target.id,
  'moved_reservations',v_reservations,'moved_documents',v_documents,
  'moved_crm_records',v_crm,'moved_service_cases',v_cases,'moved_consents',v_consents,'merged',true);
end
$merge$;
revoke all on function public.hotel_merge_guest_profiles(uuid,uuid,text) from public,anon;
grant execute on function public.hotel_merge_guest_profiles(uuid,uuid,text) to authenticated;

commit;
