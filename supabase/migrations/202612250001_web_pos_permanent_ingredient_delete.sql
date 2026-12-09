-- Permanently remove a Web POS ingredient and its dependent records.
-- This intentionally erases stock movement history and recipe links for the selected ingredient.
begin;

create or replace function public.web_pos_delete_ingredient(
 p_restaurant_id uuid,
 p_ingredient_id uuid
) returns void
language plpgsql
security invoker
set search_path=public,pg_temp
as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only restaurant owners and managers can permanently delete ingredients.';
 end if;

 -- Delete dependants first because their foreign keys preserve referential integrity.
 delete from public.web_pos_recipe_components
  where restaurant_id=p_restaurant_id and ingredient_id=p_ingredient_id;

 delete from public.web_pos_stock_movements
  where restaurant_id=p_restaurant_id and ingredient_id=p_ingredient_id;

 delete from public.web_pos_ingredients
  where restaurant_id=p_restaurant_id and id=p_ingredient_id;

 if not found then
  raise exception 'Ingredient was not found for this restaurant.';
 end if;
end;
$$;

revoke all on function public.web_pos_delete_ingredient(uuid,uuid) from public,anon;
grant execute on function public.web_pos_delete_ingredient(uuid,uuid) to authenticated;

commit;
