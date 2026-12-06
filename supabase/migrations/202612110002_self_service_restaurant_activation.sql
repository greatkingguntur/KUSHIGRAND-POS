-- Funtastik POS is self-service: restaurant owners do not require manual platform approval.
-- Keep subscription entitlements and platform suspension controls intact.
begin;

-- Existing restaurants waiting only for manual approval become active.
update public.restaurants
   set status = 'active',
       updated_at = now()
 where status = 'pending';

-- New restaurants created through create_restaurant are active immediately.
alter table public.restaurants
  alter column status set default 'active';

-- Remove the obsolete pending state so no new manual-approval queue can be created.
alter table public.restaurants
  drop constraint if exists restaurants_status_check;

alter table public.restaurants
  add constraint restaurants_status_check
  check (status in ('active', 'suspended', 'closed'));

commit;
