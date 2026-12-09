-- More-tab RLS and recipe tenant-integrity fixes. Migration version follows hotel reservations.
begin;

drop policy if exists web_pos_staff_manage on public.web_pos_staff;
drop policy if exists web_pos_staff_insert on public.web_pos_staff;
drop policy if exists web_pos_staff_update on public.web_pos_staff;
drop policy if exists web_pos_staff_delete on public.web_pos_staff;
create policy web_pos_staff_insert on public.web_pos_staff for insert to authenticated
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create policy web_pos_staff_update on public.web_pos_staff for update to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy web_pos_staff_delete on public.web_pos_staff for delete to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

drop policy if exists web_pos_shifts_manage on public.web_pos_shifts;
drop policy if exists web_pos_shifts_insert on public.web_pos_shifts;
drop policy if exists web_pos_shifts_update on public.web_pos_shifts;
drop policy if exists web_pos_shifts_delete on public.web_pos_shifts;
create policy web_pos_shifts_insert on public.web_pos_shifts for insert to authenticated
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create policy web_pos_shifts_update on public.web_pos_shifts for update to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy web_pos_shifts_delete on public.web_pos_shifts for delete to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

drop policy if exists web_pos_assignments_manage on public.web_pos_shift_assignments;
drop policy if exists web_pos_assignments_insert on public.web_pos_shift_assignments;
drop policy if exists web_pos_assignments_update on public.web_pos_shift_assignments;
drop policy if exists web_pos_assignments_delete on public.web_pos_shift_assignments;
create policy web_pos_assignments_insert on public.web_pos_shift_assignments for insert to authenticated
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create policy web_pos_assignments_update on public.web_pos_shift_assignments for update to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy web_pos_assignments_delete on public.web_pos_shift_assignments for delete to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

drop policy if exists web_pos_qr_tokens_manage on public.web_pos_qr_table_tokens;
drop policy if exists web_pos_qr_tokens_insert on public.web_pos_qr_table_tokens;
drop policy if exists web_pos_qr_tokens_update on public.web_pos_qr_table_tokens;
create policy web_pos_qr_tokens_insert on public.web_pos_qr_table_tokens for insert to authenticated
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create policy web_pos_qr_tokens_update on public.web_pos_qr_table_tokens for update to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));

grant delete on public.web_pos_ai_insights to authenticated;
drop policy if exists web_pos_ai_insights_delete on public.web_pos_ai_insights;
create policy web_pos_ai_insights_delete on public.web_pos_ai_insights for delete to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

alter table public.web_pos_recipe_components
 drop constraint if exists web_pos_recipe_components_menu_item_id_fkey;
alter table public.web_pos_recipe_components
 drop constraint if exists web_pos_recipe_components_menu_restaurant_fk;
alter table public.web_pos_recipe_components
 add constraint web_pos_recipe_components_menu_restaurant_fk
 foreign key (restaurant_id,menu_item_id)
 references public.menu_items(restaurant_id,id) on delete cascade;
create index if not exists web_pos_recipe_components_menu_tenant_idx
 on public.web_pos_recipe_components(restaurant_id,menu_item_id);

commit;
