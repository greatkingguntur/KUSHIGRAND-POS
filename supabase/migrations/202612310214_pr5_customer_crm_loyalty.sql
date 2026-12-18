-- PR5: Customer CRM, loyalty, rewards, campaigns, consent and customer insights.
begin;

alter table public.billing_customers
  add column if not exists birthday date,
  add column if not exists anniversary date,
  add column if not exists preferences jsonb not null default '{}'::jsonb,
  add column if not exists marketing_consent boolean not null default false,
  add column if not exists marketing_consent_at timestamptz,
  add column if not exists marketing_consent_source text not null default 'not_recorded',
  add column if not exists loyalty_tier_id uuid,
  add column if not exists lifetime_value_paise bigint not null default 0,
  add column if not exists last_visit_at timestamptz,
  add column if not exists data_access_restricted boolean not null default false,
  add column if not exists archived_at timestamptz,
  add constraint billing_customers_preferences_object check(jsonb_typeof(preferences)='object');

alter table public.billing_loyalty_transactions
  add column if not exists order_id uuid,
  add column if not exists expires_at timestamptz,
  add column if not exists metadata jsonb not null default '{}'::jsonb;

create unique index if not exists billing_loyalty_order_earn_uidx
 on public.billing_loyalty_transactions(restaurant_id,order_id)
 where order_id is not null and transaction_type='earn';

create table if not exists public.billing_loyalty_tiers(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 60),
 min_lifetime_spend_paise bigint not null default 0 check(min_lifetime_spend_paise>=0),
 points_multiplier numeric(5,2) not null default 1 check(points_multiplier between 1 and 10),
 benefits jsonb not null default '[]'::jsonb check(jsonb_typeof(benefits)='array'),
 created_by uuid not null references auth.users(id),
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,name)
);

alter table public.billing_customers
 drop constraint if exists billing_customers_loyalty_tier_fk;
alter table public.billing_customers
 add constraint billing_customers_loyalty_tier_fk
 foreign key(restaurant_id,loyalty_tier_id) references public.billing_loyalty_tiers(restaurant_id,id) on delete set null (loyalty_tier_id);

create table if not exists public.billing_customer_notes(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 note text not null check(char_length(trim(note)) between 1 and 2000),
 visibility text not null default 'staff' check(visibility in ('staff','manager')),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete cascade
);

create table if not exists public.billing_coupons(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 code text not null check(code ~ '^[A-Z0-9_-]{3,32}$'),
 description text not null default '',
 discount_type text not null check(discount_type in ('percent','fixed')),
 discount_value bigint not null check(discount_value>0),
 min_order_paise bigint not null default 0 check(min_order_paise>=0),
 max_discount_paise bigint,
 starts_at timestamptz not null default now(),
 ends_at timestamptz,
 usage_limit integer,
 usage_count integer not null default 0 check(usage_count>=0),
 per_customer_limit integer not null default 1 check(per_customer_limit>0),
 is_active boolean not null default true,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,code),
 unique(restaurant_id,id),
 check((discount_type='percent' and discount_value<=100) or discount_type='fixed'),
 check(ends_at is null or ends_at>starts_at),
 check(usage_limit is null or usage_limit>0),
 check(max_discount_paise is null or max_discount_paise>0)
);

create table if not exists public.billing_coupon_redemptions(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 coupon_id uuid not null,
 customer_id uuid not null,
 order_id uuid,
 discount_paise bigint not null check(discount_paise>0),
 redeemed_by uuid not null references auth.users(id),
 redeemed_at timestamptz not null default now(),
 foreign key(restaurant_id,coupon_id) references public.billing_coupons(restaurant_id,id),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id),
 unique(restaurant_id,order_id)
);
create index if not exists billing_coupon_redemptions_customer_idx
 on public.billing_coupon_redemptions(restaurant_id,customer_id,redeemed_at desc);

create table if not exists public.billing_crm_campaigns(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 120),
 campaign_type text not null check(campaign_type in ('birthday','anniversary','winback','loyalty','custom')),
 message text not null default '',
 coupon_id uuid,
 audience_rule jsonb not null default '{}'::jsonb check(jsonb_typeof(audience_rule)='object'),
 scheduled_at timestamptz,
 status text not null default 'draft' check(status in ('draft','scheduled','active','completed','cancelled')),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,coupon_id) references public.billing_coupons(restaurant_id,id),
 unique(restaurant_id,id)
);

create table if not exists public.billing_crm_campaign_recipients(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 campaign_id uuid not null,
 customer_id uuid not null,
 delivery_status text not null default 'queued' check(delivery_status in ('queued','sent','failed','skipped')),
 delivery_reference text,
 processed_at timestamptz,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,campaign_id) references public.billing_crm_campaigns(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id),
 unique(restaurant_id,campaign_id,customer_id)
);

create table if not exists public.billing_customer_feedback(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 customer_id uuid,
 order_id uuid,
 rating smallint not null check(rating between 1 and 5),
 feedback text not null default '' check(char_length(feedback)<=3000),
 source text not null default 'pos' check(source in ('pos','qr','web','staff','other')),
 is_public boolean not null default false,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id)
);

create table if not exists public.billing_customer_access_audit(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 restricted boolean not null,
 reason text not null default '',
 changed_by uuid not null references auth.users(id),
 changed_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id)
);

create table if not exists public.billing_customer_consent_audit(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 consent_type text not null check(consent_type in ('marketing','profiling','data_processing')),
 granted boolean not null,
 source text not null check(char_length(trim(source)) between 1 and 80),
 recorded_by uuid references auth.users(id),
 recorded_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id)
);

alter table public.billing_loyalty_tiers enable row level security;
alter table public.billing_customer_notes enable row level security;
alter table public.billing_coupons enable row level security;
alter table public.billing_coupon_redemptions enable row level security;
alter table public.billing_crm_campaigns enable row level security;
alter table public.billing_crm_campaign_recipients enable row level security;
alter table public.billing_customer_feedback enable row level security;
alter table public.billing_customer_consent_audit enable row level security;
alter table public.billing_customer_access_audit enable row level security;

revoke all on public.billing_loyalty_tiers,public.billing_customer_notes,public.billing_coupons,
 public.billing_coupon_redemptions,public.billing_crm_campaigns,public.billing_crm_campaign_recipients,
 public.billing_customer_feedback,public.billing_customer_consent_audit,public.billing_customer_access_audit from anon,public;
grant select on public.billing_loyalty_tiers,public.billing_customer_notes,public.billing_coupons,
 public.billing_coupon_redemptions,public.billing_crm_campaigns,public.billing_crm_campaign_recipients,
 public.billing_customer_feedback,public.billing_customer_consent_audit,public.billing_customer_access_audit to authenticated;
grant insert,update,delete on public.billing_loyalty_tiers,public.billing_coupons,public.billing_crm_campaigns to authenticated;
grant insert,update on public.billing_customer_notes to authenticated;

do $$
declare t text;
begin
 foreach t in array array['billing_loyalty_tiers','billing_customer_notes','billing_coupons','billing_coupon_redemptions','billing_crm_campaigns','billing_crm_campaign_recipients','billing_customer_feedback','billing_customer_consent_audit','billing_customer_access_audit'] loop
  execute format('drop policy if exists %I on public.%I',t||'_tenant_read',t);
  execute format('create policy %I on public.%I for select to authenticated using(public.has_restaurant_role(restaurant_id,array[''owner'',''manager'',''cashier'']))',t||'_tenant_read',t);
 end loop;
end $$;
drop policy if exists billing_customer_access_audit_tenant_read on public.billing_customer_access_audit;
create policy billing_customer_access_audit_manager_read on public.billing_customer_access_audit for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create policy billing_loyalty_tiers_manager_write on public.billing_loyalty_tiers for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
drop policy if exists billing_customer_notes_tenant_read on public.billing_customer_notes;
create policy billing_customer_notes_tenant_read on public.billing_customer_notes for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']) or (visibility='staff' and public.has_restaurant_role(restaurant_id,array['cashier'])));
create policy billing_customer_notes_staff_insert on public.billing_customer_notes for insert to authenticated
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']) and created_by=auth.uid());
create policy billing_customer_notes_staff_update on public.billing_customer_notes for update to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy billing_coupons_manager_write on public.billing_coupons for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create policy billing_crm_campaigns_manager_write on public.billing_crm_campaigns for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
grant insert on public.billing_crm_campaign_recipients to authenticated;
create policy billing_crm_campaign_recipients_manager_insert on public.billing_crm_campaign_recipients for insert to authenticated
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and exists(select 1 from public.billing_crm_campaigns c where c.restaurant_id=billing_crm_campaign_recipients.restaurant_id and c.id=billing_crm_campaign_recipients.campaign_id));

create policy billing_customer_feedback_staff_insert on public.billing_customer_feedback for insert to authenticated
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
create policy billing_customer_feedback_manager_update on public.billing_customer_feedback for update to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));

drop policy if exists billing_customers_read on public.billing_customers;
create policy billing_customers_read on public.billing_customers for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']) or (not data_access_restricted and public.has_restaurant_role(restaurant_id,array['cashier'])));

drop policy if exists billing_customers_update on public.billing_customers;
create policy billing_customers_update on public.billing_customers for update to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']) or (not data_access_restricted and public.has_restaurant_role(restaurant_id,array['cashier'])))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) or (not data_access_restricted and public.has_restaurant_role(restaurant_id,array['cashier'])));

create or replace view public.billing_customer_purchase_history_v with(security_invoker=true) as
select o.restaurant_id,o.customer_id,c.full_name customer_name,o.id order_id,o.created_at,
 o.status,o.order_type,o.subtotal_paise,o.discount_paise,o.tax_paise,o.total_paise,
 coalesce((select sum(p.amount_paise) from public.billing_payment_attempts p where p.restaurant_id=o.restaurant_id and p.order_id=o.id and p.status='captured'),0)::bigint captured_paise
from public.restaurant_orders o join public.billing_customers c
 on c.restaurant_id=o.restaurant_id and c.id=o.customer_id
where o.customer_id is not null;

create or replace view public.billing_customer_clv_v with(security_invoker=true) as
select c.restaurant_id,c.id customer_id,c.full_name,c.phone,c.loyalty_points,c.wallet_balance_paise,
 c.lifetime_value_paise,c.last_visit_at,count(o.id)::bigint completed_orders,
 coalesce(avg(o.total_paise),0)::bigint average_order_paise,
 coalesce(sum(o.total_paise),0)::bigint completed_spend_paise,
 max(o.created_at) last_purchase_at
from public.billing_customers c left join public.restaurant_orders o
 on o.restaurant_id=c.restaurant_id and o.customer_id=c.id and o.status='completed'
group by c.restaurant_id,c.id,c.full_name,c.phone,c.loyalty_points,c.wallet_balance_paise,c.lifetime_value_paise,c.last_visit_at;

create or replace function public.record_billing_customer_consent(
 p_restaurant_id uuid,p_customer_id uuid,p_consent_type text,p_granted boolean,p_source text
) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Customer CRM access required' using errcode='42501'; end if;
 if p_consent_type not in ('marketing','profiling','data_processing') or char_length(trim(coalesce(p_source,''))) not between 1 and 80 then raise exception 'Invalid consent details' using errcode='22023'; end if;
 update public.billing_customers set marketing_consent=case when p_consent_type='marketing' then p_granted else marketing_consent end,
 marketing_consent_at=now(),marketing_consent_source=left(p_source,80),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_customer_id and is_active;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_customer_consent_audit(restaurant_id,customer_id,consent_type,granted,source,recorded_by)
 values(p_restaurant_id,p_customer_id,p_consent_type,p_granted,left(p_source,80),auth.uid());
end $$;
revoke all on function public.record_billing_customer_consent(uuid,uuid,text,boolean,text) from public,anon;
grant execute on function public.record_billing_customer_consent(uuid,uuid,text,boolean,text) to authenticated;

create or replace function public.set_billing_customer_access_restriction(
 p_restaurant_id uuid,p_customer_id uuid,p_restricted boolean,p_reason text default ''
) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 update public.billing_customers set data_access_restricted=p_restricted,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_customer_id and is_active;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_customer_access_audit(restaurant_id,customer_id,restricted,reason,changed_by)
 values(p_restaurant_id,p_customer_id,p_restricted,left(coalesce(p_reason,''),500),auth.uid());
end $$;
revoke all on function public.set_billing_customer_access_restriction(uuid,uuid,boolean,text) from public,anon;
grant execute on function public.set_billing_customer_access_restriction(uuid,uuid,boolean,text) to authenticated;

create or replace function public.create_billing_coupon(
 p_restaurant_id uuid,p_code text,p_description text,p_discount_type text,p_discount_value bigint,
 p_min_order_paise bigint default 0,p_max_discount_paise bigint default null,
 p_starts_at timestamptz default now(),p_ends_at timestamptz default null,p_usage_limit integer default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;v_code text:=upper(trim(coalesce(p_code,'')));
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if v_code !~ '^[A-Z0-9_-]{3,32}$' or p_discount_type not in ('percent','fixed') or p_discount_value<=0
  or (p_discount_type='percent' and p_discount_value>100) or p_min_order_paise<0 or (p_usage_limit is not null and p_usage_limit<=0) then
  raise exception 'Invalid coupon configuration' using errcode='22023';
 end if;
 insert into public.billing_coupons(restaurant_id,code,description,discount_type,discount_value,min_order_paise,max_discount_paise,starts_at,ends_at,usage_limit,created_by)
 values(p_restaurant_id,v_code,left(coalesce(p_description,''),500),p_discount_type,p_discount_value,p_min_order_paise,p_max_discount_paise,coalesce(p_starts_at,now()),p_ends_at,p_usage_limit,auth.uid())
 returning id into v_id;
 return v_id;
end $$;
revoke all on function public.create_billing_coupon(uuid,text,text,text,bigint,bigint,bigint,timestamptz,timestamptz,integer) from public,anon;
grant execute on function public.create_billing_coupon(uuid,text,text,text,bigint,bigint,bigint,timestamptz,timestamptz,integer) to authenticated;

create or replace function public.redeem_billing_coupon(
 p_restaurant_id uuid,p_coupon_code text,p_customer_id uuid,p_order_id uuid,p_order_subtotal_paise bigint
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_coupon public.billing_coupons%rowtype;v_order public.restaurant_orders%rowtype;v_discount bigint;v_eligible bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Customer CRM access required' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where restaurant_id=p_restaurant_id and id=p_order_id and customer_id=p_customer_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Open order for this customer was not found' using errcode='P0002'; end if;
 v_eligible:=greatest(0,coalesce(v_order.subtotal_paise,0)-coalesce(v_order.discount_paise,0));
 if p_order_subtotal_paise<=0 or p_order_subtotal_paise<>v_eligible then raise exception 'Order subtotal changed; refresh the bill and try again' using errcode='22023'; end if;
 select * into v_coupon from public.billing_coupons where restaurant_id=p_restaurant_id and code=upper(trim(p_coupon_code)) and is_active for update;
 if not found or now()<v_coupon.starts_at or (v_coupon.ends_at is not null and now()>v_coupon.ends_at)
  or v_eligible<v_coupon.min_order_paise or (v_coupon.usage_limit is not null and v_coupon.usage_count>=v_coupon.usage_limit) then
  raise exception 'Coupon is invalid, expired or not eligible' using errcode='22023';
 end if;
 if not exists(select 1 from public.billing_customers where restaurant_id=p_restaurant_id and id=p_customer_id and is_active and not data_access_restricted) then raise exception 'Customer is unavailable' using errcode='P0002'; end if;
 if (select count(*) from public.billing_coupon_redemptions where restaurant_id=p_restaurant_id and coupon_id=v_coupon.id and customer_id=p_customer_id)>=v_coupon.per_customer_limit then raise exception 'Customer redemption limit reached' using errcode='22023'; end if;
 if exists(select 1 from public.billing_coupon_redemptions where restaurant_id=p_restaurant_id and order_id=p_order_id) then raise exception 'Order already has a coupon redemption' using errcode='23505'; end if;
 v_discount:=case when v_coupon.discount_type='percent' then (v_eligible*v_coupon.discount_value/100)::bigint else v_coupon.discount_value end;
 v_discount:=least(v_discount,v_eligible,coalesce(v_coupon.max_discount_paise,v_discount));
 insert into public.billing_coupon_redemptions(restaurant_id,coupon_id,customer_id,order_id,discount_paise,redeemed_by)
 values(p_restaurant_id,v_coupon.id,p_customer_id,p_order_id,v_discount,v_user);
 update public.billing_coupons set usage_count=usage_count+1 where restaurant_id=p_restaurant_id and id=v_coupon.id;
 update public.restaurant_orders set discount_paise=coalesce(discount_paise,0)+v_discount,
  total_paise=greatest(0,coalesce(subtotal_paise,0)-(coalesce(discount_paise,0)+v_discount)+coalesce(tax_paise,0)),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_order_id;
 return v_discount;
end $$;
revoke all on function public.redeem_billing_coupon(uuid,text,uuid,uuid,bigint) from public,anon;
grant execute on function public.redeem_billing_coupon(uuid,text,uuid,uuid,bigint) to authenticated;

create or replace function public.earn_billing_order_loyalty()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_points bigint;v_tier public.billing_loyalty_tiers%rowtype;v_customer public.billing_customers%rowtype;
begin
 if new.status='completed' and old.status is distinct from new.status and new.customer_id is not null then
  select * into v_customer from public.billing_customers where restaurant_id=new.restaurant_id and id=new.customer_id and is_active and not data_access_restricted for update;
  if found then
   select * into v_tier from public.billing_loyalty_tiers where restaurant_id=new.restaurant_id and id=v_customer.loyalty_tier_id and is_active;
   v_points:=floor(greatest(0,new.total_paise)::numeric/10000 * coalesce(v_tier.points_multiplier,1))::bigint;
   if v_points>0 then
    insert into public.billing_loyalty_transactions(restaurant_id,customer_id,order_id,points,transaction_type,reference,created_by,metadata)
    values(new.restaurant_id,new.customer_id,new.id,v_points,'earn','order:'||new.id::text,coalesce(new.cashier_user_id,new.created_by),jsonb_build_object('order_total_paise',new.total_paise))
    on conflict(restaurant_id,order_id) where order_id is not null and transaction_type='earn' do nothing;
    if found then update public.billing_customers set loyalty_points=loyalty_points+v_points,
      lifetime_value_paise=lifetime_value_paise+greatest(0,new.total_paise),last_visit_at=new.created_at,updated_at=now()
      where restaurant_id=new.restaurant_id and id=new.customer_id; end if;
   else
    update public.billing_customers set lifetime_value_paise=lifetime_value_paise+greatest(0,new.total_paise),last_visit_at=new.created_at,updated_at=now()
    where restaurant_id=new.restaurant_id and id=new.customer_id;
   end if;
  end if;
 end if;
 return new;
end $$;
revoke all on function public.earn_billing_order_loyalty() from public,anon;
drop trigger if exists billing_customer_order_loyalty on public.restaurant_orders;
create trigger billing_customer_order_loyalty after update of status on public.restaurant_orders
for each row execute function public.earn_billing_order_loyalty();

create or replace function public.redeem_billing_loyalty_points(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_user uuid:=auth.uid();v_new bigint;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Customer CRM access required' using errcode='42501'; end if;
 if p_points<=0 or char_length(trim(coalesce(p_reference,''))) not between 1 and 160 then raise exception 'Invalid redemption' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where restaurant_id=p_restaurant_id and id=p_customer_id and is_active and not data_access_restricted for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points-p_points;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where restaurant_id=p_restaurant_id and id=p_customer_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,-p_points,'redeem',left(p_reference,160),v_user);
 return v_new;
end $$;
revoke all on function public.redeem_billing_loyalty_points(uuid,uuid,bigint,text) from public,anon;
grant execute on function public.redeem_billing_loyalty_points(uuid,uuid,bigint,text) to authenticated;

create or replace function public.assign_billing_customer_tier(
 p_restaurant_id uuid,p_customer_id uuid,p_tier_id uuid
) returns void language plpgsql security definer set search_path='' as $$
declare v_spend bigint;v_min bigint;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 select lifetime_value_paise into v_spend from public.billing_customers where restaurant_id=p_restaurant_id and id=p_customer_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 if p_tier_id is null then update public.billing_customers set loyalty_tier_id=null,updated_at=now() where restaurant_id=p_restaurant_id and id=p_customer_id; return; end if;
 select min_lifetime_spend_paise into v_min from public.billing_loyalty_tiers where restaurant_id=p_restaurant_id and id=p_tier_id and is_active;
 if not found then raise exception 'Active loyalty tier not found' using errcode='P0002'; end if;
 if v_spend<v_min then raise exception 'Customer does not meet the tier spending threshold' using errcode='22023'; end if;
 update public.billing_customers set loyalty_tier_id=p_tier_id,updated_at=now() where restaurant_id=p_restaurant_id and id=p_customer_id;
end $$;
revoke all on function public.assign_billing_customer_tier(uuid,uuid,uuid) from public,anon;
grant execute on function public.assign_billing_customer_tier(uuid,uuid,uuid) to authenticated;

create or replace function public.create_billing_customer_feedback(
 p_restaurant_id uuid,p_customer_id uuid,p_order_id uuid,p_rating smallint,p_feedback text,p_source text default 'pos'
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Customer CRM access required' using errcode='42501'; end if;
 if p_rating not between 1 and 5 or char_length(coalesce(p_feedback,''))>3000 or p_source not in ('pos','qr','web','staff','other') then raise exception 'Invalid feedback' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where restaurant_id=p_restaurant_id and id=p_customer_id) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if p_order_id is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and id=p_order_id) then raise exception 'Order not found' using errcode='P0002'; end if;
 insert into public.billing_customer_feedback(restaurant_id,customer_id,order_id,rating,feedback,source)
 values(p_restaurant_id,p_customer_id,p_order_id,p_rating,left(coalesce(p_feedback,''),3000),p_source) returning id into v_id;
 return v_id;
end $$;
revoke all on function public.create_billing_customer_feedback(uuid,uuid,uuid,smallint,text,text) from public,anon;
grant execute on function public.create_billing_customer_feedback(uuid,uuid,uuid,smallint,text,text) to authenticated;

commit;
notify pgrst,'reload schema';
