-- Restaurant-controlled marketplace availability intent with capability-neutral outbox.
begin;

-- Availability commands are not tied to a customer order; allow a null order_id
-- while retaining the existing restaurant-scoped FK for order-related commands.
alter table public.online_order_outbox alter column order_id drop not null;

do $block$
begin
  if not exists(select 1 from pg_constraint where conrelid='public.online_menu_mappings'::regclass and conname='online_menu_mappings_restaurant_id_id_key') then
    alter table public.online_menu_mappings add constraint online_menu_mappings_restaurant_id_id_key unique(restaurant_id,id);
  end if;
end;
$block$;

create table if not exists public.online_menu_availability (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  mapping_id uuid not null,
  desired_available boolean not null,
  confirmed_available boolean,
  sync_status text not null default 'pending' check(sync_status in ('pending','synced','error')),
  revision integer not null default 1 check(revision > 0),
  last_error_code text,
  last_error_message text,
  updated_by uuid not null references auth.users(id) on delete restrict,
  updated_at timestamptz not null default now(),
  unique(restaurant_id,mapping_id),
  foreign key(restaurant_id,mapping_id) references public.online_menu_mappings(restaurant_id,id) on delete cascade
);

create index if not exists online_menu_availability_status_idx
 on public.online_menu_availability(restaurant_id,sync_status,updated_at desc);
alter table public.online_menu_availability enable row level security;
revoke all on public.online_menu_availability from anon;
grant select on public.online_menu_availability to authenticated;
drop policy if exists "online menu availability read admins" on public.online_menu_availability;
create policy "online menu availability read admins" on public.online_menu_availability
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.request_online_menu_availability(
 p_restaurant_id uuid,p_mapping_id uuid,p_desired_available boolean
)
returns uuid
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_channel text;
 v_connection_status text;
 v_mapping_status text;
 v_external_item_id text;
 v_external_variant_id text;
 v_revision integer;
 v_sync_status text;
 v_desired boolean;
 v_outbox_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only restaurant owners and managers can change marketplace availability' using errcode='42501';
 end if;
 if p_restaurant_id is null or p_mapping_id is null or p_desired_available is null then raise exception 'Restaurant, mapping and availability are required' using errcode='22023'; end if;

 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||':'||p_mapping_id::text,0));
 select m.channel,m.mapping_status,m.external_item_id,m.external_variant_id,c.connection_status
  into v_channel,v_mapping_status,v_external_item_id,v_external_variant_id,v_connection_status
  from public.online_menu_mappings m
  join public.online_channel_connections c
    on c.restaurant_id=m.restaurant_id and c.id=m.connection_id
  where m.restaurant_id=p_restaurant_id and m.id=p_mapping_id;
 if not found then raise exception 'Marketplace menu mapping not found' using errcode='P0002'; end if;
 if v_mapping_status<>'active' or v_connection_status<>'active' then
  raise exception 'Only active mappings and verified connections can queue availability changes' using errcode='55000';
 end if;

 select a.revision,a.sync_status,a.desired_available into v_revision,v_sync_status,v_desired
  from public.online_menu_availability a
  where a.restaurant_id=p_restaurant_id and a.mapping_id=p_mapping_id for update;

 if found and v_desired=p_desired_available and v_sync_status='synced' then return null; end if;
 if found and v_desired=p_desired_available and v_sync_status='pending' then
  select q.id into v_outbox_id from public.online_order_outbox q
   where q.restaurant_id=p_restaurant_id and q.action='update_item_availability'
     and q.payload->>'mapping_id'=p_mapping_id::text
     and (q.payload->>'revision')::integer=v_revision
   order by q.created_at desc limit 1;
  return v_outbox_id;
 end if;

 if not found then
  v_revision:=1;
  insert into public.online_menu_availability(restaurant_id,mapping_id,desired_available,revision,updated_by)
   values(p_restaurant_id,p_mapping_id,p_desired_available,v_revision,v_user);
 else
  v_revision:=v_revision+1;
  update public.online_menu_availability
   set desired_available=p_desired_available,revision=v_revision,sync_status='pending',
       last_error_code=null,last_error_message=null,updated_by=v_user,updated_at=now()
   where restaurant_id=p_restaurant_id and mapping_id=p_mapping_id;
 end if;

 insert into public.online_order_outbox(
  restaurant_id,order_id,channel,action,idempotency_key,payload
 ) values (
  p_restaurant_id,
  null,
  v_channel,'update_item_availability',
  'menu-availability:'||p_mapping_id::text||':'||v_revision::text,
  jsonb_build_object('mapping_id',p_mapping_id,'revision',v_revision,
    'external_item_id',v_external_item_id,'external_variant_id',v_external_variant_id,
    'desired_available',p_desired_available)
 ) returning id into v_outbox_id;

 return v_outbox_id;
end;
$$;

create or replace function public.apply_online_menu_availability_outbox_result()
returns trigger
language plpgsql security definer set search_path=''
as $$
declare
 v_mapping_id uuid;
 v_revision integer;
begin
 if new.action<>'update_item_availability' or new.delivery_status not in ('delivered','dead_letter') then
  return new;
 end if;
 v_mapping_id:=(new.payload->>'mapping_id')::uuid;
 v_revision:=(new.payload->>'revision')::integer;
 update public.online_menu_availability
  set confirmed_available=case when new.delivery_status='delivered' then (new.payload->>'desired_available')::boolean else confirmed_available end,
      sync_status=case when new.delivery_status='delivered' then 'synced' else 'error' end,
      last_error_code=case when new.delivery_status='delivered' then null else new.last_error_code end,
      last_error_message=case when new.delivery_status='delivered' then null else new.last_error_message end,
      updated_at=now()
  where restaurant_id=new.restaurant_id and mapping_id=v_mapping_id and revision=v_revision;
 return new;
end;
$$;

drop trigger if exists online_menu_availability_outbox_result on public.online_order_outbox;
create trigger online_menu_availability_outbox_result
 after update of delivery_status on public.online_order_outbox
 for each row execute function public.apply_online_menu_availability_outbox_result();

revoke all on function public.request_online_menu_availability(uuid,uuid,boolean) from public,anon;
grant execute on function public.request_online_menu_availability(uuid,uuid,boolean) to authenticated;

commit;
notify pgrst,'reload schema';
