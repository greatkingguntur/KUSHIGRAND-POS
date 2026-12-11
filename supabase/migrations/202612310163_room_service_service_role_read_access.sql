-- Room Service uses a service-role client only after validating the caller's
-- authenticated restaurant membership. BYPASSRLS does not bypass SQL table
-- privileges; grant read-only access to every table queried by that function.
begin;
grant select on table
  public.restaurant_memberships,
  public.hospitality_guest_stays,
  public.hospitality_rooms,
  public.hospitality_guests,
  public.menu_items,
  public.menu_item_options,
  public.restaurant_orders,
  public.restaurant_order_items,
  public.kitchen_tickets,
  public.hospitality_guest_folios,
  public.hospitality_folio_charges
to service_role;
commit;
