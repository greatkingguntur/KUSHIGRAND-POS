begin;
create table if not exists public.web_pos_hall_booking_events (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, booking_id uuid not null,
 event_type text not null check(event_type in ('created','updated','confirmed','cancelled','completed')),
 changed_by uuid references auth.users(id) on delete set null,
 change_details jsonb not null default '{}'::jsonb check(jsonb_typeof(change_details)='object'),
 created_at timestamptz not null default now(),
 constraint web_pos_hall_booking_events_booking_same_tenant_fk foreign key(restaurant_id,booking_id) references public.web_pos_hall_bookings(restaurant_id,id) on delete restrict
);
create index if not exists web_pos_hall_booking_events_tenant_booking_idx on public.web_pos_hall_booking_events(restaurant_id,booking_id,created_at desc);
alter table public.web_pos_hall_booking_events enable row level security;
revoke all on public.web_pos_hall_booking_events from anon,authenticated;
grant select,insert on public.web_pos_hall_booking_events to service_role;
create or replace function public.web_pos_audit_hall_booking() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare kind text; details jsonb;
begin
 if tg_op='INSERT' then kind:='created';details:=jsonb_build_object('hall_id',new.hall_id,'starts_at',new.starts_at,'ends_at',new.ends_at,'expected_guests',new.expected_guests,'status',new.status);
 else
  kind:=case when old.status is distinct from new.status then new.status else 'updated' end;
  if kind not in ('confirmed','cancelled','completed') then kind:='updated';end if;
  details:=jsonb_build_object('hall_id_before',old.hall_id,'hall_id_after',new.hall_id,'starts_at_before',old.starts_at,'starts_at_after',new.starts_at,'ends_at_before',old.ends_at,'ends_at_after',new.ends_at,'expected_guests_before',old.expected_guests,'expected_guests_after',new.expected_guests,'status_before',old.status,'status_after',new.status);
 end if;
 insert into public.web_pos_hall_booking_events(restaurant_id,booking_id,event_type,changed_by,change_details)
 values(new.restaurant_id,new.id,kind,coalesce(new.updated_by,new.created_by),details);
 return new;
end $$;
drop trigger if exists web_pos_hall_booking_audit on public.web_pos_hall_bookings;
create trigger web_pos_hall_booking_audit after insert or update on public.web_pos_hall_bookings for each row execute function public.web_pos_audit_hall_booking();
commit;