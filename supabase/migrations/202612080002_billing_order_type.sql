-- Persist the order type selected in Billing POS.
begin;
alter table public.restaurant_orders
  add column if not exists order_type text not null default 'dine_in';
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname='restaurant_orders_order_type_check'
      and conrelid='public.restaurant_orders'::regclass
  ) then
    alter table public.restaurant_orders
      add constraint restaurant_orders_order_type_check
      check (order_type in ('dine_in','delivery','takeaway'));
  end if;
end $$;
commit;

-- Make the new order_type column visible to PostgREST immediately.
notify pgrst, 'reload schema';
