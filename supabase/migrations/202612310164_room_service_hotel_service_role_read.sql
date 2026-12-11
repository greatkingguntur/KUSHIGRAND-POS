-- Room Service reads Hotel Management records through a service-role client
-- after authenticating the caller and validating restaurant membership.
-- BYPASSRLS does not bypass PostgreSQL table privileges.
begin;
grant select on table
  public.hotel_properties,
  public.hotel_reservations,
  public.hotel_rooms,
  public.hotel_guests,
  public.hotel_guest_folios,
  public.hotel_guest_folio_charges,
  public.hotel_guest_folio_payments,
  public.hotel_guest_folio_food_charges
to service_role;
commit;
