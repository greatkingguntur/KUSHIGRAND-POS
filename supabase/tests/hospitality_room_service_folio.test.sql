-- Structural contract checks for the Room Service / folio migration.
do $$
begin
 if to_regclass('public.hospitality_guest_folios') is null then raise exception 'hospitality_guest_folios missing'; end if;
 if to_regclass('public.hospitality_folio_charges') is null then raise exception 'hospitality_folio_charges missing'; end if;
 if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='restaurant_orders' and column_name='hospitality_stay_id') then raise exception 'room service stay link missing'; end if;
 if to_regprocedure('public.place_hospitality_room_service_order(uuid,uuid,jsonb,text)') is null then raise exception 'room service order RPC missing'; end if;
 if not exists(select 1 from pg_constraint where conname='restaurant_orders_source_check') then raise exception 'order source constraint missing'; end if;
end $$;
