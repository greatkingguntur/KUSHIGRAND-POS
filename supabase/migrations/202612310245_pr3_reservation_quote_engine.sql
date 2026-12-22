-- PR3: deterministic reservation quote calculation shared by native and web clients.
begin;

create or replace function public.hotel_quote_reservation(
  p_hotel_id uuid,
  p_tariff_id uuid,
  p_check_in date,
  p_check_out date,
  p_room_count integer default 1,
  p_adults integer default 1,
  p_children integer default 0,
  p_discount_amount numeric default 0,
  p_tax_rate numeric default 0,
  p_package_amount numeric default 0,
  p_early_check_in boolean default false
) returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
  v_tariff public.hotel_tariffs;
  v_base_occupancy integer;
  v_nights integer;
  v_extra_adults integer;
  v_room_subtotal numeric(12,2);
  v_package numeric(12,2);
  v_early_fee numeric(12,2);
  v_discount numeric(12,2);
  v_taxable numeric(12,2);
  v_tax numeric(12,2);
  v_total numeric(12,2);
begin
  if p_check_in is null or p_check_out is null or p_check_out <= p_check_in then
    raise exception 'Check-out must be after check-in' using errcode='22023';
  end if;
  if p_room_count is null or p_room_count not between 1 and 20
     or p_adults is null or p_adults not between 1 and 20
     or p_children is null or p_children not between 0 and 20 then
    raise exception 'Invalid room or guest count' using errcode='22023';
  end if;
  if coalesce(p_discount_amount,0)<0 or coalesce(p_package_amount,0)<0
     or coalesce(p_tax_rate,0)<0 or coalesce(p_tax_rate,0)>100 then
    raise exception 'Discount, package and tax values are outside allowed limits' using errcode='22023';
  end if;
  if not public.has_hotel_admin_access(p_hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;

  select t
    into v_tariff
  from public.hotel_tariffs t
  where t.hotel_id=p_hotel_id and t.id=p_tariff_id
    and t.is_active=true
    and (t.valid_from is null or t.valid_from<=p_check_in)
    and (t.valid_to is null or t.valid_to>=p_check_out-1);

  if found then
    select rt.base_occupancy
      into v_base_occupancy
    from public.hotel_room_types rt
    where rt.hotel_id=v_tariff.hotel_id and rt.id=v_tariff.room_type_id;
  end if;

  if not found then
    raise exception 'No active tariff covers the requested stay' using errcode='P0002';
  end if;

  v_nights := p_check_out-p_check_in;
  v_extra_adults := greatest(p_adults-(coalesce(v_base_occupancy,1)*p_room_count),0);
  v_room_subtotal := round(
    (coalesce(v_tariff.base_rate,0)*p_room_count
      + coalesce(v_tariff.extra_adult_rate,0)*v_extra_adults
      + coalesce(v_tariff.extra_child_rate,0)*p_children) * v_nights, 2);
  v_package := round(coalesce(p_package_amount,0),2);
  v_early_fee := case when p_early_check_in and v_tariff.early_check_in_enabled
    then round(coalesce(v_tariff.early_check_in_fee,0)*p_room_count,2) else 0 end;
  v_discount := round(coalesce(p_discount_amount,0),2);
  v_taxable := greatest(v_room_subtotal+v_package+v_early_fee-v_discount,0);
  if coalesce(v_tariff.tax_inclusive,false) then
    v_tax := case when p_tax_rate=0 then 0 else round(v_taxable*p_tax_rate/(100+p_tax_rate),2) end;
    v_total := v_taxable;
  else
    v_tax := round(v_taxable*coalesce(p_tax_rate,0)/100,2);
    v_total := v_taxable+v_tax;
  end if;

  return jsonb_build_object(
    'nights',v_nights,'rooms',p_room_count,'adults',p_adults,'children',p_children,
    'nightly_room_rate',round(coalesce(v_tariff.base_rate,0),2),
    'room_subtotal',v_room_subtotal,'package_amount',v_package,
    'early_check_in_fee',v_early_fee,'discount_amount',v_discount,
    'tax_rate',coalesce(p_tax_rate,0),'tax_amount',v_tax,
    'tax_inclusive',coalesce(v_tariff.tax_inclusive,false),'total_amount',round(v_total,2),
    'currency_code','INR'
  );
end;
$$;

revoke all on function public.hotel_quote_reservation(uuid,uuid,date,date,integer,integer,integer,numeric,numeric,numeric,boolean) from public,anon;
grant execute on function public.hotel_quote_reservation(uuid,uuid,date,date,integer,integer,integer,numeric,numeric,numeric,boolean) to authenticated;

comment on function public.hotel_quote_reservation(uuid,uuid,date,date,integer,integer,integer,numeric,numeric,numeric,boolean)
  is 'Tenant-scoped authoritative reservation quote with occupancy, package, discount, tax and early check-in breakdown.';

commit;
