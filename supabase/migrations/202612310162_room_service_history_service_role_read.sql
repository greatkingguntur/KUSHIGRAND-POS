-- Room Service history uses the service-role Edge Function client after
-- authenticating and validating restaurant membership. BYPASSRLS does not
-- bypass PostgreSQL table privileges, so grant the minimum read access needed
-- by the history query and its related display queries.
begin;
grant select on table
  public.restaurant_orders,
  public.restaurant_order_items,
  public.kitchen_tickets
to service_role;
commit;
