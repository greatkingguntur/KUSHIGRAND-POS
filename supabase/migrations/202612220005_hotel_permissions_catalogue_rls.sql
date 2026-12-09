-- PR1C: keep the global Hotel permission catalogue read-only for signed-in users.
begin;

alter table public.hotel_permissions enable row level security;
revoke all on public.hotel_permissions from anon;
revoke all on public.hotel_permissions from authenticated;
grant select on public.hotel_permissions to authenticated;

drop policy if exists hotel_permissions_authenticated_read on public.hotel_permissions;
create policy hotel_permissions_authenticated_read
  on public.hotel_permissions
  for select
  to authenticated
  using (true);

commit;
