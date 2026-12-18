begin;

-- PR12: owner-scoped intelligence snapshot. All source facts are read from
-- tenant-filtered operational views; forecasts are estimates, not guarantees.
create or replace function public.funtastik_owner_intelligence_snapshot(
 p_restaurant_id uuid,
 p_from date default (current_date-29),
 p_to date default current_date
) returns jsonb
language plpgsql stable security definer set search_path=''
as $owner_intelligence$
declare
 v_result jsonb;
 v_daily jsonb;
 v_items jsonb;
 v_low_stock jsonb;
 v_forecast jsonb;
 v_anomalies jsonb;
 v_hotel jsonb:='[]'::jsonb;
 v_hotel_row record;
begin
 if auth.uid() is null then raise exception 'authentication_required' using errcode='42501'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'owner_or_manager_required' using errcode='42501';
 end if;
 if p_from is null or p_to is null or p_to<p_from or p_to-p_from>365 then
  raise exception 'invalid_report_period' using errcode='22023';
 end if;

 select coalesce(jsonb_agg(jsonb_build_object(
   'date',d.sales_date,'paid_orders',d.paid_orders,'collected_paise',d.collected_paise
 ) order by d.sales_date),'[]'::jsonb)
 into v_daily
 from public.web_pos_daily_sales_v d
 where d.restaurant_id=p_restaurant_id and d.sales_date between p_from and p_to;

 select coalesce(jsonb_agg(jsonb_build_object(
   'item',x.item_name,'quantity',x.quantity_sold,'sales_paise',x.gross_sales_paise,
   'estimated_ingredient_cost_paise',x.estimated_ingredient_cost_paise,
   'estimated_contribution_paise',x.estimated_contribution_paise
 ) order by x.gross_sales_paise desc),'[]'::jsonb)
 into v_items
 from (
  select item_name,sum(quantity_sold)::numeric(14,3) quantity_sold,
   sum(gross_sales_paise)::bigint gross_sales_paise,
   sum(estimated_ingredient_cost_paise)::bigint estimated_ingredient_cost_paise,
   sum(estimated_contribution_paise)::bigint estimated_contribution_paise
  from public.web_pos_profit_analysis_v
  where restaurant_id=p_restaurant_id and sales_date between p_from and p_to
  group by item_name order by sum(gross_sales_paise) desc limit 30
 ) x;

 select coalesce(jsonb_agg(jsonb_build_object(
  'ingredient',i.name,'unit',i.unit_code,'stock_milli',i.stock_quantity_milli,
  'threshold_milli',i.low_stock_threshold_milli,'unit_cost_paise',i.unit_cost_paise_per_unit
 ) order by i.stock_quantity_milli),'[]'::jsonb)
 into v_low_stock
 from public.web_pos_low_stock_v i where i.restaurant_id=p_restaurant_id;

 -- Simple 7-day baseline forecast from the most recent 28 calendar days.
 with days as (
  select coalesce(d.sales_date,g.day::date) sales_date,coalesce(d.collected_paise,0)::numeric sales
  from generate_series(current_date-27,current_date,interval '1 day') g(day)
  left join public.web_pos_daily_sales_v d
   on d.restaurant_id=p_restaurant_id and d.sales_date=g.day::date
 ), stats as (
  select avg(sales) avg_daily,stddev_pop(sales) sd_daily,
   sum(sales) total_28d from days
 )
 select jsonb_build_object(
  'method','28-day daily average baseline',
  'next_7_days_estimated_sales_paise',round(coalesce(avg_daily,0)*7)::bigint,
  'average_daily_sales_paise',round(coalesce(avg_daily,0))::bigint,
  'historical_28_day_sales_paise',coalesce(total_28d,0)::bigint,
  'confidence','directional estimate; seasonality and external events are not modeled'
 ) into v_forecast from stats;

 with hist as (
  select d.sales_date,d.collected_paise::numeric sales
  from public.web_pos_daily_sales_v d
  where d.restaurant_id=p_restaurant_id and d.sales_date between p_from and p_to
 ), stats as (select avg(sales) av,coalesce(stddev_pop(sales),0) sd from hist)
 select coalesce(jsonb_agg(jsonb_build_object('date',h.sales_date,'sales_paise',h.sales::bigint,
  'baseline_paise',round(s.av)::bigint,'deviation_multiple',case when s.sd=0 then null else round((h.sales-s.av)/s.sd,2) end)
  order by h.sales_date desc),'[]'::jsonb)
 into v_anomalies
 from hist h cross join stats s
 where s.sd>0 and abs(h.sales-s.av)>=2*s.sd;

 for v_hotel_row in
  select hp.id from public.hotel_properties hp
  where hp.restaurant_id=p_restaurant_id
 loop
  if public.is_hotel_member(v_hotel_row.id) then
   v_hotel:=v_hotel||jsonb_build_array(public.hotel_guest_lifecycle_dashboard(
    v_hotel_row.id,(p_from::timestamp at time zone 'UTC'),((p_to+1)::timestamp at time zone 'UTC')
   ));
  end if;
 end loop;

 select jsonb_build_object(
  'restaurant_id',p_restaurant_id,'period_start',p_from,'period_end',p_to,
  'daily_sales',v_daily,'menu_performance',v_items,'low_stock_ingredients',v_low_stock,
  'sales_forecast',v_forecast,'sales_anomalies',v_anomalies,'hotel_snapshots',v_hotel,
  'data_boundaries',jsonb_build_array(
   'Revenue uses fully collected orders only.',
   'Ingredient cost and contribution are estimates based on configured recipes and ingredient unit costs.',
   'No ingredient wastage is inferred when a wastage record is unavailable.',
   'Forecasts are directional baselines, not guaranteed outcomes.',
   'Expense anomaly and customer retention analysis require complete, consistently recorded expense and customer history.'
  )
 ) into v_result;
 return v_result;
end;
$owner_intelligence$;

revoke all on function public.funtastik_owner_intelligence_snapshot(uuid,date,date) from public,anon;
grant execute on function public.funtastik_owner_intelligence_snapshot(uuid,date,date) to authenticated;

commit;
notify pgrst,'reload schema';
