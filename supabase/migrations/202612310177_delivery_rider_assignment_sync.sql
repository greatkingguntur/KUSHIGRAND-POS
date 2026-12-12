begin;
create or replace function public.sync_delivery_rider_assignment_status()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status is distinct from old.status then
  update public.delivery_rider_assignments set
   status=case new.status when 'picked_up' then 'picked_up' when 'delivered' then 'completed'
    when 'cancelled' then 'cancelled' when 'failed' then 'failed' else status end,
   completed_at=case when new.status in ('delivered','cancelled','failed') then now() else completed_at end
  where restaurant_id=new.restaurant_id and delivery_order_id=new.id
   and status in ('assigned','picked_up');
 end if;
 return new;
end $$;
drop trigger if exists delivery_rider_assignment_status_sync on public.delivery_orders;
create trigger delivery_rider_assignment_status_sync
 after update of status on public.delivery_orders for each row
 execute function public.sync_delivery_rider_assignment_status();
revoke all on function public.sync_delivery_rider_assignment_status() from public,anon,authenticated;
commit;
notify pgrst,'reload schema';