-- DM-PR4: secure customer delivery tracking, consented location sharing and idempotent notification outbox.
begin;

create table if not exists public.delivery_tracking_tokens (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 delivery_order_id uuid not null,
 token_hash text not null unique,
 expires_at timestamptz not null default (now()+interval '30 days'),
 revoked_at timestamptz,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade
);
create index if not exists delivery_tracking_tokens_order_idx
 on public.delivery_tracking_tokens(restaurant_id,delivery_order_id,expires_at desc);
alter table public.delivery_tracking_tokens enable row level security;
revoke all on public.delivery_tracking_tokens from anon,authenticated;
grant select on public.delivery_tracking_tokens to authenticated;
create policy delivery_tracking_tokens_admin_read on public.delivery_tracking_tokens
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create table if not exists public.delivery_rider_location_pings (
 id bigint generated always as identity primary key,
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 delivery_order_id uuid not null,
 rider_id uuid not null,
 latitude double precision not null check(latitude between -90 and 90),
 longitude double precision not null check(longitude between -180 and 180),
 recorded_at timestamptz not null default now(),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,rider_id) references public.delivery_riders(restaurant_id,id) on delete cascade
);
create index if not exists delivery_location_recent_idx
 on public.delivery_rider_location_pings(restaurant_id,delivery_order_id,recorded_at desc);
alter table public.delivery_rider_location_pings enable row level security;
revoke all on public.delivery_rider_location_pings from anon,authenticated;

create table if not exists public.delivery_notification_outbox (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 delivery_order_id uuid not null,
 event_key text not null,
 channel text not null check(channel in ('sms','email','messaging')),
 destination text not null,
 payload jsonb not null default '{}'::jsonb check(jsonb_typeof(payload)='object'),
 status text not null default 'pending' check(status in ('pending','sent','failed','suppressed')),
 provider_message_id text,
 attempts integer not null default 0,
 next_attempt_at timestamptz not null default now(),
 sent_at timestamptz,
 last_error text,
 created_at timestamptz not null default now(),
 unique(restaurant_id,delivery_order_id,event_key,channel),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade
);
create index if not exists delivery_notification_pending_idx
 on public.delivery_notification_outbox(status,next_attempt_at) where status='pending';
alter table public.delivery_notification_outbox enable row level security;
revoke all on public.delivery_notification_outbox from anon,authenticated;
grant select on public.delivery_notification_outbox to authenticated;
create policy delivery_notification_admin_read on public.delivery_notification_outbox
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

alter table public.delivery_orders
 add column if not exists customer_tracking_enabled boolean not null default true,
 add column if not exists customer_location_consent boolean not null default false,
 add column if not exists estimated_delivery_at timestamptz;

create or replace function public.create_delivery_tracking_link(p_restaurant_id uuid,p_delivery_order_id uuid)
returns text language plpgsql security definer set search_path='' as $$
declare v_token text; v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_tracking_access_denied' using errcode='42501';
 end if;
 select * into v_order from public.delivery_orders where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if not v_order.customer_tracking_enabled then raise exception 'customer_tracking_disabled' using errcode='22023'; end if;
 v_token:=encode(gen_random_bytes(32),'hex');
 insert into public.delivery_tracking_tokens(restaurant_id,delivery_order_id,token_hash,created_by)
 values(p_restaurant_id,p_delivery_order_id,encode(digest(v_token,'sha256'),'hex'),auth.uid());
 return v_token;
end $$;

create or replace function public.get_public_delivery_tracking(p_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype; v_zone public.delivery_zones%rowtype;
 v_token public.delivery_tracking_tokens%rowtype; v_events jsonb; v_location jsonb;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return null; end if;
 select * into v_token from public.delivery_tracking_tokens
 where token_hash=encode(digest(p_token,'sha256'),'hex') and revoked_at is null and expires_at>now();
 if not found then return null; end if;
 select * into v_order from public.delivery_orders
 where id=v_token.delivery_order_id and restaurant_id=v_token.restaurant_id;
 if not found then return null; end if;
 select * into v_zone from public.delivery_zones where id=v_order.zone_id and restaurant_id=v_order.restaurant_id;
 select coalesce(jsonb_agg(jsonb_build_object(
  'status',coalesce(to_status,event_type),'label',replace(coalesce(to_status,event_type),'_',' '),
  'at',occurred_at,'note',case when event_type in ('ready_for_pickup','rider_assigned','delivery_picked_up','delivery_delivered') then notes else null end
 ) order by occurred_at),'[]'::jsonb) into v_events
 from public.delivery_tracking_events
 where restaurant_id=v_order.restaurant_id and delivery_order_id=v_order.id;
 if v_order.customer_location_consent and v_order.status in ('assigned','picked_up') then
  select jsonb_build_object('latitude',latitude,'longitude',longitude,'recorded_at',recorded_at)
  into v_location from public.delivery_rider_location_pings
  where restaurant_id=v_order.restaurant_id and delivery_order_id=v_order.id
    and recorded_at>now()-interval '15 minutes'
  order by recorded_at desc limit 1;
 end if;
 return jsonb_build_object(
  'order_number',v_order.order_number,'status',v_order.status,'created_at',v_order.created_at,
  'estimated_delivery_at',coalesce(v_order.estimated_delivery_at,
    v_order.created_at+make_interval(mins=>coalesce(v_zone.estimated_delivery_minutes,45))),
  'customer_support',jsonb_build_object('phone',null,'email',null),
  'events',v_events,'rider_location',v_location,
  'location_enabled',v_order.customer_location_consent and v_order.status in ('assigned','picked_up')
 );
end $$;

create or replace function public.record_delivery_rider_location(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_latitude double precision,p_longitude double precision
) returns boolean language plpgsql security definer set search_path='' as $$
declare v_assignment public.delivery_rider_assignments%rowtype; v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'authentication_required' using errcode='42501'; end if;
 if p_latitude not between -90 and 90 or p_longitude not between -180 and 180 then
  raise exception 'invalid_location' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found or not v_order.customer_location_consent or v_order.status not in ('assigned','picked_up') then
  raise exception 'location_sharing_not_enabled' using errcode='42501';
 end if;
 select a.* into v_assignment from public.delivery_rider_assignments a
 join public.delivery_riders r on r.id=a.rider_id and r.restaurant_id=a.restaurant_id
 where a.restaurant_id=p_restaurant_id and a.delivery_order_id=p_delivery_order_id
  and a.status in ('assigned','picked_up') and r.auth_user_id=auth.uid()
 limit 1;
 if not found then raise exception 'rider_order_access_denied' using errcode='42501'; end if;
 insert into public.delivery_rider_location_pings(restaurant_id,delivery_order_id,rider_id,latitude,longitude)
 values(p_restaurant_id,p_delivery_order_id,v_assignment.rider_id,p_latitude,p_longitude);
 delete from public.delivery_rider_location_pings
 where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id
  and recorded_at<now()-interval '24 hours';
 return true;
end $$;


create or replace function public.set_delivery_tracking_preferences(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_enabled boolean,p_location_consent boolean
) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_tracking_access_denied' using errcode='42501';
 end if;
 update public.delivery_orders set customer_tracking_enabled=coalesce(p_enabled,false),
  customer_location_consent=coalesce(p_enabled,false) and coalesce(p_location_consent,false),
  updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_delivery_order_id;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if not coalesce(p_enabled,false) or not coalesce(p_location_consent,false) then
  delete from public.delivery_rider_location_pings where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id;
 end if;
 return true;
end $$;

create or replace function public.queue_delivery_customer_notifications()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_key text;
begin
 if new.status is not distinct from old.status then return new; end if;
 v_key:=new.status||':'||coalesce(new.updated_at::text,'');
 if nullif(trim(coalesce(new.customer_phone,'')),'') is not null then
  insert into public.delivery_notification_outbox(restaurant_id,delivery_order_id,event_key,channel,destination,payload)
  values(new.restaurant_id,new.id,new.status,'sms',new.customer_phone,
   jsonb_build_object('order_number',new.order_number,'status',new.status))
  on conflict(restaurant_id,delivery_order_id,event_key,channel) do nothing;
 end if;
 if nullif(trim(coalesce(new.customer_email,'')),'') is not null then
  insert into public.delivery_notification_outbox(restaurant_id,delivery_order_id,event_key,channel,destination,payload)
  values(new.restaurant_id,new.id,new.status,'email',new.customer_email,
   jsonb_build_object('order_number',new.order_number,'status',new.status))
  on conflict(restaurant_id,delivery_order_id,event_key,channel) do nothing;
 end if;
 return new;
end $$;
drop trigger if exists delivery_customer_notification_queue on public.delivery_orders;
create trigger delivery_customer_notification_queue after update of status on public.delivery_orders
 for each row execute function public.queue_delivery_customer_notifications();

revoke all on function public.set_delivery_tracking_preferences(uuid,uuid,boolean,boolean) from public,anon;
grant execute on function public.set_delivery_tracking_preferences(uuid,uuid,boolean,boolean) to authenticated;
revoke all on function public.queue_delivery_customer_notifications() from public,anon,authenticated;
\nrevoke all on function public.create_delivery_tracking_link(uuid,uuid) from public,anon;
grant execute on function public.create_delivery_tracking_link(uuid,uuid) to authenticated;
revoke all on function public.get_public_delivery_tracking(text) from public,authenticated;
grant execute on function public.get_public_delivery_tracking(text) to anon,authenticated;
revoke all on function public.record_delivery_rider_location(uuid,uuid,double precision,double precision) from public,anon;
grant execute on function public.record_delivery_rider_location(uuid,uuid,double precision,double precision) to authenticated;

commit;
notify pgrst,'reload schema';
