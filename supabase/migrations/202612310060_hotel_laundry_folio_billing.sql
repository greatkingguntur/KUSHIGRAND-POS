-- PR4F: idempotent guest-folio charge ledger for delivered laundry orders.
begin;
create table if not exists public.hotel_laundry_folio_charges(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 laundry_order_id uuid not null,
 guest_id uuid not null,
 reservation_id uuid not null,
 amount numeric(12,2) not null check(amount>=0),
 currency_code char(3) not null default 'INR',
 posting_status text not null default 'posted' check(posting_status in ('posted','reversed')),
 posted_at timestamptz not null default now(),
 posted_by uuid references auth.users(id) on delete set null,
 notes text,
 created_at timestamptz not null default now(),
 foreign key(hotel_id,laundry_order_id) references public.hotel_laundry_orders(hotel_id,id) on delete restrict,
 foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
 foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete restrict,
 unique(hotel_id,laundry_order_id)
);
alter table public.hotel_laundry_folio_charges enable row level security;
revoke all on public.hotel_laundry_folio_charges from anon;
grant select,insert,update on public.hotel_laundry_folio_charges to authenticated;
drop policy if exists hotel_laundry_folio_member_read on public.hotel_laundry_folio_charges;
drop policy if exists hotel_laundry_folio_admin_manage on public.hotel_laundry_folio_charges;
create policy hotel_laundry_folio_member_read on public.hotel_laundry_folio_charges
 for select to authenticated using(public.is_hotel_member(hotel_id));
create policy hotel_laundry_folio_admin_manage on public.hotel_laundry_folio_charges
 for all to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));
create or replace function public.hotel_post_laundry_to_folio(p_order_id uuid,p_notes text default null)
returns public.hotel_laundry_folio_charges
language plpgsql security definer set search_path=public,pg_temp as $$
declare o public.hotel_laundry_orders; c public.hotel_laundry_folio_charges;
begin
 select * into o from public.hotel_laundry_orders where id=p_order_id for update;
 if not found then raise exception 'Laundry order not found'; end if;
 if not public.has_hotel_admin_access(o.hotel_id) then raise exception 'Hotel administrator access required'; end if;
 if o.status<>'delivered' then raise exception 'Only delivered laundry orders can be posted'; end if;
 if o.guest_id is null or o.reservation_id is null then raise exception 'A guest and reservation are required for folio posting'; end if;
 if o.billing_status in ('posted','paid') then
   select * into c from public.hotel_laundry_folio_charges where hotel_id=o.hotel_id and laundry_order_id=o.id;
   if found then return c; end if;
   raise exception 'Order billing status conflicts with folio ledger';
 end if;
 insert into public.hotel_laundry_folio_charges(hotel_id,laundry_order_id,guest_id,reservation_id,amount,currency_code,posted_by,notes)
 values(o.hotel_id,o.id,o.guest_id,o.reservation_id,o.total_amount,o.currency_code,auth.uid(),p_notes)
 returning * into c;
 update public.hotel_laundry_orders set billing_status='posted',updated_at=now(),updated_by=auth.uid() where id=o.id;
 return c;
end $$;
revoke all on function public.hotel_post_laundry_to_folio(uuid,text) from public,anon;
grant execute on function public.hotel_post_laundry_to_folio(uuid,text) to authenticated;
commit;
