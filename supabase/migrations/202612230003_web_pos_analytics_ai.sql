begin;
alter table public.web_pos_ingredients
 add column if not exists unit_cost_paise_per_unit numeric(12,4) not null default 0
 check(unit_cost_paise_per_unit>=0);

-- Settings may have been created earlier by the printer-settings migration,
-- so CREATE TABLE IF NOT EXISTS in the profile migration does not add this
-- reporting dependency on an existing table.
alter table public.web_pos_settings
 add column if not exists timezone text not null default 'Asia/Kolkata';

-- Only fully collected orders contribute to revenue/profit analytics.
create or replace view public.web_pos_paid_orders_v with (security_invoker=true) as
select o.restaurant_id,o.id order_id,o.order_number,o.created_at,o.completed_at,
       min(p.paid_at) paid_at,sum(p.amount_paise)::bigint collected_paise
from public.restaurant_orders o
join public.payment_transactions p on p.restaurant_id=o.restaurant_id and p.order_id=o.id and p.status='paid'
group by o.restaurant_id,o.id,o.order_number,o.created_at,o.completed_at,o.total_paise
having sum(p.amount_paise)>=o.total_paise;

create or replace view public.web_pos_daily_sales_v with (security_invoker=true) as
select p.restaurant_id,(p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date sales_date,
       count(*)::bigint paid_orders,sum(p.collected_paise)::bigint collected_paise
from public.web_pos_paid_orders_v p
left join public.web_pos_settings s on s.restaurant_id=p.restaurant_id
group by p.restaurant_id,(p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date;

create or replace view public.web_pos_hourly_sales_v with (security_invoker=true) as
select p.restaurant_id,extract(hour from p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::integer sales_hour,
       count(*)::bigint paid_orders,sum(p.collected_paise)::bigint collected_paise
from public.web_pos_paid_orders_v p
left join public.web_pos_settings s on s.restaurant_id=p.restaurant_id
where p.paid_at>=now()-interval '30 days'
group by p.restaurant_id,extract(hour from p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::integer;

create or replace view public.web_pos_item_performance_v with (security_invoker=true) as
select o.restaurant_id,(p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date sales_date,oi.menu_item_id,oi.item_name,sum(oi.quantity)::numeric(14,3) quantity_sold,
       sum(round(oi.quantity*oi.unit_price_paise))::bigint gross_sales_paise,count(distinct o.id)::bigint paid_order_count
from public.web_pos_paid_orders_v p
join public.restaurant_orders o on o.id=p.order_id and o.restaurant_id=p.restaurant_id
join public.restaurant_order_items oi on oi.order_id=o.id and oi.restaurant_id=o.restaurant_id
left join public.web_pos_settings s on s.restaurant_id=o.restaurant_id
where oi.status<>'cancelled'
group by o.restaurant_id,(p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date,oi.menu_item_id,oi.item_name;

create or replace view public.web_pos_recipe_cost_v with (security_invoker=true) as
select rc.restaurant_id,rc.menu_item_id,
       sum((rc.quantity_per_menu_unit_milli::numeric/1000)*i.unit_cost_paise_per_unit)::bigint recipe_cost_paise
from public.web_pos_recipe_components rc
join public.web_pos_ingredients i on i.id=rc.ingredient_id and i.restaurant_id=rc.restaurant_id and i.is_active
group by rc.restaurant_id,rc.menu_item_id;

create or replace view public.web_pos_profit_analysis_v with (security_invoker=true) as
select ip.restaurant_id,ip.sales_date,ip.menu_item_id,ip.item_name,ip.quantity_sold,ip.gross_sales_paise,
       coalesce(rc.recipe_cost_paise,0)::bigint unit_recipe_cost_paise,
       round(ip.quantity_sold*coalesce(rc.recipe_cost_paise,0))::bigint estimated_ingredient_cost_paise,
       (ip.gross_sales_paise-round(ip.quantity_sold*coalesce(rc.recipe_cost_paise,0)))::bigint estimated_contribution_paise
from public.web_pos_item_performance_v ip
left join public.web_pos_recipe_cost_v rc on rc.restaurant_id=ip.restaurant_id and rc.menu_item_id=ip.menu_item_id;

create or replace view public.web_pos_low_stock_v with (security_invoker=true) as
select restaurant_id,id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli
from public.web_pos_ingredients where is_active and stock_quantity_milli<=low_stock_threshold_milli;
grant select on public.web_pos_low_stock_v to authenticated;

create table if not exists public.web_pos_ai_insights (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 period_start date not null,period_end date not null,insight_text text not null check(char_length(insight_text) between 1 and 12000),
 model text not null,generated_by uuid not null references auth.users(id),created_at timestamptz not null default now(),
 check(period_end>=period_start)
);
alter table public.web_pos_ai_insights enable row level security;
revoke all on public.web_pos_ai_insights from anon;
grant select on public.web_pos_ai_insights to authenticated;
drop policy if exists web_pos_ai_insights_read on public.web_pos_ai_insights;
create policy web_pos_ai_insights_read on public.web_pos_ai_insights for select to authenticated using(public.is_restaurant_member(restaurant_id));

do $$ declare v text; begin
 foreach v in array array['web_pos_paid_orders_v','web_pos_daily_sales_v','web_pos_hourly_sales_v','web_pos_item_performance_v','web_pos_recipe_cost_v','web_pos_profit_analysis_v'] loop
  execute format('grant select on public.%I to authenticated',v);
 end loop;
end $$;
commit;