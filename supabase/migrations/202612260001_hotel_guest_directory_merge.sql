-- PR3B: hotel guest directory, profile lifecycle and safe duplicate merge.
begin;

alter table public.hotel_guests
  add column if not exists merged_into_guest_id uuid,
  add column if not exists last_stay_at timestamptz,
  add column if not exists profile_source text not null default 'front_desk'
    check (profile_source in ('front_desk','reservation','import','api')),
  add constraint hotel_guests_not_merged_into_self
    check (merged_into_guest_id is null or merged_into_guest_id <> id);

alter table public.hotel_guests
  add constraint hotel_guests_merged_into_fk
  foreign key (hotel_id, merged_into_guest_id)
  references public.hotel_guests(hotel_id,id) on delete restrict;

create index if not exists hotel_guests_directory_idx
  on public.hotel_guests(hotel_id, lower(full_name), created_at desc)
  where archived_at is null and merged_into_guest_id is null;
create index if not exists hotel_guests_email_search_idx
  on public.hotel_guests(hotel_id, lower(email))
  where email is not null and archived_at is null and merged_into_guest_id is null;
create index if not exists hotel_guests_reference_search_idx
  on public.hotel_guests(hotel_id, id_document_reference)
  where id_document_reference is not null;

create table if not exists public.hotel_guest_merge_events (
  id bigint generated always as identity primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  source_guest_id uuid not null,
  target_guest_id uuid not null,
  moved_reservations integer not null default 0,
  actor_user_id uuid references auth.users(id) on delete set null,
  reason text not null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,source_guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key (hotel_id,target_guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  check (source_guest_id <> target_guest_id)
);
create index if not exists hotel_guest_merge_events_recent_idx
  on public.hotel_guest_merge_events(hotel_id,created_at desc);

alter table public.hotel_guest_merge_events enable row level security;
revoke all on public.hotel_guest_merge_events from anon;
grant select on public.hotel_guest_merge_events to authenticated;
drop policy if exists hotel_guest_merge_events_admin_read on public.hotel_guest_merge_events;
create policy hotel_guest_merge_events_admin_read on public.hotel_guest_merge_events
  for select to authenticated using (public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_guest_merge_events_admin_insert on public.hotel_guest_merge_events;
create policy hotel_guest_merge_events_admin_insert on public.hotel_guest_merge_events
  for insert to authenticated with check (
    public.has_hotel_admin_access(hotel_id) and actor_user_id=(select auth.uid())
  );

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
  v_moved integer;
begin
  if p_source_guest_id is null or p_target_guest_id is null or p_source_guest_id=p_target_guest_id then
    raise exception 'Choose two different guest profiles' using errcode='22023';
  end if;
  if nullif(trim(p_reason),'') is null or length(trim(p_reason)) < 8 then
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

  update public.hotel_reservations
    set guest_id=v_target.id, updated_at=now()
    where hotel_id=v_source.hotel_id and guest_id=v_source.id;
  get diagnostics v_moved = row_count;

  update public.hotel_guests
    set merged_into_guest_id=v_target.id,
        archived_at=now(),
        archived_by=(select auth.uid()),
        updated_at=now()
    where id=v_source.id and hotel_id=v_source.hotel_id;

  insert into public.hotel_guest_merge_events(
    hotel_id,source_guest_id,target_guest_id,moved_reservations,actor_user_id,reason
  ) values (
    v_source.hotel_id,v_source.id,v_target.id,v_moved,(select auth.uid()),trim(p_reason)
  );

  return jsonb_build_object('source_guest_id',v_source.id,'target_guest_id',v_target.id,
    'moved_reservations',v_moved,'merged',true);
end
$merge$;

revoke all on function public.hotel_merge_guest_profiles(uuid,uuid,text) from public,anon;
grant execute on function public.hotel_merge_guest_profiles(uuid,uuid,text) to authenticated;

commit;
