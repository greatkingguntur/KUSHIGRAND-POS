-- HCM-PR5: serialize room-type inventory decisions, prevent room overlap and
-- provide durable outbound availability delivery plus administrator reconciliation.
begin;

create table if not exists public.hotel_channel_availability_jobs (
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 connection_id uuid not null,
 room_type_id uuid not null,
 stay_date date not null,
 operation text not null default 'availability_push' check(operation='availability_push'),
 status text not null default 'queued' check(status in ('queued','processing','succeeded','retry','dead_letter')),
 attempts integer not null default 0 check(attempts between 0 and 1000),
 next_attempt_at timestamptz not null default now(),
 last_error text,
 payload jsonb not null default '{}'::jsonb check(jsonb_typeof(payload)='object'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade,
 foreign key(hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete cascade,
 unique(connection_id,room_type_id,stay_date)
);

create table if not exists public.hotel_inventory_conflicts (
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 room_type_id uuid not null,
 stay_date date not null,
 conflict_type text not null check(conflict_type in ('oversell','room_overlap','channel_drift')),
 reserved_units integer not null default 0,
 capacity_units integer not null default 0,
 details jsonb not null default '{}'::jsonb check(jsonb_typeof(details)='object'),
 status text not null default 'open' check(status in ('open','investigating','resolved','dismissed')),
 detected_at timestamptz not null default now(),
 resolved_at timestamptz,
 resolved_by uuid references auth.users(id) on delete set null,
 foreign key(hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete cascade
);

create index if not exists hotel_channel_availability_jobs_due_idx
 on public.hotel_channel_availability_jobs(status,next_attempt_at) where status in ('queued','retry');
create index if not exists hotel_inventory_conflicts_open_idx
 on public.hotel_inventory_conflicts(hotel_id,status,stay_date desc);
create unique index if not exists hotel_inventory_conflicts_open_unique_idx
 on public.hotel_inventory_conflicts(hotel_id,room_type_id,stay_date,conflict_type)
 where status in ('open','investigating');

alter table public.hotel_channel_availability_jobs enable row level security;
alter table public.hotel_inventory_conflicts enable row level security;
revoke all on public.hotel_channel_availability_jobs,public.hotel_inventory_conflicts from anon,authenticated;
grant all on public.hotel_channel_availability_jobs to service_role;
grant select on public.hotel_inventory_conflicts to authenticated;
grant all on public.hotel_inventory_conflicts to service_role;
drop policy if exists hotel_inventory_conflicts_admin_read on public.hotel_inventory_conflicts;
create policy hotel_inventory_conflicts_admin_read on public.hotel_inventory_conflicts
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));

-- Lock every night in a stable order before evaluating room-type capacity.
-- The lock key is tenant + room type + date, so independent room types can book concurrently.
create or replace function public.hotel_lock_and_check_room_type_inventory()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare d date; v_capacity integer; v_reserved integer; v_other integer;
begin
 if new.status not in ('pending','confirmed','checked_in') then return new; end if;
 if new.check_out_date<=new.check_in_date then raise exception 'Check-out must be after check-in' using errcode='22023'; end if;
 for d in select generate_series(new.check_in_date,new.check_out_date-1,interval '1 day')::date order by 1 loop
  perform pg_advisory_xact_lock(hashtextextended(new.hotel_id::text||':'||new.room_type_id::text||':'||d::text,0));
  select count(*)::integer into v_capacity from public.hotel_rooms
   where hotel_id=new.hotel_id and room_type_id=new.room_type_id and is_active
     and operational_status not in ('maintenance','blocked');
  select coalesce(sum(rooms_count),0)::integer into v_other from public.hotel_reservations
   where hotel_id=new.hotel_id and room_type_id=new.room_type_id and id is distinct from new.id
     and status in ('pending','confirmed','checked_in')
     and check_in_date<=d and check_out_date>d;
  v_reserved:=v_other+new.rooms_count;
  if v_reserved>v_capacity then
   raise exception 'Inventory conflict: % room(s) requested but only % room(s) are sellable for %',new.rooms_count,greatest(v_capacity-v_other,0),d using errcode='23514';
  end if;
 end loop;
 return new;
end;
$function$;

drop trigger if exists hotel_reservation_inventory_capacity_guard on public.hotel_reservations;
create trigger hotel_reservation_inventory_capacity_guard
 before insert or update of hotel_id,room_type_id,check_in_date,check_out_date,rooms_count,status
 on public.hotel_reservations for each row execute function public.hotel_lock_and_check_room_type_inventory();

-- Each reservation mutation creates idempotent per-channel/per-night availability work.
create or replace function public.hotel_enqueue_channel_availability()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare d date; v_hotel uuid; v_type uuid; v_start date; v_end date;
begin
 v_hotel:=new.hotel_id; v_type:=new.room_type_id; v_start:=new.check_in_date; v_end:=new.check_out_date;
 if tg_op='UPDATE' and old.status in ('pending','confirmed','checked_in') then
  for d in select generate_series(old.check_in_date,old.check_out_date-1,interval '1 day')::date loop
   insert into public.hotel_channel_availability_jobs(hotel_id,connection_id,room_type_id,stay_date,payload)
   select old.hotel_id,m.connection_id,old.room_type_id,d,jsonb_build_object('reason','reservation_changed')
   from public.hotel_channel_room_mappings m where m.hotel_id=old.hotel_id and m.room_type_id=old.room_type_id
   on conflict(connection_id,room_type_id,stay_date) do update set status='queued',next_attempt_at=now(),last_error=null,updated_at=now();
  end loop;
 end if;
 if new.status in ('pending','confirmed','checked_in') then
  for d in select generate_series(v_start,v_end-1,interval '1 day')::date loop
   insert into public.hotel_channel_availability_jobs(hotel_id,connection_id,room_type_id,stay_date,payload)
   select v_hotel,m.connection_id,v_type,d,jsonb_build_object('reason','reservation_changed')
   from public.hotel_channel_room_mappings m where m.hotel_id=v_hotel and m.room_type_id=v_type
   on conflict(connection_id,room_type_id,stay_date) do update set status='queued',next_attempt_at=now(),last_error=null,updated_at=now();
  end loop;
 end if;
 return new;
end;
$function$;

drop trigger if exists hotel_reservation_channel_availability_enqueue on public.hotel_reservations;
create trigger hotel_reservation_channel_availability_enqueue
 after insert or update of status,check_in_date,check_out_date,rooms_count,room_type_id
 on public.hotel_reservations for each row execute function public.hotel_enqueue_channel_availability();

create or replace function public.hotel_claim_channel_availability_jobs(p_limit integer default 50)
returns setof public.hotel_channel_availability_jobs
language plpgsql security definer set search_path=''
as $function$
begin
 return query
 with picked as (
  select id from public.hotel_channel_availability_jobs
   where status in ('queued','retry') and next_attempt_at<=now()
   order by next_attempt_at,created_at for update skip locked limit greatest(1,least(p_limit,200))
 ), claimed as (
  update public.hotel_channel_availability_jobs j set status='processing',attempts=j.attempts+1,updated_at=now()
   from picked where j.id=picked.id returning j.*
 ) select * from claimed;
end;
$function$;

create or replace function public.hotel_finish_channel_availability_job(p_job_id uuid,p_success boolean,p_error text default null)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare j public.hotel_channel_availability_jobs%rowtype;
begin
 update public.hotel_channel_availability_jobs set
  status=case when p_success then 'succeeded' when attempts>=8 then 'dead_letter' else 'retry' end,
  last_error=case when p_success then null else left(coalesce(p_error,'Outbound availability update failed'),1000) end,
  next_attempt_at=case when p_success then next_attempt_at else now()+make_interval(secs=>least(21600,30*(2^least(attempts,9))::integer)) end,
  updated_at=now()
 where id=p_job_id returning * into j;
 if not found then raise exception 'Availability job not found' using errcode='P0002'; end if;
 return jsonb_build_object('id',j.id,'status',j.status,'attempts',j.attempts,'next_attempt_at',j.next_attempt_at);
end;
$function$;

create or replace function public.hotel_reconcile_inventory(p_hotel_id uuid,p_start_date date default current_date,p_days integer default 90)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare d date; t record; v_capacity integer; v_reserved integer; v_count integer:=0;
begin
 if p_hotel_id is null or p_days<1 or p_days>366 then raise exception 'Invalid reconciliation range' using errcode='22023'; end if;
 for t in select id from public.hotel_room_types where hotel_id=p_hotel_id loop
  for d in select generate_series(p_start_date,p_start_date+(p_days-1),interval '1 day')::date loop
   perform pg_advisory_xact_lock(hashtextextended(p_hotel_id::text||':'||t.id::text||':'||d::text,0));
   select count(*)::integer into v_capacity from public.hotel_rooms
    where hotel_id=p_hotel_id and room_type_id=t.id and is_active
      and operational_status not in ('maintenance','blocked');
   select coalesce(sum(rooms_count),0)::integer into v_reserved from public.hotel_reservations
    where hotel_id=p_hotel_id and room_type_id=t.id and status in ('pending','confirmed','checked_in')
      and check_in_date<=d and check_out_date>d;
   if v_reserved>v_capacity then
    insert into public.hotel_inventory_conflicts(hotel_id,room_type_id,stay_date,conflict_type,reserved_units,capacity_units,details)
    values(p_hotel_id,t.id,d,'oversell',v_reserved,v_capacity,jsonb_build_object('oversold_by',v_reserved-v_capacity))
    on conflict do nothing;
    v_count:=v_count+1;
   end if;
  end loop;
 end loop;
 update public.hotel_inventory_conflicts c set status='resolved',resolved_at=now()
 where c.hotel_id=p_hotel_id and c.status in ('open','investigating')
  and not exists(select 1 from public.hotel_reservations r where r.hotel_id=c.hotel_id and r.room_type_id=c.room_type_id
   and r.status in ('pending','confirmed','checked_in') and r.check_in_date<=c.stay_date and r.check_out_date>c.stay_date
   group by r.hotel_id,r.room_type_id having sum(r.rooms_count)>
    (select count(*) from public.hotel_rooms rm where rm.hotel_id=c.hotel_id and rm.room_type_id=c.room_type_id
      and rm.is_active and rm.operational_status not in ('maintenance','blocked')));
 return jsonb_build_object('hotel_id',p_hotel_id,'days_checked',p_days,'open_conflicts_detected',v_count);
end;
$function$;

revoke all on function public.hotel_lock_and_check_room_type_inventory() from public,anon,authenticated;
revoke all on function public.hotel_enqueue_channel_availability() from public,anon,authenticated;
revoke all on function public.hotel_claim_channel_availability_jobs(integer) from public,anon,authenticated;
revoke all on function public.hotel_finish_channel_availability_job(uuid,boolean,text) from public,anon,authenticated;
revoke all on function public.hotel_reconcile_inventory(uuid,date,integer) from public,anon,authenticated;
grant execute on function public.hotel_claim_channel_availability_jobs(integer) to service_role;
grant execute on function public.hotel_finish_channel_availability_job(uuid,boolean,text) to service_role;
grant execute on function public.hotel_reconcile_inventory(uuid,date,integer) to service_role;

commit;
notify pgrst,'reload schema';
