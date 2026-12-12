-- DM-PR5: Swiggy/Zomato marketplace adapter foundation, idempotent imports and status outbox.
begin;

alter table public.delivery_orders drop constraint if exists delivery_orders_source_check;
alter table public.delivery_orders add constraint delivery_orders_source_check
  check (source in ('direct','qr','manual','swiggy','zomato'));

alter table public.delivery_partner_connections
  add column if not exists auth_mode text not null default 'partner_managed'
    check(auth_mode in ('partner_managed','webhook_secret','oauth')),
  add column if not exists credentials_configured boolean not null default false,
  add column if not exists sandbox_enabled boolean not null default true,
  add column if not exists live_enabled boolean not null default false,
  add column if not exists last_webhook_at timestamptz,
  add column if not exists last_sync_at timestamptz,
  add column if not exists last_error text,
  add column if not exists external_account_reference text,
  add column if not exists created_by uuid references auth.users(id) on delete set null default auth.uid();

alter table public.delivery_partner_connections
  drop constraint if exists delivery_partner_connections_provider_key_check;
alter table public.delivery_partner_connections
  add constraint delivery_partner_connections_provider_key_check
  check(provider_key in ('swiggy','zomato','other'));

create table if not exists public.delivery_marketplace_item_mappings (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 menu_item_id uuid not null,
 provider_item_id text not null,
 provider_variant_id text not null default '',
 provider_item_name text not null,
 provider_price_paise integer check(provider_price_paise is null or provider_price_paise>=0),
 modifier_map jsonb not null default '{}'::jsonb check(jsonb_typeof(modifier_map)='object'),
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,connection_id,provider_item_id,provider_variant_id),
 foreign key(restaurant_id,connection_id) references public.delivery_partner_connections(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete restrict
);
create index if not exists delivery_marketplace_mapping_menu_idx
 on public.delivery_marketplace_item_mappings(restaurant_id,menu_item_id);

create table if not exists public.delivery_marketplace_webhook_events (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 provider_event_id text not null,
 event_type text not null,
 payload jsonb not null check(jsonb_typeof(payload)='object'),
 processing_status text not null default 'received'
  check(processing_status in ('received','processing','processed','ignored','retry','failed')),
 attempt_count integer not null default 0 check(attempt_count>=0),
 last_error text,
 received_at timestamptz not null default now(),
 processed_at timestamptz,
 unique(connection_id,provider_event_id),
 foreign key(restaurant_id,connection_id) references public.delivery_partner_connections(restaurant_id,id) on delete cascade
);
create index if not exists delivery_marketplace_webhook_pending_idx
 on public.delivery_marketplace_webhook_events(processing_status,received_at)
 where processing_status in ('received','retry','failed');

create table if not exists public.delivery_marketplace_order_links (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 provider_order_id text not null,
 provider_order_code text,
 delivery_order_id uuid not null,
 provider_status text,
 last_provider_update_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 constraint delivery_marketplace_order_provider_uidx unique(connection_id,provider_order_id),
 unique(restaurant_id,delivery_order_id),
 foreign key(restaurant_id,connection_id) references public.delivery_partner_connections(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade
);

create table if not exists public.delivery_marketplace_status_outbox (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 delivery_order_id uuid not null,
 provider_order_id text not null,
 event_key text not null,
 target_status text not null,
 payload jsonb not null default '{}'::jsonb,
 delivery_status text not null default 'pending'
  check(delivery_status in ('pending','processing','sent','retry','failed','unsupported')),
 attempts integer not null default 0,
 next_attempt_at timestamptz not null default now(),
 last_error text,
 created_at timestamptz not null default now(),
 sent_at timestamptz,
 constraint delivery_marketplace_status_provider_uidx unique(connection_id,provider_order_id,event_key),
 foreign key(restaurant_id,connection_id) references public.delivery_partner_connections(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade
);
create index if not exists delivery_marketplace_outbox_pending_idx
 on public.delivery_marketplace_status_outbox(next_attempt_at)
 where delivery_status in ('pending','retry');

alter table public.delivery_marketplace_item_mappings enable row level security;
alter table public.delivery_marketplace_webhook_events enable row level security;
alter table public.delivery_marketplace_order_links enable row level security;
alter table public.delivery_marketplace_status_outbox enable row level security;
revoke all on public.delivery_marketplace_item_mappings,public.delivery_marketplace_webhook_events,
 public.delivery_marketplace_order_links,public.delivery_marketplace_status_outbox from anon,authenticated;
grant select,insert,update,delete on public.delivery_marketplace_item_mappings to authenticated;
create policy delivery_marketplace_mapping_admin_read on public.delivery_marketplace_item_mappings
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_marketplace_mapping_admin_write on public.delivery_marketplace_item_mappings
 for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
grant select on public.delivery_marketplace_order_links,public.delivery_marketplace_webhook_events,
 public.delivery_marketplace_status_outbox to authenticated;
create policy delivery_marketplace_links_admin_read on public.delivery_marketplace_order_links
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_marketplace_events_admin_read on public.delivery_marketplace_webhook_events
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_marketplace_outbox_admin_read on public.delivery_marketplace_status_outbox
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- Marketplace webhook ingestion is service-role only. A provider order is imported once,
-- and unresolved menu mappings are rejected rather than silently creating incorrect items.
create or replace function public.import_marketplace_delivery_order(
 p_connection_id uuid,p_provider_order_id text,p_provider_order_code text,
 p_customer_name text,p_customer_phone text,p_customer_email text,p_delivery_address jsonb,
 p_items jsonb,p_subtotal_paise integer,p_tax_paise integer,p_discount_paise integer,
 p_provider_status text,p_provider_payload jsonb default '{}'::jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 v_connection public.delivery_partner_connections%rowtype;
 v_order_id uuid; v_item jsonb; v_mapping public.delivery_marketplace_item_mappings%rowtype;
 v_count integer:=0; v_subtotal bigint:=0; v_source text;
begin
 if coalesce(auth.role(),'')<>'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_provider_order_id,'')),'') is null or jsonb_typeof(p_items)<>'array'
  or jsonb_typeof(p_delivery_address)<>'object' or jsonb_array_length(p_items)<1
  or jsonb_array_length(p_items)>100 then
  raise exception 'invalid_marketplace_order' using errcode='22023';
 end if;
 select * into v_connection from public.delivery_partner_connections
  where id=p_connection_id for update;
 if not found or v_connection.created_by is null or v_connection.provider_key not in ('swiggy','zomato')
  or v_connection.connection_status<>'active' or not v_connection.live_enabled then
  raise exception 'marketplace_connection_not_live' using errcode='55000';
 end if;
 select delivery_order_id into v_order_id from public.delivery_marketplace_order_links
  where connection_id=p_connection_id and provider_order_id=p_provider_order_id;
 if v_order_id is not null then return v_order_id; end if;
 v_source:=v_connection.provider_key;
 if coalesce(p_subtotal_paise,-1)<0 or coalesce(p_tax_paise,-1)<0
  or coalesce(p_discount_paise,-1)<0 or p_discount_paise>p_subtotal_paise then
  raise exception 'invalid_marketplace_totals' using errcode='22023';
 end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  select * into v_mapping from public.delivery_marketplace_item_mappings
   where restaurant_id=v_connection.restaurant_id and connection_id=p_connection_id
    and provider_item_id=v_item->>'provider_item_id'
    and provider_variant_id=coalesce(v_item->>'provider_variant_id','') and is_active;
  if not found then raise exception 'marketplace_item_mapping_missing:%',v_item->>'provider_item_id' using errcode='23503'; end if;
  if coalesce((v_item->>'quantity')::numeric,0)<=0
   or coalesce((v_item->>'quantity')::numeric,0)>10000 then
   raise exception 'invalid_marketplace_item_quantity' using errcode='22023';
  end if;
  v_count:=v_count+1;
  v_subtotal:=v_subtotal+round((v_item->>'quantity')::numeric*
   coalesce(v_mapping.provider_price_paise,(v_item->>'unit_price_paise')::integer));
 end loop;
 if v_count<>jsonb_array_length(p_items) or v_subtotal<>p_subtotal_paise then
  raise exception 'marketplace_subtotal_or_item_validation_failed' using errcode='22023';
 end if;
 insert into public.delivery_orders(restaurant_id,source,status,customer_name,customer_phone,customer_email,
  delivery_address,delivery_instructions,outlet_name,outlet_reference,subtotal_paise,tax_paise,
  discount_paise,delivery_fee_paise,total_paise,created_by,promised_at)
 values(v_connection.restaurant_id,v_source,'pending',coalesce(nullif(trim(p_customer_name),''),'Marketplace customer'),
  coalesce(nullif(trim(p_customer_phone),''),'Not provided'),nullif(trim(coalesce(p_customer_email,'')),''),
  p_delivery_address,'','Marketplace','marketplace:'||v_connection.id::text,
  p_subtotal_paise,p_tax_paise,p_discount_paise,0,p_subtotal_paise-p_discount_paise+p_tax_paise,
  v_connection.created_by,null)
 returning id into v_order_id;
 for v_item in select value from jsonb_array_elements(p_items) loop
  select * into v_mapping from public.delivery_marketplace_item_mappings
   where restaurant_id=v_connection.restaurant_id and connection_id=p_connection_id
    and provider_item_id=v_item->>'provider_item_id'
    and provider_variant_id=coalesce(v_item->>'provider_variant_id','') and is_active;
  insert into public.delivery_order_items(restaurant_id,delivery_order_id,menu_item_id,item_name,
   quantity,unit_price_paise,notes)
  values(v_connection.restaurant_id,v_order_id,v_mapping.menu_item_id,v_mapping.provider_item_name,
   (v_item->>'quantity')::numeric,coalesce(v_mapping.provider_price_paise,(v_item->>'unit_price_paise')::integer),
   coalesce(v_item->>'notes',''));
 end loop;
 insert into public.delivery_marketplace_order_links(restaurant_id,connection_id,provider_order_id,
  provider_order_code,delivery_order_id,provider_status,last_provider_update_at)
 values(v_connection.restaurant_id,p_connection_id,p_provider_order_id,p_provider_order_code,
  v_order_id,p_provider_status,now());
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,to_status,
  actor_type,metadata)
 values(v_connection.restaurant_id,v_order_id,'marketplace_order_imported','pending','partner',
  jsonb_build_object('provider',v_source,'provider_order_id',p_provider_order_id,
   'provider_order_code',p_provider_order_code));
 return v_order_id;
end $$;

revoke all on function public.import_marketplace_delivery_order(uuid,text,text,text,text,text,jsonb,jsonb,integer,integer,integer,text,jsonb) from public,anon,authenticated;
grant execute on function public.import_marketplace_delivery_order(uuid,text,text,text,text,text,jsonb,jsonb,integer,integer,integer,text,jsonb) to service_role;

-- Queue status acknowledgements only for statuses the adapter contract supports.
create or replace function public.queue_marketplace_delivery_status()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_link public.delivery_marketplace_order_links%rowtype; v_status text;
begin
 if new.status is not distinct from old.status then return new; end if;
 for v_link in select l.* from public.delivery_marketplace_order_links l
  where l.restaurant_id=new.restaurant_id and l.delivery_order_id=new.id
 loop
  v_status:=case new.status when 'confirmed' then 'accepted' when 'cancelled' then 'cancelled'
   when 'preparing' then 'preparing' when 'ready' then 'ready' when 'picked_up' then 'picked_up'
   when 'delivered' then 'delivered' else null end;
  if v_status is not null then
   insert into public.delivery_marketplace_status_outbox(restaurant_id,connection_id,delivery_order_id,
    provider_order_id,event_key,target_status,payload)
   values(new.restaurant_id,v_link.connection_id,new.id,v_link.provider_order_id,
    new.status,v_status,jsonb_build_object('provider_order_id',v_link.provider_order_id,'status',v_status))
   on conflict(connection_id,provider_order_id,event_key) do nothing;
  end if;
 end loop;
 return new;
end $$;
drop trigger if exists delivery_marketplace_status_outbox_trigger on public.delivery_orders;
create trigger delivery_marketplace_status_outbox_trigger after update of status on public.delivery_orders
 for each row execute function public.queue_marketplace_delivery_status();
revoke all on function public.queue_marketplace_delivery_status() from public,anon,authenticated;

commit;
notify pgrst,'reload schema';
