-- PR13: hotel staff, departments, role permissions and property administration.
begin;

create table if not exists public.hotel_departments (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 2 and 80),
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,name)
);

alter table public.hotel_staff_profiles
  add column if not exists department_id uuid,
  add column if not exists employee_code text,
  add column if not exists notes text,
  add column if not exists invited_at timestamptz,
  add column if not exists deactivated_at timestamptz;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname='hotel_staff_profiles_department_fk'
      and conrelid='public.hotel_staff_profiles'::regclass
  ) then
    alter table public.hotel_staff_profiles
      add constraint hotel_staff_profiles_department_fk
      foreign key (hotel_id,department_id)
      references public.hotel_departments(hotel_id,id) on delete restrict;
  end if;
end $$;

alter table public.hotel_roles
  add column if not exists role_key text,
  add column if not exists is_active boolean not null default true,
  add column if not exists updated_at timestamptz not null default now();

create unique index if not exists hotel_roles_hotel_role_key_uq
  on public.hotel_roles(hotel_id,role_key) where role_key is not null;

insert into public.hotel_permissions(permission_key,module,description) values
 ('hotel.staff.read','staff','View hotel staff directory'),
 ('hotel.staff.manage','staff','Create, edit, activate and deactivate hotel staff'),
 ('hotel.departments.manage','staff','Manage hotel departments'),
 ('hotel.roles.manage','staff','Create hotel roles and configure permissions'),
 ('hotel.frontdesk.access','front_desk','Access front desk operations'),
 ('hotel.frontdesk.checkin','front_desk','Check guests in and out'),
 ('hotel.housekeeping.access','housekeeping','Access housekeeping operations'),
 ('hotel.housekeeping.assign','housekeeping','Assign and manage housekeeping tasks'),
 ('hotel.finance.access','finance','Access hotel finance workspaces'),
 ('hotel.finance.transactions','finance','Record and manage hotel financial transactions'),
 ('hotel.reports.read','reports','View hotel operational reports'),
 ('hotel.profile.manage','settings','Manage hotel property profile and settings'),
 ('hotel.operations.configure','settings','Configure hotel operational rules')
on conflict(permission_key) do update
set module=excluded.module, description=excluded.description;

create or replace function public.has_hotel_permission(
  p_hotel_id uuid,
  p_permission_key text
) returns boolean
language sql stable security definer set search_path=''
as $$
  select exists (
    select 1
      from public.hotel_properties hp
      join public.restaurant_memberships rm
        on rm.restaurant_id=hp.restaurant_id
       and rm.user_id=(select auth.uid())
       and rm.status='active'
     where hp.id=p_hotel_id
       and (
         lower(rm.role) in ('owner','manager')
         or exists (
           select 1
             from public.hotel_staff_profiles sp
             join public.hotel_staff_role_assignments sra
               on sra.hotel_id=sp.hotel_id and sra.staff_id=sp.id
             join public.hotel_role_permissions hrp
               on hrp.hotel_id=sra.hotel_id and hrp.role_id=sra.role_id
             join public.hotel_permissions perm on perm.id=hrp.permission_id
             join public.hotel_roles r on r.hotel_id=sra.hotel_id and r.id=sra.role_id
            where sp.hotel_id=hp.id
              and sp.user_id=(select auth.uid())
              and sp.employment_status='active'
              and r.is_active
              and perm.permission_key=p_permission_key
         )
       )
  );
$$;

revoke all on function public.has_hotel_permission(uuid,text) from public,anon;
grant execute on function public.has_hotel_permission(uuid,text) to authenticated;

create or replace function public.seed_hotel_admin_roles()
returns trigger language plpgsql security definer set search_path=''
as $$
declare
  v_role_id uuid;
begin
  insert into public.hotel_roles(hotel_id,name,role_key,description,is_system)
  values
   (new.id,'Manager','manager','Hotel-wide operational management',true),
   (new.id,'Front Desk','front_desk','Reception, reservations and guest arrivals',true),
   (new.id,'Housekeeping','housekeeping','Room cleaning and housekeeping operations',true),
   (new.id,'Finance','finance','Hotel finance and folio operations',true)
  on conflict(hotel_id,name) do update set role_key=excluded.role_key,is_system=true,is_active=true;

  for v_role_id in select id from public.hotel_roles where hotel_id=new.id and role_key in ('manager','front_desk','housekeeping','finance')
  loop
    insert into public.hotel_role_permissions(hotel_id,role_id,permission_id)
    select new.id,v_role_id,p.id
      from public.hotel_permissions p
     where p.permission_key = any (
       case (select r.role_key from public.hotel_roles r where r.id=v_role_id)
         when 'manager' then array[
           'hotel.dashboard.view','hotel.staff.read','hotel.staff.manage',
           'hotel.departments.manage','hotel.roles.manage','hotel.profile.manage',
           'hotel.frontdesk.access','hotel.frontdesk.checkin','hotel.housekeeping.access','hotel.housekeeping.assign',
           'hotel.finance.access','hotel.finance.transactions','hotel.reports.read','hotel.operations.configure'
         ]::text[]
         when 'front_desk' then array[
           'hotel.dashboard.view','hotel.frontdesk.access','hotel.frontdesk.checkin',
           'hotel.reports.read'
         ]::text[]
         when 'housekeeping' then array[
           'hotel.dashboard.view','hotel.housekeeping.access','hotel.housekeeping.assign'
         ]::text[]
         else array[
           'hotel.dashboard.view','hotel.finance.access','hotel.finance.transactions',
           'hotel.reports.read'
         ]::text[]
       end
     )
    on conflict do nothing;
  end loop;
  return new;
end;
$$;

drop trigger if exists hotel_seed_admin_roles on public.hotel_properties;
create trigger hotel_seed_admin_roles
after insert on public.hotel_properties
for each row execute function public.seed_hotel_admin_roles();

create or replace function public.seed_hotel_admin_roles_for_existing(p_hotel_id uuid)
returns void language plpgsql security definer set search_path=''
as $$
declare r record;
begin
  insert into public.hotel_roles(hotel_id,name,role_key,description,is_system)
  values
   (p_hotel_id,'Manager','manager','Hotel-wide operational management',true),
   (p_hotel_id,'Front Desk','front_desk','Reception, reservations and guest arrivals',true),
   (p_hotel_id,'Housekeeping','housekeeping','Room cleaning and housekeeping operations',true),
   (p_hotel_id,'Finance','finance','Hotel finance and folio operations',true)
  on conflict(hotel_id,name) do update set role_key=excluded.role_key,is_system=true,is_active=true;
  for r in select id,role_key from public.hotel_roles
    where hotel_id=p_hotel_id and role_key in ('manager','front_desk','housekeeping','finance')
  loop
    insert into public.hotel_role_permissions(hotel_id,role_id,permission_id)
    select p_hotel_id,r.id,p.id from public.hotel_permissions p
    where p.permission_key=any(
      case r.role_key
       when 'manager' then array['hotel.dashboard.view','hotel.staff.read','hotel.staff.manage','hotel.departments.manage','hotel.roles.manage','hotel.profile.manage','hotel.frontdesk.access','hotel.frontdesk.checkin','hotel.housekeeping.access','hotel.housekeeping.assign','hotel.finance.access','hotel.reports.read','hotel.operations.configure']::text[]
       when 'front_desk' then array['hotel.dashboard.view','hotel.frontdesk.access','hotel.frontdesk.checkin','hotel.reports.read']::text[]
       when 'housekeeping' then array['hotel.dashboard.view','hotel.housekeeping.access','hotel.housekeeping.assign']::text[]
       else array['hotel.dashboard.view','hotel.finance.access','hotel.finance.transactions','hotel.reports.read']::text[]
      end
    ) on conflict do nothing;
  end loop;
end;
$$;

-- Existing properties receive the same built-in roles and permission profiles.
do $$
declare hp record;
begin
  for hp in select id from public.hotel_properties loop
    perform public.seed_hotel_admin_roles_for_existing(hp.id);
  end loop;
end $$;



-- Function is defined before its use in the backfill block above.

alter table public.hotel_departments enable row level security;
revoke all on public.hotel_departments from anon;
grant select,insert,update,delete on public.hotel_departments to authenticated;
drop policy if exists hotel_departments_member_read on public.hotel_departments;
create policy hotel_departments_member_read on public.hotel_departments
 for select to authenticated using(public.is_hotel_member(hotel_id));
drop policy if exists hotel_departments_manage on public.hotel_departments;
create policy hotel_departments_manage on public.hotel_departments
 for all to authenticated
 using(public.has_hotel_permission(hotel_id,'hotel.departments.manage'))
 with check(public.has_hotel_permission(hotel_id,'hotel.departments.manage'));

-- Replace broad admin writes on staff/role data with explicit permission gates.
do $$
declare t text;
begin
 foreach t in array array['hotel_staff_profiles','hotel_roles','hotel_role_permissions','hotel_staff_role_assignments'] loop
   execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
 end loop;
end $$;

drop policy if exists hotel_staff_profiles_permission_manage on public.hotel_staff_profiles;
create policy hotel_staff_profiles_permission_manage on public.hotel_staff_profiles
 for all to authenticated
 using(public.has_hotel_permission(hotel_id,'hotel.staff.manage'))
 with check(public.has_hotel_permission(hotel_id,'hotel.staff.manage'));

drop policy if exists hotel_roles_permission_manage on public.hotel_roles;
create policy hotel_roles_permission_manage on public.hotel_roles
 for all to authenticated
 using(public.has_hotel_permission(hotel_id,'hotel.roles.manage'))
 with check(public.has_hotel_permission(hotel_id,'hotel.roles.manage'));

drop policy if exists hotel_role_permissions_permission_manage on public.hotel_role_permissions;
create policy hotel_role_permissions_permission_manage on public.hotel_role_permissions
 for all to authenticated
 using(public.has_hotel_permission(hotel_id,'hotel.roles.manage'))
 with check(public.has_hotel_permission(hotel_id,'hotel.roles.manage'));

drop policy if exists hotel_staff_role_assignments_permission_manage on public.hotel_staff_role_assignments;
create policy hotel_staff_role_assignments_permission_manage on public.hotel_staff_role_assignments
 for all to authenticated
 using(public.has_hotel_permission(hotel_id,'hotel.staff.manage'))
 with check(public.has_hotel_permission(hotel_id,'hotel.staff.manage'));

drop policy if exists hotel_properties_admin_update on public.hotel_properties;
create policy hotel_properties_admin_update on public.hotel_properties
 for update to authenticated
 using(public.has_hotel_permission(id,'hotel.profile.manage'))
 with check(public.has_hotel_permission(id,'hotel.profile.manage'));

create index if not exists hotel_departments_active_idx
 on public.hotel_departments(hotel_id,is_active,name);
create index if not exists hotel_staff_department_idx
 on public.hotel_staff_profiles(hotel_id,department_id,employment_status);

commit;
