-- PR7 Multi-Outlet Management: owner-controlled restaurant groups and outlet-scoped operations.
begin;

create table if not exists public.restaurant_groups (
 id uuid primary key default gen_random_uuid(),
 owner_user_id uuid not null references auth.users(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 2 and 160),
 currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
 timezone text not null default 'Asia/Kolkata',
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(owner_user_id,id)
);
create table if not exists public.restaurant_group_outlets (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null references public.restaurant_groups(id) on delete restrict,
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_code text not null check(char_length(trim(outlet_code)) between 1 and 32),
 display_name text not null check(char_length(trim(display_name)) between 2 and 160),
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(group_id,restaurant_id),
 unique(group_id,outlet_code),
 unique(group_id,id)
);
create index if not exists restaurant_group_outlets_restaurant_idx on public.restaurant_group_outlets(restaurant_id);

create table if not exists public.restaurant_group_menu_items (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null references public.restaurant_groups(id) on delete restrict,
 source_restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 source_menu_item_id uuid not null,
 canonical_name text not null check(char_length(trim(canonical_name)) between 1 and 180),
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 unique(group_id,source_restaurant_id,source_menu_item_id),
 unique(group_id,id)
);
create table if not exists public.restaurant_outlet_menu_overrides (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null,
 outlet_id uuid not null,
 group_menu_item_id uuid not null,
 outlet_price_paise bigint check(outlet_price_paise is null or outlet_price_paise>=0),
 is_available boolean not null default true,
 updated_by uuid not null default auth.uid() references auth.users(id),
 updated_at timestamptz not null default now(),
 foreign key(group_id,outlet_id) references public.restaurant_group_outlets(group_id,id) on delete cascade,
 foreign key(group_id,group_menu_item_id) references public.restaurant_group_menu_items(group_id,id) on delete cascade,
 unique(outlet_id,group_menu_item_id)
);
create table if not exists public.restaurant_group_suppliers (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null references public.restaurant_groups(id) on delete restrict,
 supplier_name text not null check(char_length(trim(supplier_name)) between 2 and 160),
 contact_name text,
 phone text,
 email text,
 tax_identifier text,
 notes text not null default '',
 is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(group_id,id)
);
create table if not exists public.restaurant_group_supplier_outlets (
 group_id uuid not null,
 supplier_id uuid not null,
 outlet_id uuid not null,
 primary key(supplier_id,outlet_id),
 foreign key(group_id,supplier_id) references public.restaurant_group_suppliers(group_id,id) on delete cascade,
 foreign key(group_id,outlet_id) references public.restaurant_group_outlets(group_id,id) on delete cascade
);
create table if not exists public.restaurant_group_promotions (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null references public.restaurant_groups(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 2 and 120),
 discount_type text not null check(discount_type in ('percent','fixed')),
 discount_value bigint not null check(discount_value>0),
 starts_at timestamptz not null,
 ends_at timestamptz,
 outlet_ids uuid[] not null default '{}',
 is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 check((discount_type='percent' and discount_value<=100) or discount_type='fixed'),
 check(ends_at is null or ends_at>starts_at)
);
create table if not exists public.restaurant_group_audit_events (
 id uuid primary key default gen_random_uuid(),
 group_id uuid not null references public.restaurant_groups(id) on delete restrict,
 outlet_id uuid,
 actor_user_id uuid references auth.users(id),
 action text not null,
 entity_type text not null,
 entity_id text,
 details jsonb not null default '{}'::jsonb check(jsonb_typeof(details)='object'),
 created_at timestamptz not null default now(),
 foreign key(group_id,outlet_id) references public.restaurant_group_outlets(group_id,id) on delete set null (outlet_id)
);
create index if not exists restaurant_group_audit_timeline_idx on public.restaurant_group_audit_events(group_id,created_at desc);
create index if not exists restaurant_group_promotions_active_idx on public.restaurant_group_promotions(group_id,starts_at,ends_at) where is_active;

alter table public.restaurant_groups enable row level security;
alter table public.restaurant_group_outlets enable row level security;
alter table public.restaurant_group_menu_items enable row level security;
alter table public.restaurant_outlet_menu_overrides enable row level security;
alter table public.restaurant_group_suppliers enable row level security;
alter table public.restaurant_group_supplier_outlets enable row level security;
alter table public.restaurant_group_promotions enable row level security;
alter table public.restaurant_group_audit_events enable row level security;

revoke all on public.restaurant_groups,public.restaurant_group_outlets,public.restaurant_group_menu_items,
 public.restaurant_outlet_menu_overrides,public.restaurant_group_suppliers,public.restaurant_group_supplier_outlets,
 public.restaurant_group_promotions,public.restaurant_group_audit_events from public,anon;
grant select on public.restaurant_groups,public.restaurant_group_outlets,public.restaurant_group_menu_items,
 public.restaurant_outlet_menu_overrides,public.restaurant_group_suppliers,public.restaurant_group_supplier_outlets,
 public.restaurant_group_promotions,public.restaurant_group_audit_events to authenticated;
revoke insert,update,delete,truncate,references,trigger on public.restaurant_groups,public.restaurant_group_outlets,
 public.restaurant_group_menu_items,public.restaurant_outlet_menu_overrides,public.restaurant_group_suppliers,
 public.restaurant_group_supplier_outlets,public.restaurant_group_promotions,public.restaurant_group_audit_events from authenticated;

create or replace function public.has_restaurant_group_role(p_group_id uuid,p_roles text[] default array['owner'])
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.restaurant_groups g where g.id=p_group_id and g.owner_user_id=auth.uid() and g.is_active)
$$;
revoke all on function public.has_restaurant_group_role(uuid,text[]) from public,anon;
grant execute on function public.has_restaurant_group_role(uuid,text[]) to authenticated;

create policy restaurant_groups_owner_read on public.restaurant_groups for select to authenticated using(owner_user_id=auth.uid());
create policy restaurant_groups_owner_write on public.restaurant_groups for all to authenticated using(owner_user_id=auth.uid()) with check(owner_user_id=auth.uid());
create policy restaurant_group_outlets_owner_read on public.restaurant_group_outlets for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_group_menu_owner_read on public.restaurant_group_menu_items for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_outlet_menu_owner_read on public.restaurant_outlet_menu_overrides for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_group_suppliers_owner_read on public.restaurant_group_suppliers for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_group_supplier_outlets_owner_read on public.restaurant_group_supplier_outlets for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_group_promotions_owner_read on public.restaurant_group_promotions for select to authenticated using(public.has_restaurant_group_role(group_id));
create policy restaurant_group_audit_owner_read on public.restaurant_group_audit_events for select to authenticated using(public.has_restaurant_group_role(group_id));

create or replace function public.create_restaurant_group(p_name text,p_currency_code text default 'INR',p_timezone text default 'Asia/Kolkata')
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if char_length(trim(coalesce(p_name,''))) not between 2 and 160 then raise exception 'Invalid group name' using errcode='22023'; end if;
 insert into public.restaurant_groups(owner_user_id,name,currency_code,timezone)
 values(auth.uid(),trim(p_name),upper(coalesce(p_currency_code,'INR')),coalesce(p_timezone,'Asia/Kolkata')) returning id into v_id;
 insert into public.restaurant_group_audit_events(group_id,actor_user_id,action,entity_type,entity_id,details)
 values(v_id,auth.uid(),'group_created','restaurant_group',v_id::text,jsonb_build_object('name',trim(p_name)));
 return v_id;
end $$;
revoke all on function public.create_restaurant_group(text,text,text) from public,anon;
grant execute on function public.create_restaurant_group(text,text,text) to authenticated;

create or replace function public.add_restaurant_group_outlet(p_group_id uuid,p_restaurant_id uuid,p_outlet_code text,p_display_name text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if not public.has_restaurant_group_role(p_group_id) then raise exception 'Only the group owner can add outlets' using errcode='42501'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner']) then raise exception 'You must be an owner of the selected restaurant' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_outlet_code,''))) not between 1 and 32 or char_length(trim(coalesce(p_display_name,''))) not between 2 and 160 then raise exception 'Invalid outlet details' using errcode='22023'; end if;
 insert into public.restaurant_group_outlets(group_id,restaurant_id,outlet_code,display_name)
 values(p_group_id,p_restaurant_id,upper(trim(p_outlet_code)),trim(p_display_name)) returning id into v_id;
 insert into public.restaurant_group_audit_events(group_id,outlet_id,actor_user_id,action,entity_type,entity_id,details)
 values(p_group_id,v_id,auth.uid(),'outlet_added','restaurant',p_restaurant_id::text,jsonb_build_object('code',upper(trim(p_outlet_code)),'name',trim(p_display_name)));
 return v_id;
end $$;
revoke all on function public.add_restaurant_group_outlet(uuid,uuid,text,text) from public,anon;
grant execute on function public.add_restaurant_group_outlet(uuid,uuid,text,text) to authenticated;

create or replace function public.set_restaurant_outlet_menu_override(p_group_id uuid,p_outlet_id uuid,p_group_menu_item_id uuid,p_price_paise bigint,p_is_available boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_group_role(p_group_id) then raise exception 'Group owner access required' using errcode='42501'; end if;
 if p_price_paise is not null and p_price_paise<0 then raise exception 'Price cannot be negative' using errcode='22023'; end if;
 insert into public.restaurant_outlet_menu_overrides(group_id,outlet_id,group_menu_item_id,outlet_price_paise,is_available,updated_by,updated_at)
 values(p_group_id,p_outlet_id,p_group_menu_item_id,p_price_paise,coalesce(p_is_available,true),auth.uid(),now())
 on conflict(outlet_id,group_menu_item_id) do update set outlet_price_paise=excluded.outlet_price_paise,is_available=excluded.is_available,updated_by=auth.uid(),updated_at=now();
 insert into public.restaurant_group_audit_events(group_id,outlet_id,actor_user_id,action,entity_type,entity_id,details)
 values(p_group_id,p_outlet_id,auth.uid(),'outlet_menu_override_updated','group_menu_item',p_group_menu_item_id::text,
 jsonb_build_object('price_paise',p_price_paise,'is_available',p_is_available));
end $$;
revoke all on function public.set_restaurant_outlet_menu_override(uuid,uuid,uuid,bigint,boolean) from public,anon;
grant execute on function public.set_restaurant_outlet_menu_override(uuid,uuid,uuid,bigint,boolean) to authenticated;

create or replace view public.restaurant_group_outlet_sales_v with(security_invoker=true) as
select o.group_id,o.id outlet_id,o.restaurant_id,o.outlet_code,o.display_name,
 count(ro.id) filter(where ro.status='completed')::bigint completed_orders,
 coalesce(sum(ro.total_paise) filter(where ro.status='completed'),0)::bigint gross_sales_paise,
 coalesce(sum(ro.discount_paise) filter(where ro.status='completed'),0)::bigint discounts_paise,
 coalesce(sum(ro.tax_paise) filter(where ro.status='completed'),0)::bigint tax_paise,
 max(ro.created_at) last_order_at
from public.restaurant_group_outlets o
left join public.restaurant_orders ro on ro.restaurant_id=o.restaurant_id
group by o.group_id,o.id,o.restaurant_id,o.outlet_code,o.display_name;
create or replace view public.restaurant_group_outlet_expenses_v with(security_invoker=true) as
select o.group_id,o.id outlet_id,o.restaurant_id,o.outlet_code,o.display_name,
 coalesce(sum(e.amount_paise),0)::bigint expense_paise,count(e.id)::bigint expense_count
from public.restaurant_group_outlets o
left join public.billing_expenses e on e.restaurant_id=o.restaurant_id
group by o.group_id,o.id,o.restaurant_id,o.outlet_code,o.display_name;

commit;
