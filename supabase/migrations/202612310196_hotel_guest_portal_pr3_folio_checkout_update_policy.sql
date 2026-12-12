-- PR3: staff-only update permission required by the atomic checkout approval RPC.
begin;
drop policy if exists hotel_guest_folios_admin_update on public.hotel_guest_folios;
create policy hotel_guest_folios_admin_update on public.hotel_guest_folios
 for update to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));
grant update on public.hotel_guest_folios to authenticated;
commit;
