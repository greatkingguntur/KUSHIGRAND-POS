-- PR6G: trusted, idempotent room-tariff and ancillary guest-folio charge posting.
begin;

alter table public.hospitality_folio_charges
  add column if not exists idempotency_key uuid;

create unique index if not exists hospitality_folio_charges_idempotency_uq
  on public.hospitality_folio_charges(restaurant_id,idempotency_key)
  where idempotency_key is not null;

create or replace function public.add_hospitality_folio_charge(
 p_restaurant_id uuid,
 p_stay_id uuid,
 p_charge_type text,
 p_description text,
 p_quantity numeric,
 p_unit_amount_paise bigint,
 p_idempotency_key uuid
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_stay public.hospitality_guest_stays%rowtype;
 v_room public.hospitality_rooms%rowtype;
 v_folio public.hospitality_guest_folios%rowtype;
 v_existing public.hospitality_folio_charges%rowtype;
 v_charge_id uuid;
 v_quantity numeric(10,3);
 v_unit bigint;
 v_amount bigint;
 v_description text;
 v_units bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Guest folio charge access required' using errcode='42501';
 end if;
 if p_stay_id is null or p_idempotency_key is null or p_charge_type is null
  or p_charge_type not in ('room_tariff','laundry','other')
  or coalesce(char_length(trim(p_description)),0)>240
  or p_quantity is null or p_quantity<=0 or p_quantity>10000 or p_quantity<>round(p_quantity,3)
  or p_unit_amount_paise is null or p_unit_amount_paise<0 or p_unit_amount_paise>100000000 then
  raise exception 'Invalid guest folio charge details' using errcode='22023';
 end if;

 select * into v_stay from public.hospitality_guest_stays
  where restaurant_id=p_restaurant_id and id=p_stay_id and status='active' for update;
 if not found then raise exception 'Only an active guest stay can receive new charges' using errcode='55000'; end if;

 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and stay_id=p_stay_id for update;
 if not found then
  insert into public.hospitality_guest_folios(restaurant_id,stay_id)
   values(p_restaurant_id,p_stay_id) returning * into v_folio;
 end if;
 if v_folio.status<>'open' then raise exception 'Guest folio is closed' using errcode='55000'; end if;

 select * into v_existing from public.hospitality_folio_charges
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.stay_id<>p_stay_id or v_existing.charge_type<>p_charge_type
   or (p_charge_type<>'room_tariff' and (v_existing.description<>trim(p_description)
    or v_existing.quantity<>p_quantity or v_existing.unit_amount_paise<>p_unit_amount_paise)) then
   raise exception 'Charge idempotency key was already used for a different charge' using errcode='22023';
  end if;
  return jsonb_build_object('charge_id',v_existing.id,'amount_paise',v_existing.amount_paise,'idempotent',true);
 end if;
 if exists(select 1 from public.hospitality_invoices where restaurant_id=p_restaurant_id and folio_id=v_folio.id) then
  raise exception 'An invoice has already been issued; new charges cannot change the invoice snapshot' using errcode='55000';
 end if;

 if p_charge_type='room_tariff' then
  select * into v_room from public.hospitality_rooms
   where restaurant_id=p_restaurant_id and id=v_stay.room_id and is_active;
  if not found or v_room.tariff_paise<=0 then raise exception 'Room tariff is not configured' using errcode='55000'; end if;
  if v_stay.actual_check_in_at is null then raise exception 'Actual check-in time is missing' using errcode='55000'; end if;
  if v_room.tariff_basis='per_hour' then
   v_units:=greatest(1,ceil(extract(epoch from (now()-v_stay.actual_check_in_at))/3600.0)::bigint);
  else
   v_units:=greatest(1,ceil(extract(epoch from (now()-v_stay.actual_check_in_at))/86400.0)::bigint);
  end if;
  v_quantity:=v_units;
  v_unit:=v_room.tariff_paise;
  v_description:='Room tariff · Room '||v_room.room_number||' · '||v_units::text||
   case when v_room.tariff_basis='per_hour' then ' hour(s)' else ' night(s)' end;
 else
  if coalesce(char_length(trim(p_description)),0) not between 1 and 240 then
   raise exception 'A description is required for laundry and additional service charges' using errcode='22023';
  end if;
  if p_unit_amount_paise<=0 then raise exception 'Charge amount must be greater than zero' using errcode='22023'; end if;
  v_quantity:=p_quantity;
  v_unit:=p_unit_amount_paise;
  v_description:=trim(p_description);
 end if;
 v_amount:=round(v_quantity*v_unit)::bigint;
 if v_amount<=0 or v_amount>100000000 then raise exception 'Guest folio charge exceeds the supported amount' using errcode='22003'; end if;

 insert into public.hospitality_folio_charges(
  restaurant_id,folio_id,stay_id,charge_type,description,quantity,unit_amount_paise,amount_paise,created_by,idempotency_key
 ) values(p_restaurant_id,v_folio.id,p_stay_id,p_charge_type,v_description,v_quantity,v_unit,v_amount,v_user,p_idempotency_key)
 returning id into v_charge_id;

 update public.hospitality_guest_folios
  set subtotal_paise=subtotal_paise+v_amount,
      total_paise=total_paise+v_amount,
      updated_at=now()
  where restaurant_id=p_restaurant_id and id=v_folio.id;

 return jsonb_build_object('charge_id',v_charge_id,'amount_paise',v_amount,'idempotent',false);
end;
$$;

revoke all on function public.add_hospitality_folio_charge(uuid,uuid,text,text,numeric,bigint,uuid) from public,anon;
grant execute on function public.add_hospitality_folio_charge(uuid,uuid,text,text,numeric,bigint,uuid) to authenticated;

commit;
notify pgrst,'reload schema';
