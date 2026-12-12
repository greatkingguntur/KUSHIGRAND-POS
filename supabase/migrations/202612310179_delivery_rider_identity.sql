-- Link rider identities to authenticated rider accounts for scoped location writes.
alter table public.delivery_riders add column if not exists auth_user_id uuid references auth.users(id) on delete set null;
create unique index if not exists delivery_rider_auth_user_unique
 on public.delivery_riders(restaurant_id,auth_user_id) where auth_user_id is not null;
