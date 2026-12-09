-- PR6D: secure lost-and-found custody, claims, returns and audit history.
begin;

alter table public.hotel_lost_found_items
  add column if not exists item_category text not null default 'other'
    check (item_category in ('electronics','documents','clothing','jewellery','cash','keys','bags','accessories','other')),
  add column if not exists item_reference text,
  add column if not exists storage_location text,
  add column if not exists storage_reference text,
  add column if not exists estimated_value numeric(12,2)
    check (estimated_value is null or estimated_value >= 0),
  add column if not exists claim_verified boolean not null default false,
  add column if not exists verified_by uuid references auth.users(id) on delete set null,
  add column if not exists handed_over_at timestamptz,
  add column if not exists disposed_at timestamptz,
  add column if not exists disposal_reason text;

create unique index if not exists hotel_lost_found_item_reference_uq
  on public.hotel_lost_found_items(hotel_id,item_reference)
  where item_reference is not null;
create index if not exists hotel_lost_found_room_queue_idx
  on public.hotel_lost_found_items(hotel_id,found_room_id,found_at desc);
create index if not exists hotel_lost_found_claim_queue_idx
  on public.hotel_lost_found_items(hotel_id,status,updated_at desc);

create table if not exists public.hotel_lost_found_events (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  item_id uuid not null,
  event_type text not null check (event_type in ('registered','stored','claim_verified','returned','disposed','details_updated')),
  previous_status text,
  new_status text,
  notes text,
  claimant_name text,
  claimant_contact text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,item_id) references public.hotel_lost_found_items(hotel_id,id) on delete cascade
);

create index if not exists hotel_lost_found_events_item_idx
  on public.hotel_lost_found_events(hotel_id,item_id,created_at desc);

create or replace function public.hotel_record_lost_found_event()
returns trigger
language plpgsql
security definer
set search_path=''
as $event$
declare v_event_type text;
begin
  if tg_op='INSERT' then
    v_event_type:='registered';
    insert into public.hotel_lost_found_events
      (hotel_id,item_id,event_type,new_status,notes,actor_user_id)
    values(new.hotel_id,new.id,v_event_type,new.status,'Item registered in lost-and-found',auth.uid());
    return new;
  end if;
  if old.status is distinct from new.status then
    v_event_type:=case new.status
      when 'stored' then 'stored'
      when 'claimed' then 'claim_verified'
      when 'returned' then 'returned'
      when 'disposed' then 'disposed'
      else 'details_updated' end;
  else
    v_event_type:='details_updated';
  end if;
  insert into public.hotel_lost_found_events
    (hotel_id,item_id,event_type,previous_status,new_status,notes,claimant_name,claimant_contact,actor_user_id)
  values(new.hotel_id,new.id,v_event_type,old.status,new.status,
    coalesce(new.claim_notes,new.disposal_reason),new.claimant_name,new.claimant_contact,auth.uid());
  return new;
end;
$event$;

drop trigger if exists hotel_lost_found_audit on public.hotel_lost_found_items;
create trigger hotel_lost_found_audit
after insert or update on public.hotel_lost_found_items
for each row execute function public.hotel_record_lost_found_event();

create or replace function public.hotel_transition_lost_found_item(
  p_item_id uuid,
  p_status text,
  p_claimant_name text default null,
  p_claimant_contact text default null,
  p_claim_notes text default null,
  p_claim_verified boolean default false
) returns public.hotel_lost_found_items
language plpgsql
security definer
set search_path=''
as $transition$
declare v_item public.hotel_lost_found_items;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='28000';
  end if;
  select * into v_item
    from public.hotel_lost_found_items
   where id=p_item_id
   for update;
  if not found then
    raise exception 'Lost-and-found item not found' using errcode='P0002';
  end if;
  if not public.has_hotel_admin_access(v_item.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if p_status not in ('found','stored','claimed','returned','disposed') then
    raise exception 'Invalid lost-and-found status' using errcode='22023';
  end if;
  if p_status<>v_item.status and not (
    (v_item.status='found' and p_status in ('stored','claimed','returned','disposed')) or
    (v_item.status='stored' and p_status in ('claimed','returned','disposed')) or
    (v_item.status='claimed' and p_status='returned')
  ) then
    raise exception 'Invalid lost-and-found status transition' using errcode='23514';
  end if;
  if p_status in ('claimed','returned') and
     (not p_claim_verified or nullif(trim(p_claimant_name),'') is null or
      nullif(trim(p_claimant_contact),'') is null) then
    raise exception 'Verify claimant name and contact before confirming a claim or return' using errcode='23514';
  end if;
  if p_status='disposed' and nullif(trim(p_claim_notes),'') is null then
    raise exception 'A disposal reason is required' using errcode='23514';
  end if;

  update public.hotel_lost_found_items
     set status=p_status,
         claimant_name=case when p_status in ('claimed','returned') then trim(p_claimant_name) else claimant_name end,
         claimant_contact=case when p_status in ('claimed','returned') then trim(p_claimant_contact) else claimant_contact end,
         claim_notes=coalesce(nullif(trim(p_claim_notes),''),claim_notes),
         claim_verified=case when p_status in ('claimed','returned') then true else claim_verified end,
         verified_by=case when p_status in ('claimed','returned') then auth.uid() else verified_by end,
         handed_over_at=case when p_status='returned' then now() else handed_over_at end,
         disposed_at=case when p_status='disposed' then now() else disposed_at end,
         disposal_reason=case when p_status='disposed' then trim(p_claim_notes) else disposal_reason end,
         resolved_at=case when p_status in ('claimed','returned','disposed') then now() else null end,
         updated_at=now()
   where id=p_item_id
   returning * into v_item;
  return v_item;
end;
$transition$;

alter table public.hotel_lost_found_events enable row level security;
revoke all on public.hotel_lost_found_events from anon,public;
grant select on public.hotel_lost_found_events to authenticated;
drop policy if exists hotel_lost_found_events_member_read on public.hotel_lost_found_events;
create policy hotel_lost_found_events_member_read
  on public.hotel_lost_found_events for select to authenticated
  using (public.is_hotel_member(hotel_id));
revoke insert,update,delete on public.hotel_lost_found_events from authenticated;

-- All item mutations now pass through the validated transition RPC; inserts remain admin-only.
revoke update,delete on public.hotel_lost_found_items from authenticated;
grant select,insert on public.hotel_lost_found_items to authenticated;

revoke all on function public.hotel_record_lost_found_event() from public,anon;
revoke all on function public.hotel_transition_lost_found_item(uuid,text,text,text,text,boolean) from public,anon;
grant execute on function public.hotel_transition_lost_found_item(uuid,text,text,text,text,boolean) to authenticated;

commit;
