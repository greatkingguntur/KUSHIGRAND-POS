-- Hotel Guest Portal PR1: public catalogue, live availability and verified direct booking.
begin;

create extension if not exists pgcrypto;

alter table public.hotel_properties
  add column if not exists public_booking_slug text,
  add column if not exists public_booking_enabled boolean not null default false,
  add column if not exists public_gallery_urls jsonb not null default '[]'::jsonb
    check (jsonb_typeof(public_gallery_urls) = 'array');

alter table public.hotel_room_types
  add column if not exists public_image_urls jsonb not null default '[]'::jsonb
    check (jsonb_typeof(public_image_urls) = 'array'),
  add column if not exists public_facilities jsonb not null default '[]'::jsonb
    check (jsonb_typeof(public_facilities) = 'array');

alter table public.hotel_reservations
  add column if not exists guest_portal_access_hash text,
  add column if not exists guest_portal_request_id uuid;

update public.hotel_properties
   set public_booking_slug = lower(trim(both '-' from regexp_replace(
     coalesce(nullif(property_code,''), display_name), '[^a-zA-Z0-9]+', '-', 'g'
   ))) || '-' || substr(replace(id::text,'-',''),1,6)
 where public_booking_slug is null or trim(public_booking_slug) = '';

create unique index if not exists hotel_properties_public_booking_slug_idx
  on public.hotel_properties(lower(public_booking_slug));
create unique index if not exists hotel_reservations_guest_portal_request_idx
  on public.hotel_reservations(guest_portal_request_id)
  where guest_portal_request_id is not null;

alter table public.hotel_properties enable row level security;
alter table public.hotel_room_types enable row level security;
alter table public.hotel_reservations enable row level security;
revoke all on public.hotel_properties, public.hotel_room_types, public.hotel_reservations from anon;

-- Public read endpoint returns only explicitly published property and room catalogue fields.
create or replace function public.hotel_guest_portal_catalogue(
  p_slug text,
  p_check_in date,
  p_check_out date,
  p_guests integer default 1,
  p_room_type_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $portal_catalogue$
declare
  v_hotel public.hotel_properties%rowtype;
  v_result jsonb;
begin
  if p_slug is null or length(trim(p_slug)) not between 2 and 160
     or p_check_in is null or p_check_out is null or p_check_out <= p_check_in
     or p_guests not between 1 and 20 then
    raise exception 'invalid_search' using errcode = '22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug) = lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled
   limit 1;
  if not found then raise exception 'property_not_found' using errcode = 'P0002'; end if;
  if p_check_in < (now() at time zone v_hotel.timezone)::date then
    raise exception 'invalid_search' using errcode = '22023';
  end if;

  select jsonb_build_object(
    'property', jsonb_build_object(
      'id', v_hotel.id, 'name', v_hotel.display_name, 'description', v_hotel.description,
      'phone', v_hotel.phone, 'email', v_hotel.email, 'website', v_hotel.website,
      'address', concat_ws(', ', v_hotel.address_line1, v_hotel.address_line2,
        v_hotel.city, v_hotel.state, v_hotel.postal_code, v_hotel.country),
      'city', v_hotel.city, 'logo_path', v_hotel.logo_path,
      'gallery', v_hotel.public_gallery_urls, 'check_in_time', v_hotel.check_in_time,
      'check_out_time', v_hotel.check_out_time, 'currency', v_hotel.currency_code
    ),
    'rooms', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', rt.id, 'name', rt.name, 'code', rt.code, 'description', rt.description,
        'max_adults', rt.max_adults, 'max_children', rt.max_children,
        'capacity', rt.base_occupancy, 'bed_configuration', rt.bed_configuration,
        'size_sqft', rt.size_sqft, 'images', rt.public_image_urls,
        'facilities', rt.public_facilities,
        'available_rooms', (
          select count(*) from public.hotel_rooms r
           where r.hotel_id = v_hotel.id and r.room_type_id = rt.id
             and r.is_active and r.operational_status in ('available','reserved')
             and r.housekeeping_status in ('clean','inspected')
             and not exists (
               select 1 from public.hotel_reservations b
                where b.hotel_id = v_hotel.id and b.room_id = r.id
                  and b.status in ('pending','confirmed','checked_in')
                  and daterange(b.check_in_date,b.check_out_date,'[)')
                      && daterange(p_check_in,p_check_out,'[)')
             )
        ),
        'nightly_rate', coalesce((
          select t.base_rate from public.hotel_tariffs t
           where t.hotel_id = v_hotel.id and t.room_type_id = rt.id and t.is_active
             and (t.valid_from is null or t.valid_from <= p_check_in)
             and (t.valid_to is null or t.valid_to >= p_check_out - 1)
             and extract(dow from p_check_in)::smallint = any(t.days_of_week)
           order by t.base_rate asc limit 1
        ), 0)
      ) order by rt.sort_order, rt.name)
      from public.hotel_room_types rt
      where rt.hotel_id = v_hotel.id and rt.is_active
        and rt.base_occupancy >= p_guests
        and rt.max_adults + rt.max_children >= p_guests
        and (p_room_type_id is null or rt.id = p_room_type_id)
    ), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$portal_catalogue$;

-- Create guest, choose a currently clean room, and insert reservation in one transaction.
-- The room-type advisory lock serializes public requests; the exclusion constraint remains
-- the final protection against overlap from all Hotel POS and channel-manager writers.
create or replace function public.hotel_guest_portal_book(
  p_slug text,
  p_room_type_id uuid,
  p_check_in date,
  p_check_out date,
  p_adults integer,
  p_children integer,
  p_full_name text,
  p_mobile text,
  p_email text,
  p_special_requests text default null,
  p_request_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $portal_book$
declare
  v_hotel public.hotel_properties%rowtype;
  v_room_type public.hotel_room_types%rowtype;
  v_room public.hotel_rooms%rowtype;
  v_guest public.hotel_guests%rowtype;
  v_reservation public.hotel_reservations%rowtype;
  v_tariff public.hotel_tariffs%rowtype;
  v_reference text;
  v_code text;
  v_nights integer;
  v_rate numeric(12,2);
  v_total numeric(12,2);
begin
  if p_slug is null or length(trim(p_slug)) not between 2 and 160
     or p_room_type_id is null or p_check_in is null or p_check_out is null
     or p_check_out <= p_check_in
     or p_adults not between 1 and 20 or p_children not between 0 and 20
     or p_adults + p_children < 1 or length(trim(coalesce(p_full_name,''))) not between 2 and 160
     or length(regexp_replace(coalesce(p_mobile,''),'[^0-9]','','g')) not between 10 and 15
     or length(trim(coalesce(p_email,''))) not between 5 and 254
     or position('@' in p_email) < 2 then
    raise exception 'invalid_booking_details' using errcode='22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'property_not_found' using errcode='P0002'; end if;
  if p_check_in < (now() at time zone v_hotel.timezone)::date then
    raise exception 'invalid_booking_details' using errcode='22023';
  end if;

  if p_request_id is not null then
    select * into v_reservation from public.hotel_reservations
     where hotel_id=v_hotel.id and guest_portal_request_id=p_request_id limit 1;
    if found then
      v_code := upper(encode(extensions.gen_random_bytes(8),'hex'));
      update public.hotel_reservations
         set guest_portal_access_hash=encode(extensions.digest(v_code,'sha256'),'hex')
       where hotel_id=v_hotel.id and id=v_reservation.id;
      return jsonb_build_object('reservation_id',v_reservation.id,
        'booking_reference',v_reservation.reservation_number,'access_code',v_code,
        'status',v_reservation.status,'duplicate',true);
    end if;
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_hotel.id::text || ':' || p_room_type_id::text, 0)
  );
  select * into v_room_type from public.hotel_room_types rt
   where rt.hotel_id=v_hotel.id and rt.id=p_room_type_id and rt.is_active
     and rt.base_occupancy >= p_adults + p_children
     and rt.max_adults >= p_adults and rt.max_children >= p_children;
  if not found then raise exception 'room_type_unavailable' using errcode='P0001'; end if;

  select * into v_room from public.hotel_rooms r
   where r.hotel_id=v_hotel.id and r.room_type_id=p_room_type_id
     and r.is_active and r.operational_status in ('available','reserved')
     and r.housekeeping_status in ('clean','inspected')
     and not exists (
       select 1 from public.hotel_reservations b
        where b.hotel_id=v_hotel.id and b.room_id=r.id
          and b.status in ('pending','confirmed','checked_in')
          and daterange(b.check_in_date,b.check_out_date,'[)')
              && daterange(p_check_in,p_check_out,'[)')
     )
   order by r.room_number
   limit 1
   for update skip locked;
  if not found then raise exception 'no_rooms_available' using errcode='P0001'; end if;

  select t.* into v_tariff from public.hotel_tariffs t
   where t.hotel_id=v_hotel.id and t.room_type_id=p_room_type_id and t.is_active
     and (t.valid_from is null or t.valid_from<=p_check_in)
     and (t.valid_to is null or t.valid_to>=p_check_out-1)
     and extract(dow from p_check_in)::smallint=any(t.days_of_week)
   order by t.base_rate asc limit 1;
  v_rate := coalesce(v_tariff.base_rate,0);
  v_nights := p_check_out-p_check_in;
  v_total := v_rate*v_nights;

  insert into public.hotel_guests(hotel_id,full_name,email,phone,country)
  values(v_hotel.id,trim(p_full_name),lower(trim(p_email)),
    regexp_replace(p_mobile,'[^0-9+]','','g'),'India')
  returning * into v_guest;

  v_reference := 'WEB-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
  v_code := upper(encode(extensions.gen_random_bytes(8),'hex'));
  insert into public.hotel_reservations(
    hotel_id,reservation_number,guest_id,room_id,room_type_id,tariff_id,source,status,
    check_in_date,check_out_date,adults,children,rooms_count,nightly_rate,
    total_amount,special_requests,guest_portal_access_hash,guest_portal_request_id
  ) values (
    v_hotel.id,v_reference,v_guest.id,v_room.id,p_room_type_id,v_tariff.id,'website','confirmed',
    p_check_in,p_check_out,p_adults,p_children,1,v_rate,v_total,
    left(nullif(trim(p_special_requests),''),2000),
    encode(extensions.digest(v_code,'sha256'),'hex'),p_request_id
  ) returning * into v_reservation;

  return jsonb_build_object(
    'reservation_id',v_reservation.id,'booking_reference',v_reference,
    'access_code',v_code,'status',v_reservation.status,'room_number',v_room.room_number,
    'room_type',v_room_type.name,'check_in',p_check_in,'check_out',p_check_out,
    'nights',v_nights,'nightly_rate',v_rate,'total_amount',v_total,
    'check_in_time',v_hotel.check_in_time,'check_out_time',v_hotel.check_out_time
  );
end;
$portal_book$;

create or replace function public.hotel_guest_portal_lookup(
  p_slug text, p_booking_reference text, p_access_code text
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_lookup$
declare v_res public.hotel_reservations%rowtype; v_hotel public.hotel_properties%rowtype;
begin
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status',v_res.status,
    'check_in',v_res.check_in_date,'check_out',v_res.check_out_date,
    'adults',v_res.adults,'children',v_res.children,'total_amount',v_res.total_amount,
    'cancellation_reason',v_res.cancellation_reason);
end;
$portal_lookup$;

create or replace function public.hotel_guest_portal_cancel(
  p_slug text, p_booking_reference text, p_access_code text, p_reason text default null
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_cancel$
declare
  v_res public.hotel_reservations%rowtype;
  v_hotel public.hotel_properties%rowtype;
  v_tariff public.hotel_tariffs%rowtype;
  v_cancel_hours integer := 24;
  v_cancel_policy text;
begin
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  v_cancel_hours := 24;
  v_cancel_policy := coalesce(v_hotel.settings->'guest_portal'->>'free_cancellation_hours','');
  if length(v_cancel_policy) between 1 and 3 and v_cancel_policy !~ '[^0-9]' then
    v_cancel_hours := least(v_cancel_policy::integer,720);
  end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_tariff from public.hotel_tariffs t
   where t.hotel_id=v_hotel.id and t.id=v_res.tariff_id;
  if v_res.status <> 'confirmed' or v_tariff.rate_plan='non_refundable'
     or (v_res.check_in_date + v_hotel.check_in_time) at time zone v_hotel.timezone
        <= now() + make_interval(hours => v_cancel_hours) then
    raise exception 'booking_not_cancellable' using errcode='P0001';
  end if;
  update public.hotel_reservations set status='cancelled',
    cancelled_at=now(), cancellation_reason=left(nullif(trim(p_reason),''),500),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status','cancelled');
end;
$portal_cancel$;

create or replace function public.hotel_guest_portal_modify(
  p_slug text, p_booking_reference text, p_access_code text,
  p_check_in date, p_check_out date
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_modify$
declare v_res public.hotel_reservations%rowtype; v_hotel public.hotel_properties%rowtype;
begin
  if p_check_in is null or p_check_out is null or p_check_out <= p_check_in then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if p_check_in < (now() at time zone v_hotel.timezone)::date then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if v_res.status <> 'confirmed' or v_res.check_in_date <= (now() at time zone v_hotel.timezone)::date then
    raise exception 'booking_not_modifiable' using errcode='P0001';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_res.hotel_id::text || ':' || v_res.room_type_id::text,0)
  );
  if exists (
    select 1 from public.hotel_reservations r
     where r.hotel_id=v_res.hotel_id and r.room_id=v_res.room_id
       and r.id<>v_res.id and r.status in ('pending','confirmed','checked_in')
       and daterange(r.check_in_date,r.check_out_date,'[)')
           && daterange(p_check_in,p_check_out,'[)')
  ) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  update public.hotel_reservations set check_in_date=p_check_in,check_out_date=p_check_out,
    total_amount=nightly_rate*(p_check_out-p_check_in),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,
    'status','confirmed','check_in',p_check_in,'check_out',p_check_out);
end;
$portal_modify$;

revoke all on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_lookup(text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_cancel(text,text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_modify(text,text,text,date,date) from public,authenticated;
grant execute on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) to anon;
grant execute on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) to anon;
grant execute on function public.hotel_guest_portal_lookup(text,text,text) to anon;
grant execute on function public.hotel_guest_portal_cancel(text,text,text,text) to anon;
grant execute on function public.hotel_guest_portal_modify(text,text,text,date,date) to anon;

commit;

      then least((v_hotel.settings->'guest_portal'->>'free_cancellation_hours')::integer,720)
    else 24 end;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status',v_res.status,
    'check_in',v_res.check_in_date,'check_out',v_res.check_out_date,
    'adults',v_res.adults,'children',v_res.children,'total_amount',v_res.total_amount,
    'cancellation_reason',v_res.cancellation_reason);
end;
$portal_lookup$;

create or replace function public.hotel_guest_portal_cancel(
  p_slug text, p_booking_reference text, p_access_code text, p_reason text default null
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_cancel$
declare
  v_res public.hotel_reservations%rowtype;
  v_hotel public.hotel_properties%rowtype;
  v_tariff public.hotel_tariffs%rowtype;
  v_cancel_hours integer := 24;
begin
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_tariff from public.hotel_tariffs t
   where t.hotel_id=v_hotel.id and t.id=v_res.tariff_id;
  if v_res.status <> 'confirmed' or v_tariff.rate_plan='non_refundable'
     or v_res.check_in_date::timestamp + v_hotel.check_in_time
        <= now() + make_interval(hours => v_cancel_hours) then
    raise exception 'booking_not_cancellable' using errcode='P0001';
  end if;
  update public.hotel_reservations set status='cancelled',
    cancelled_at=now(), cancellation_reason=left(nullif(trim(p_reason),''),500),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status','cancelled');
end;
$portal_cancel$;

create or replace function public.hotel_guest_portal_modify(
  p_slug text, p_booking_reference text, p_access_code text,
  p_check_in date, p_check_out date
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_modify$
declare v_res public.hotel_reservations%rowtype; v_hotel public.hotel_properties%rowtype;
begin
  if p_check_in is null or p_check_out is null or p_check_in < current_date
     or p_check_out <= p_check_in then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if v_res.status <> 'confirmed' or v_res.check_in_date <= current_date then
    raise exception 'booking_not_modifiable' using errcode='P0001';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_res.hotel_id::text || ':' || v_res.room_type_id::text,0)
  );
  if exists (
    select 1 from public.hotel_reservations r
     where r.hotel_id=v_res.hotel_id and r.room_id=v_res.room_id
       and r.id<>v_res.id and r.status in ('pending','confirmed','checked_in')
       and daterange(r.check_in_date,r.check_out_date,'[)')
           && daterange(p_check_in,p_check_out,'[)')
  ) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  update public.hotel_reservations set check_in_date=p_check_in,check_out_date=p_check_out,
    total_amount=nightly_rate*(p_check_out-p_check_in),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,
    'status','confirmed','check_in',p_check_in,'check_out',p_check_out);
end;
$portal_modify$;

revoke all on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_lookup(text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_cancel(text,text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_modify(text,text,text,date,date) from public,authenticated;
grant execute on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) to anon;
grant execute on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) to anon;
grant execute on function public.hotel_guest_portal_lookup(text,text,text) to anon;
grant execute on function public.hotel_guest_portal_cancel(text,text,text,text) to anon;
grant execute on function public.hotel_guest_portal_modify(text,text,text,date,date) to anon;

commit;
 then
    v_cancel_hours := least((v_hotel.settings->'guest_portal'->>'free_cancellation_hours')::integer,720);
  end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_tariff from public.hotel_tariffs t
   where t.hotel_id=v_hotel.id and t.id=v_res.tariff_id;
  if v_res.status <> 'confirmed' or v_tariff.rate_plan='non_refundable'
     or (v_res.check_in_date + v_hotel.check_in_time) at time zone v_hotel.timezone
        <= now() + make_interval(hours => v_cancel_hours) then
    raise exception 'booking_not_cancellable' using errcode='P0001';
  end if;
  update public.hotel_reservations set status='cancelled',
    cancelled_at=now(), cancellation_reason=left(nullif(trim(p_reason),''),500),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status','cancelled');
end;
$portal_cancel$;

create or replace function public.hotel_guest_portal_modify(
  p_slug text, p_booking_reference text, p_access_code text,
  p_check_in date, p_check_out date
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_modify$
declare v_res public.hotel_reservations%rowtype; v_hotel public.hotel_properties%rowtype;
begin
  if p_check_in is null or p_check_out is null or p_check_out <= p_check_in then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if p_check_in < (now() at time zone v_hotel.timezone)::date then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if v_res.status <> 'confirmed' or v_res.check_in_date <= (now() at time zone v_hotel.timezone)::date then
    raise exception 'booking_not_modifiable' using errcode='P0001';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_res.hotel_id::text || ':' || v_res.room_type_id::text,0)
  );
  if exists (
    select 1 from public.hotel_reservations r
     where r.hotel_id=v_res.hotel_id and r.room_id=v_res.room_id
       and r.id<>v_res.id and r.status in ('pending','confirmed','checked_in')
       and daterange(r.check_in_date,r.check_out_date,'[)')
           && daterange(p_check_in,p_check_out,'[)')
  ) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  update public.hotel_reservations set check_in_date=p_check_in,check_out_date=p_check_out,
    total_amount=nightly_rate*(p_check_out-p_check_in),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,
    'status','confirmed','check_in',p_check_in,'check_out',p_check_out);
end;
$portal_modify$;

revoke all on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_lookup(text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_cancel(text,text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_modify(text,text,text,date,date) from public,authenticated;
grant execute on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) to anon;
grant execute on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) to anon;
grant execute on function public.hotel_guest_portal_lookup(text,text,text) to anon;
grant execute on function public.hotel_guest_portal_cancel(text,text,text,text) to anon;
grant execute on function public.hotel_guest_portal_modify(text,text,text,date,date) to anon;

commit;

      then least((v_hotel.settings->'guest_portal'->>'free_cancellation_hours')::integer,720)
    else 24 end;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status',v_res.status,
    'check_in',v_res.check_in_date,'check_out',v_res.check_out_date,
    'adults',v_res.adults,'children',v_res.children,'total_amount',v_res.total_amount,
    'cancellation_reason',v_res.cancellation_reason);
end;
$portal_lookup$;

create or replace function public.hotel_guest_portal_cancel(
  p_slug text, p_booking_reference text, p_access_code text, p_reason text default null
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_cancel$
declare
  v_res public.hotel_reservations%rowtype;
  v_hotel public.hotel_properties%rowtype;
  v_tariff public.hotel_tariffs%rowtype;
  v_cancel_hours integer := 24;
begin
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_tariff from public.hotel_tariffs t
   where t.hotel_id=v_hotel.id and t.id=v_res.tariff_id;
  if v_res.status <> 'confirmed' or v_tariff.rate_plan='non_refundable'
     or v_res.check_in_date::timestamp + v_hotel.check_in_time
        <= now() + make_interval(hours => v_cancel_hours) then
    raise exception 'booking_not_cancellable' using errcode='P0001';
  end if;
  update public.hotel_reservations set status='cancelled',
    cancelled_at=now(), cancellation_reason=left(nullif(trim(p_reason),''),500),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,'status','cancelled');
end;
$portal_cancel$;

create or replace function public.hotel_guest_portal_modify(
  p_slug text, p_booking_reference text, p_access_code text,
  p_check_in date, p_check_out date
) returns jsonb
language plpgsql security definer set search_path=''
as $portal_modify$
declare v_res public.hotel_reservations%rowtype; v_hotel public.hotel_properties%rowtype;
begin
  if p_check_in is null or p_check_out is null or p_check_in < current_date
     or p_check_out <= p_check_in then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_hotel from public.hotel_properties h
   where lower(h.public_booking_slug)=lower(trim(p_slug))
     and h.is_active and h.public_booking_enabled limit 1;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  select * into v_res from public.hotel_reservations r
   where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
     and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
   for update;
  if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
  if v_res.status <> 'confirmed' or v_res.check_in_date <= current_date then
    raise exception 'booking_not_modifiable' using errcode='P0001';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_res.hotel_id::text || ':' || v_res.room_type_id::text,0)
  );
  if exists (
    select 1 from public.hotel_reservations r
     where r.hotel_id=v_res.hotel_id and r.room_id=v_res.room_id
       and r.id<>v_res.id and r.status in ('pending','confirmed','checked_in')
       and daterange(r.check_in_date,r.check_out_date,'[)')
           && daterange(p_check_in,p_check_out,'[)')
  ) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  update public.hotel_reservations set check_in_date=p_check_in,check_out_date=p_check_out,
    total_amount=nightly_rate*(p_check_out-p_check_in),updated_at=now()
   where id=v_res.id;
  return jsonb_build_object('booking_reference',v_res.reservation_number,
    'status','confirmed','check_in',p_check_in,'check_out',p_check_out);
end;
$portal_modify$;

revoke all on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) from public,authenticated;
revoke all on function public.hotel_guest_portal_lookup(text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_cancel(text,text,text,text) from public,authenticated;
revoke all on function public.hotel_guest_portal_modify(text,text,text,date,date) from public,authenticated;
grant execute on function public.hotel_guest_portal_catalogue(text,date,date,integer,uuid) to anon;
grant execute on function public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid) to anon;
grant execute on function public.hotel_guest_portal_lookup(text,text,text) to anon;
grant execute on function public.hotel_guest_portal_cancel(text,text,text,text) to anon;
grant execute on function public.hotel_guest_portal_modify(text,text,text,date,date) to anon;

commit;
