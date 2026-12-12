-- HCM-PR6: tenant-scoped hotel revenue intelligence and explicitly estimated forecasts.
begin;

create or replace function public.hotel_channel_revenue_intelligence(
  p_hotel_id uuid,
  p_from_date date default current_date - 29,
  p_to_date date default current_date
) returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_result jsonb;
  v_days integer;
  v_capacity integer;
  v_sold numeric;
  v_revenue numeric;
  v_adr numeric;
  v_baseline_occupancy numeric;
  v_baseline_adr numeric;
begin
  if p_hotel_id is null or p_from_date is null or p_to_date is null
     or p_to_date < p_from_date or p_to_date-p_from_date > 365 then
    raise exception 'Invalid revenue intelligence date range' using errcode='22023';
  end if;

  v_days := p_to_date-p_from_date+1;

  with days as (
    select generate_series(p_from_date,p_to_date,interval '1 day')::date as stay_date
  ), capacity as (
    select count(*)::numeric as rooms from public.hotel_rooms
    where hotel_id=p_hotel_id and is_active
      and coalesce(operational_status,'available') not in ('maintenance','blocked','out_of_service')
  ), stays as (
    select r.id,r.source,r.status,r.check_in_date,r.check_out_date,
      greatest(0,least(r.check_out_date,p_to_date+1)-greatest(r.check_in_date,p_from_date))::numeric as nights,
      greatest(1,coalesce(r.rooms_count,1))::numeric as rooms_count,
      coalesce(r.nightly_rate,0)::numeric as nightly_rate,
      coalesce(r.total_amount,0)::numeric as total_amount
    from public.hotel_reservations r
    where r.hotel_id=p_hotel_id
      and r.check_in_date<=p_to_date and r.check_out_date>p_from_date
  ), active_stays as (
    select * from stays where status not in ('cancelled','no_show')
  ), totals as (
    select coalesce(sum(nights*rooms_count),0) as room_nights,
      coalesce(sum(nights*rooms_count*nightly_rate),0) as room_revenue,
      count(*) filter(where status='cancelled') as cancellations,
      count(*) filter(where status='no_show') as no_shows,
      count(*) filter(where status in ('pending','confirmed','checked_in','checked_out')) as active_reservations
    from stays
  ), daily as (
    select d.stay_date,c.rooms,
      coalesce(sum(s.rooms_count) filter(where s.status in ('pending','confirmed','checked_in')),0) as booked_rooms
    from days d cross join capacity c
    left join public.hotel_reservations s on s.hotel_id=p_hotel_id
      and s.status in ('pending','confirmed','checked_in')
      and s.check_in_date<=d.stay_date and s.check_out_date>d.stay_date
    group by d.stay_date,c.rooms
  ), payment_totals as (
    select coalesce(sum(p.amount_paise),0)::numeric/100 as collected,
      coalesce(sum(ch.amount_paise),0)::numeric/100 as folio_charges
    from public.hotel_guest_folios f
    left join public.hotel_guest_folio_payments p on p.folio_id=f.id
    left join public.hotel_guest_folio_charges ch on ch.folio_id=f.id
    where f.hotel_id=p_hotel_id
      and exists(select 1 from public.hotel_reservations r
        where r.hotel_id=p_hotel_id and r.id=f.reservation_id
          and r.check_in_date<=p_to_date and r.check_out_date>=p_from_date)
  ), channel_rows as (
    select coalesce(nullif(source,''),'unknown') as channel,
      count(*) as reservations,
      coalesce(sum(total_amount),0) as booked_value,
      coalesce(sum(nights*rooms_count),0) as room_nights
    from stays
    where status not in ('cancelled','no_show')
    group by coalesce(nullif(source,''),'unknown')
  ), baseline as (
    select coalesce(sum(x.rooms),0) as capacity_nights,
      coalesce(sum(least(x.booked_rooms,x.rooms)),0) as booked_nights
    from (
      select d::date as stay_date,c.rooms,
        coalesce((select sum(r.rooms_count) from public.hotel_reservations r
          where r.hotel_id=p_hotel_id and r.status in ('pending','confirmed','checked_in','checked_out')
            and r.check_in_date<=d::date and r.check_out_date>d::date),0) as booked_rooms
      from generate_series(current_date-30,current_date-1,interval '1 day') d
      cross join capacity c
    ) x
  ), base_adr as (
    select coalesce(sum(r.nightly_rate*r.rooms_count*(r.check_out_date-r.check_in_date)),0)
      / nullif(sum(r.rooms_count*(r.check_out_date-r.check_in_date)),0) as adr
    from public.hotel_reservations r
    where r.hotel_id=p_hotel_id and r.status in ('confirmed','checked_in','checked_out')
      and r.check_out_date>current_date-30 and r.check_in_date<current_date
  )
  select
    coalesce(t.room_nights,0),coalesce(t.room_revenue,0),
    coalesce(c.rooms,0)*v_days,
    coalesce(pt.collected,0),coalesce(pt.folio_charges,0),
    coalesce(b.booked_nights/nullif(b.capacity_nights,0),0),
    coalesce(ba.adr,0)
  into v_sold,v_revenue,v_capacity,v_adr,v_adr,v_baseline_occupancy,v_baseline_adr
  from totals t cross join capacity c cross join payment_totals pt cross join baseline b cross join base_adr ba;

  -- Build a single auditable response. Payment totals are reported separately
  -- from room revenue to avoid counting the same stay twice.
  with days as (
    select generate_series(p_from_date,p_to_date,interval '1 day')::date stay_date
  ), cap as (
    select count(*)::numeric rooms from public.hotel_rooms where hotel_id=p_hotel_id
      and is_active and coalesce(operational_status,'available') not in ('maintenance','blocked','out_of_service')
  ), res as (
    select r.*,greatest(0,least(r.check_out_date,p_to_date+1)-greatest(r.check_in_date,p_from_date))::numeric overlap_nights
    from public.hotel_reservations r where r.hotel_id=p_hotel_id
      and r.check_in_date<=p_to_date and r.check_out_date>p_from_date
  ), daily as (
    select d.stay_date,c.rooms,
      coalesce(sum(r.rooms_count) filter(where r.status in ('pending','confirmed','checked_in')),0) booked
    from days d cross join cap c left join public.hotel_reservations r
      on r.hotel_id=p_hotel_id and r.status in ('pending','confirmed','checked_in')
      and r.check_in_date<=d.stay_date and r.check_out_date>d.stay_date
    group by d.stay_date,c.rooms
  ), channels as (
    select coalesce(nullif(source,''),'unknown') channel,count(*) reservations,
      round(coalesce(sum(total_amount),0),2) booked_revenue
    from res where status not in ('cancelled','no_show')
    group by coalesce(nullif(source,''),'unknown')
  ), payment as (
    select coalesce(sum(distinct p.id::text::numeric),0) dummy
    from public.hotel_guest_folios f
    where f.hotel_id=p_hotel_id
  ), folio as (
    select coalesce((select sum(p.amount_paise)::numeric/100
      from public.hotel_guest_folio_payments p join public.hotel_guest_folios f on f.id=p.folio_id
      where f.hotel_id=p_hotel_id and exists(select 1 from public.hotel_reservations r
       where r.id=f.reservation_id and r.hotel_id=p_hotel_id and r.check_in_date<=p_to_date and r.check_out_date>=p_from_date)),0) collected,
      coalesce((select sum(ch.amount_paise)::numeric/100
      from public.hotel_guest_folio_charges ch join public.hotel_guest_folios f on f.id=ch.folio_id
      where f.hotel_id=p_hotel_id and exists(select 1 from public.hotel_reservations r
       where r.id=f.reservation_id and r.hotel_id=p_hotel_id and r.check_in_date<=p_to_date and r.check_out_date>=p_from_date)),0) charges
  )
  select jsonb_build_object(
    'period',jsonb_build_object('from',p_from_date,'to',p_to_date,'days',v_days),
    'actual',jsonb_build_object(
      'reservations',(select count(*) from res),
      'room_nights',v_sold,
      'room_capacity_nights',v_capacity,
      'occupancy_percent',case when v_capacity>0 then round(v_sold/v_capacity*100,2) else 0 end,
      'adr',case when v_sold>0 then round(v_revenue/v_sold,2) else 0 end,
      'revpar',case when v_capacity>0 then round(v_revenue/v_capacity,2) else 0 end,
      'room_revenue',round(v_revenue,2),
      'cancelled',(select count(*) from res where status='cancelled'),
      'no_shows',(select count(*) from res where status='no_show'),
      'collected_payments',round(f.collected,2),
      'folio_charges',round(f.charges,2),
      'folio_outstanding',round(greatest(0,f.charges-f.collected),2)
    ),
    'channels',coalesce((select jsonb_agg(to_jsonb(ch) order by ch.booked_revenue desc) from channels ch),'[]'::jsonb),
    'direct_vs_ota',jsonb_build_object(
      'direct',(select count(*) from res where lower(coalesce(source,'')) in ('direct','walk_in','phone','website')),
      'ota',(select count(*) from res where lower(coalesce(source,'')) in ('ota','booking_com','expedia','agoda')),
      'other',(select count(*) from res where lower(coalesce(source,'')) not in ('direct','walk_in','phone','website','ota','booking_com','expedia','agoda') or source is null)
    ),
    'forecast',(
      select jsonb_agg(jsonb_build_object(
        'horizon_days',h,
        'estimated_occupancy_percent',round(least(100,greatest(0,coalesce((select avg(case when d.rooms>0 then least(d.booked,d.rooms)/d.rooms else 0 end)*100 from daily d),v_baseline_occupancy*100)),2),
        'estimated_adr',round(coalesce(nullif(v_baseline_adr,0),(select avg(r.nightly_rate) from res r where r.nightly_rate>0),0),2),
        'estimated_room_revenue',round(h*coalesce((select rooms from cap),0)*coalesce(v_baseline_occupancy,0)*coalesce(nullif(v_baseline_adr,0),0),2),
        'classification','estimate'
      )) from (values(7),(30),(90)) horizons(h)
    ),
    'rate_recommendation',jsonb_build_object(
      'basis','Trailing 30-day occupancy and ADR; recommendation only, not an automatic rate change.',
      'occupancy_percent',round(v_baseline_occupancy*100,2),
      'reference_adr',round(v_baseline_adr,2),
      'action',case when v_baseline_occupancy>=0.80 then 'increase' when v_baseline_occupancy<0.40 then 'consider_decrease' else 'hold' end,
      'suggested_adjustment_percent',case when v_baseline_occupancy>=0.80 then 10 when v_baseline_occupancy<0.40 then -5 else 0 end
    )
  ) into v_result from folio f;

  return v_result;
end;
$function$;

revoke all on function public.hotel_channel_revenue_intelligence(uuid,date,date) from public,anon,authenticated;
grant execute on function public.hotel_channel_revenue_intelligence(uuid,date,date) to service_role;

commit;
notify pgrst,'reload schema';
