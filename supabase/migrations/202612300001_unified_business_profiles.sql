begin;

-- A single authenticated owner can manage multiple independent business profiles.
-- Existing tenants remain Restaurants until an owner explicitly classifies them.
alter table public.restaurants
  add column if not exists business_type text not null default 'restaurant';

alter table public.restaurants
  drop constraint if exists restaurants_business_type_check;
alter table public.restaurants
  add constraint restaurants_business_type_check
  check (business_type in ('restaurant','hotel'));

create index if not exists restaurants_business_type_status_idx
  on public.restaurants (business_type,status);

comment on column public.restaurants.business_type is
  'Business profile category. Restaurant and Hotel profiles share account membership/authentication but retain separate operational records.';

create or replace function public.set_business_profile_type(
  p_restaurant_id uuid,
  p_business_type text
) returns boolean
language plpgsql
security definer
set search_path=public,pg_temp
as $$
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if p_business_type not in ('restaurant','hotel') then
    raise exception 'invalid_business_type' using errcode='22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner']) then
    raise exception 'owner_required' using errcode='42501';
  end if;
  update public.restaurants
    set business_type=p_business_type,updated_at=now()
    where id=p_restaurant_id and status='active';
  if not found then
    raise exception 'active_business_profile_not_found' using errcode='P0002';
  end if;
  return true;
end;
$$;

revoke all on function public.set_business_profile_type(uuid,text) from public,anon;
grant execute on function public.set_business_profile_type(uuid,text) to authenticated;

commit;
notify pgrst,'reload schema';
