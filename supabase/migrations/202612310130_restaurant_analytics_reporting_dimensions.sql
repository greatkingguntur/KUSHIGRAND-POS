-- PR7B: expand tenant-safe restaurant analytics with hourly, payment-method and category dimensions.
begin;

create index if not exists payment_transactions_restaurant_paid_at_order_idx
 on public.payment_transactions(restaurant_id,paid_at,order_id)
 where status='paid';
create index if not exists restaurant_order_items_reporting_idx
 on public.restaurant_order_items(restaurant_id,order_id,status);

create or replace view public.web_pos_hourly_sales_detail_v
with (security_invoker=true) as
select p.restaurant_id,
       (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date sales_date,
       extract(hour from p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::integer sales_hour,
       count(*)::bigint paid_orders,
       sum(p.collected_paise)::bigint collected_paise
from public.web_pos_paid_orders_v p
left join public.web_pos_settings s on s.restaurant_id=p.restaurant_id
group by p.restaurant_id,
         (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date,
         extract(hour from p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::integer;

create or replace view public.web_pos_payment_method_sales_v
with (security_invoker=true) as
select p.restaurant_id,
       (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date sales_date,
       t.method payment_method,
       count(distinct p.order_id)::bigint paid_orders,
       count(t.id)::bigint transaction_count,
       sum(t.amount_paise)::bigint collected_paise
from public.web_pos_paid_orders_v p
join public.payment_transactions t
  on t.restaurant_id=p.restaurant_id and t.order_id=p.order_id and t.status='paid'
left join public.web_pos_settings s on s.restaurant_id=p.restaurant_id
group by p.restaurant_id,
         (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date,
         t.method;

create or replace view public.web_pos_category_performance_v
with (security_invoker=true) as
select p.restaurant_id,
       (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date sales_date,
       coalesce(c.name,'Uncategorized') category_name,
       sum(oi.quantity)::numeric(14,3) quantity_sold,
       sum(round(oi.quantity*oi.unit_price_paise))::bigint gross_sales_paise,
       count(distinct p.order_id)::bigint paid_order_count
from public.web_pos_paid_orders_v p
join public.restaurant_order_items oi
  on oi.restaurant_id=p.restaurant_id and oi.order_id=p.order_id
left join public.menu_items mi
  on mi.restaurant_id=oi.restaurant_id and mi.id=oi.menu_item_id
left join public.menu_categories c
  on c.restaurant_id=mi.restaurant_id and c.id=mi.category_id
left join public.web_pos_settings s on s.restaurant_id=p.restaurant_id
where oi.status<>'cancelled'
group by p.restaurant_id,
         (p.paid_at at time zone coalesce(s.timezone,'Asia/Kolkata'))::date,
         coalesce(c.name,'Uncategorized');

revoke all on public.web_pos_hourly_sales_detail_v,
              public.web_pos_payment_method_sales_v,
              public.web_pos_category_performance_v from anon;
grant select on public.web_pos_hourly_sales_detail_v,
                public.web_pos_payment_method_sales_v,
                public.web_pos_category_performance_v to authenticated;

notify pgrst,'reload schema';
commit;
