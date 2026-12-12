-- PR3 follow-up: allow the guarded checkout review RPC to update its request row.
begin;
drop policy if exists hotel_guest_checkout_staff_update on public.hotel_guest_checkout_requests;
create policy hotel_guest_checkout_staff_update on public.hotel_guest_checkout_requests
 for update to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));
grant update on public.hotel_guest_checkout_requests to authenticated;
commit;
