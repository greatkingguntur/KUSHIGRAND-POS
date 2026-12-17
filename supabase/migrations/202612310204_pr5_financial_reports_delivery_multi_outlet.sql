-- PR5: financial reporting foundations, delivery settlement accounting and multi-outlet isolation.
begin;

create table if not exists public.restaurant_outlets (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_code text not null check(outlet_code ~ '^[A-Z0-9_-]{2,24}$'),
 name text not null check(char_length(trim(name)) between 1 and 120),
 address jsonb not null default '{}'::jsonb check(jsonb_typeof(address)='object'),
 phone text not null default '',
 gstin text,
 state_code char(2),
 invoice_prefix text not null default 'INV' check(invoice_prefix ~ '^[A-Z0-9-]{1,12}$'),
 is_default boolean not null default false,
 is_active boolean not null default true,
 settings jsonb not null default '{}'::jsonb check(jsonb_typeof(settings)='object'),
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,outlet_code),
 constraint restaurant_outlets_gstin_check check(gstin is null or gstin ~ '^[0-9A-Z]{15}$')
);
create unique index if not exists restaurant_outlets_one_default
 on public.restaurant_outlets(restaurant_id) where is_default and is_active;

create table if not exists public.restaurant_outlet_members (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid not null,
 user_id uuid not null references auth.users(id) on delete cascade,
 role text not null default 'staff' check(role in ('owner','manager','cashier','staff','kitchen','waiter')),
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 primary key(restaurant_id,outlet_id,user_id),
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete cascade
);
create index if not exists restaurant_outlet_members_user_idx
 on public.restaurant_outlet_members(restaurant_id,user_id) where is_active;

-- Outlet-specific invoice numbering is isolated from the legacy restaurant sequence.
create table if not exists public.billing_outlet_invoice_counters (
 restaurant_id uuid not null,
 outlet_id uuid not null,
 financial_year text not null check(financial_year ~ '^[0-9]{4}-[0-9]{2}$'),
 last_number bigint not null default 0 check(last_number>=0),
 primary key(restaurant_id,outlet_id,financial_year),
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict
);

-- Attribute existing financial operations to an outlet without breaking legacy rows.
alter table public.restaurant_orders add column if not exists outlet_id uuid;
alter table public.billing_cash_drawers add column if not exists outlet_id uuid;
alter table public.billing_cashier_shifts add column if not exists outlet_id uuid;
alter table public.billing_expenses add column if not exists outlet_id uuid;
alter table public.billing_vendor_bills add column if not exists outlet_id uuid;
alter table public.billing_payment_attempts add column if not exists outlet_id uuid;
alter table public.billing_gateway_settlements add column if not exists outlet_id uuid;
alter table public.billing_invoices add column if not exists outlet_id uuid;

do $$
declare t text;
begin
 foreach t in array array['restaurant_orders','billing_cash_drawers','billing_cashier_shifts','billing_expenses','billing_vendor_bills','billing_payment_attempts','billing_gateway_settlements','billing_invoices'] loop
  execute format('create index if not exists %I on public.%I(restaurant_id,outlet_id,created_at desc)',t||'_outlet_created_idx',t);
  if not exists(select 1 from pg_constraint where conname=t||'_outlet_fk' and conrelid=('public.'||t)::regclass) then
   execute format('alter table public.%I add constraint %I foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict',t,t||'_outlet_fk');
  end if;
 end loop;
end $$;

-- Delivery provider fees and settlement events. Provider credentials are never stored here.
create table if not exists public.billing_delivery_channels (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid,
 provider text not null check(provider in ('website','swiggy','zomato','other')),
 display_name text not null,
 enabled boolean not null default false,
 commission_rate_bps integer not null default 0 check(commission_rate_bps between 0 and 10000),
 fixed_fee_paise bigint not null default 0 check(fixed_fee_paise>=0),
 packaging_fee_paise bigint not null default 0 check(packaging_fee_paise>=0),
 delivery_fee_paise bigint not null default 0 check(delivery_fee_paise>=0),
 settings jsonb not null default '{}'::jsonb check(jsonb_typeof(settings)='object'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id),
 unique(restaurant_id,outlet_id,provider)
);
create table if not exists public.billing_delivery_settlements (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid,
 channel_id uuid not null,
 provider_settlement_id text not null,
 period_start date not null,
 period_end date not null,
 gross_paise bigint not null check(gross_paise>=0),
 commission_paise bigint not null default 0 check(commission_paise>=0),
 other_fees_paise bigint not null default 0 check(other_fees_paise>=0),
 refunds_paise bigint not null default 0 check(refunds_paise>=0),
 net_paise bigint not null,
 status text not null default 'pending' check(status in ('pending','received','reconciled','disputed')),
 received_at timestamptz,
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,channel_id) references public.billing_delivery_channels(restaurant_id,id) on delete restrict,
 unique(restaurant_id,channel_id,provider_settlement_id),
 check(period_end>=period_start),
 check(net_paise=gross_paise-commission_paise-other_fees_paise-refunds_paise)
);
create index if not exists billing_delivery_settlements_period_idx
 on public.billing_delivery_settlements(restaurant_id,outlet_id,period_end desc);

create table if not exists public.billing_report_exports (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 outlet_id uuid,
 report_type text not null check(report_type in ('sales','tax','discounts','refunds','payments','cashier','cash_drawer','expenses','profit_loss','receivables','payables','delivery','consolidated')),
 format text not null check(format in ('csv','xlsx','pdf')),
 filters jsonb not null default '{}'::jsonb check(jsonb_typeof(filters)='object'),
 storage_path text,
 status text not null default 'queued' check(status in ('queued','processing','ready','failed','expired')),
 requested_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 completed_at timestamptz,
 foreign key(restaurant_id,outlet_id) references public.restaurant_outlets(restaurant_id,id) on delete restrict
);

-- Read permissions are tenant-scoped; outlet membership is additionally enforced by the helper.
do $$
declare t text;
begin
 foreach t in array array['restaurant_outlets','restaurant_outlet_members','billing_outlet_invoice_counters','billing_delivery_channels','billing_delivery_settlements','billing_report_exports'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon, public',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('drop policy if exists %I on public.%I',t||'_pr5_read',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.has_restaurant_role(restaurant_id,array[''owner'',''manager'',''cashier'']))',t||'_pr5_read',t);
 end loop;
end $$;

-- Outlet-scoped access predicate for app queries and RPCs.
create or replace function public.has_outlet_access(p_restaurant_id uuid,p_outlet_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select public.has_restaurant_role(p_restaurant_id,array['owner','manager'])
   or exists(select 1 from public.restaurant_outlet_members m
      where m.restaurant_id=p_restaurant_id and m.outlet_id=p_outlet_id
        and m.user_id=auth.uid() and m.is_active)
$$;
revoke all on function public.has_outlet_access(uuid,uuid) from public,anon;
grant execute on function public.has_outlet_access(uuid,uuid) to authenticated;

create or replace function public.next_billing_outlet_invoice_number(
 p_restaurant_id uuid,p_outlet_id uuid,p_financial_year text
) returns bigint language plpgsql security definer set search_path=''
as $$
declare v_number bigint;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_outlet_access(p_restaurant_id,p_outlet_id) then raise exception 'Outlet access required' using errcode='42501'; end if;
 if p_financial_year !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Invalid financial year' using errcode='22023'; end if;
 insert into public.billing_outlet_invoice_counters(restaurant_id,outlet_id,financial_year,last_number)
 values(p_restaurant_id,p_outlet_id,p_financial_year,1)
 on conflict(restaurant_id,outlet_id,financial_year)
 do update set last_number=public.billing_outlet_invoice_counters.last_number+1
 returning last_number into v_number;
 return v_number;
end $$;
revoke all on function public.next_billing_outlet_invoice_number(uuid,uuid,text) from public,anon;
grant execute on function public.next_billing_outlet_invoice_number(uuid,uuid,text) to authenticated;

-- Cashier and delivery profitability data can be consumed without exposing raw provider secrets.
create or replace view public.billing_delivery_channel_profitability
with (security_invoker=true) as
select s.restaurant_id,s.outlet_id,c.provider,
 sum(s.gross_paise)::bigint gross_paise,
 sum(s.commission_paise)::bigint commission_paise,
 sum(s.other_fees_paise)::bigint other_fees_paise,
 sum(s.refunds_paise)::bigint refunds_paise,
 sum(s.net_paise)::bigint net_paise
from public.billing_delivery_settlements s
join public.billing_delivery_channels c on c.restaurant_id=s.restaurant_id and c.id=s.channel_id
where s.status in ('received','reconciled')
group by s.restaurant_id,s.outlet_id,c.provider;

create or replace view public.billing_cashier_shift_performance
with (security_invoker=true) as
select restaurant_id,outlet_id,cashier_user_id,
 count(*)::bigint shift_count,
 sum(opening_float_paise)::bigint opening_float_paise,
 sum(coalesce(counted_cash_paise,expected_cash_paise))::bigint closing_cash_paise,
 sum(coalesce(variance_paise,0))::bigint variance_paise,
 sum(extract(epoch from (coalesce(closed_at,now())-opened_at)))::bigint duration_seconds
from public.billing_cashier_shifts
group by restaurant_id,outlet_id,cashier_user_id;

grant select on public.billing_delivery_channel_profitability,public.billing_cashier_shift_performance to authenticated;

commit;
