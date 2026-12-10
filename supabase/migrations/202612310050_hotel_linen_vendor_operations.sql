-- PR4E: linen stock, vendor directory and outsourced processing batches.
begin;
create table if not exists public.hotel_linen_items(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 item_code text not null, item_name text not null,
 category text not null default 'linen',
 unit_name text not null default 'piece',
 on_hand numeric(12,2) not null default 0 check(on_hand>=0),
 reorder_level numeric(12,2) not null default 0 check(reorder_level>=0),
 is_active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(hotel_id,id), unique(hotel_id,item_code)
);
create table if not exists public.hotel_linen_stock_movements(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 linen_item_id uuid not null,
 movement_type text not null check(movement_type in ('opening','purchase','issue','return','adjustment','write_off')),
 quantity numeric(12,2) not null check(quantity>0),
 reference_note text, actor_user_id uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(hotel_id,linen_item_id) references public.hotel_linen_items(hotel_id,id) on delete restrict
);
create table if not exists public.hotel_laundry_vendors(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 vendor_name text not null, contact_name text, phone text, email text,
 address text, tax_registration_number text, notes text,
 is_active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(hotel_id,id)
);
create table if not exists public.hotel_laundry_vendor_batches(
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 vendor_id uuid not null, batch_number text not null,
 status text not null default 'sent' check(status in ('sent','in_progress','returned','reconciled','cancelled')),
 sent_at timestamptz not null default now(), expected_return_at timestamptz, returned_at timestamptz,
 notes text, created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 unique(hotel_id,id), unique(hotel_id,batch_number),
 foreign key(hotel_id,vendor_id) references public.hotel_laundry_vendors(hotel_id,id) on delete restrict
);
create index if not exists hotel_linen_low_stock_idx on public.hotel_linen_items(hotel_id,is_active,on_hand,reorder_level);
create index if not exists hotel_laundry_vendor_batch_queue_idx on public.hotel_laundry_vendor_batches(hotel_id,status,sent_at desc);
do $$ declare t text; begin
 foreach t in array array['hotel_linen_items','hotel_linen_stock_movements','hotel_laundry_vendors','hotel_laundry_vendor_batches'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon',t);
  execute format('grant select,insert,update,delete on public.%I to authenticated',t);
  -- Production may contain policies from a partially applied earlier attempt.
  execute format('drop policy if exists %I on public.%I',t||'_member_read',t);
  execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.is_hotel_member(hotel_id))',t||'_member_read',t);
  execute format('create policy %I on public.%I for all to authenticated using (public.has_hotel_admin_access(hotel_id)) with check (public.has_hotel_admin_access(hotel_id))',t||'_admin_manage',t);
 end loop;
end $$;
commit;