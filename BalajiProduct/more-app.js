(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');
if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let restaurantId="",role="";
function say(msg,bad=false){const e=$("[data-more-message]");e.textContent=msg;e.hidden=!msg;e.dataset.error=bad?"true":"false";}
function milli(v){const n=Math.round(Number(v)*1000);if(!Number.isSafeInteger(n)||n<0||n>1000000000000)throw Error("Enter a valid non-negative quantity.");return n;}
function quantity(v){return (Number(v||0)/1000).toFixed(3).replace(/\.000$/,"");}
function canManage(){return ["owner","manager"].includes(role);}
async function loadProfile(){
 const {data,error}=await client.from("web_pos_restaurant_profiles").select("*").eq("restaurant_id",restaurantId).maybeSingle();
 if(error)throw error;
 const p=data||{};
 $("[name=display_name]").value=p.display_name||root.dataset.restaurantName||"";
 for(const k of ["phone","email","address","business_type","gstin","gst_treatment","tax_mode"])$("[name="+k+"]").value=p[k]||({business_type:"full_service",gst_treatment:"not_registered",tax_mode:"exclusive"}[k]||"");
 const {data:s,error:se}=await client.from("web_pos_settings").select("*").eq("restaurant_id",restaurantId).maybeSingle();
 if(se)throw se;
 const v=s||{};$("[name=receipt_footer]").value=v.receipt_footer||"";$("[name=printer_name]").value=v.printer_name||"";$("[name=receipt_paper_width]").value=v.receipt_paper_width||"80mm";$("[name=auto_print_receipt]").checked=v.auto_print_receipt===true;$("[name=print_receipt_logo]").checked=v.print_receipt_logo!==false;$("[name=timezone]").value=v.timezone||"Asia/Kolkata";$("[name=default_order_type]").value=v.default_order_type||"dine_in";$("[name=require_table_for_dine_in]").checked=v.require_table_for_dine_in!==false;
}
async function loadInventory(){
 const [ir,mr,rr]=await Promise.all([
 client.from("web_pos_ingredients").select("id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli,unit_cost_paise_per_unit,is_active").eq("restaurant_id",restaurantId).eq("is_active",true).order("name"),
 client.from("menu_items").select("id,name").eq("restaurant_id",restaurantId).order("name"),
 client.from("web_pos_recipe_components").select("id,menu_item_id,ingredient_id,quantity_per_menu_unit_milli,menu_items(name),web_pos_ingredients(name,unit_code)").eq("restaurant_id",restaurantId)
 ]);
 for(const r of [ir,mr,rr])if(r.error)throw r.error;
 const ings=ir.data||[],items=mr.data||[];
 $("[data-ingredient-list]").innerHTML=ings.map(x=>'<tr><td>'+esc(x.name)+'</td><td>'+esc(x.unit_code)+'</td><td>'+quantity(x.stock_quantity_milli)+'</td><td>'+quantity(x.low_stock_threshold_milli)+'</td><td>'+(x.stock_quantity_milli<=x.low_stock_threshold_milli?'<strong>Low</strong>':'OK')+'</td><td>'+(x.is_active?'Active':'Inactive')+'</td><td>'+(canManage()?'<button type="button" data-ingredient-edit="'+x.id+'">Edit</button> <button type="button" data-ingredient-delete="'+x.id+'">Delete permanently</button>':'—')+'</td></tr>').join("")||'<tr><td colspan="7">No ingredients yet.</td></tr>';
 const options=rows=>rows.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 $("[name=adjust_ingredient]").innerHTML=options(ings.filter(x=>x.is_active));
 $("[name=recipe_ingredient]").innerHTML=options(ings.filter(x=>x.is_active));
 $("[name=recipe_item]").innerHTML=options(items);
 $("[data-recipe-list]").innerHTML=(rr.data||[]).map(x=>'<tr><td>'+esc(x.menu_items?.name||"Menu item")+'</td><td>'+esc(x.web_pos_ingredients?.name||"Ingredient")+'</td><td>'+quantity(x.quantity_per_menu_unit_milli)+' '+esc(x.web_pos_ingredients?.unit_code||"")+'</td><td>'+(canManage()?'<button type="button" data-recipe-edit="'+x.id+'" data-recipe-qty="'+x.quantity_per_menu_unit_milli+'">Edit</button> <button type="button" data-recipe-delete="'+x.id+'">Delete</button>':'—')+'</td></tr>').join("")||'<tr><td colspan="4">No recipe components configured.</td></tr>';
}
async function saveProfile(e){
 e.preventDefault();if(!canManage())throw Error("Only owners and managers can update the restaurant profile.");
 const f=new FormData(e.currentTarget),name=String(f.get("display_name")).trim(),gstin=String(f.get("gstin")||"").trim().toUpperCase(),treatment=f.get("gst_treatment");
 if(!name)throw Error("Restaurant name is required.");
 if(treatment!=="not_registered"&&treatment!=="exempt"&&!/^[0-9A-Z]{15}$/.test(gstin))throw Error("Enter a valid 15-character GSTIN for the selected GST treatment.");
 const row={restaurant_id:restaurantId,display_name:name,phone:String(f.get("phone")||"").trim()||null,email:String(f.get("email")||"").trim()||null,address:String(f.get("address")||"").trim()||null,business_type:f.get("business_type"),gstin:gstin||null,gst_treatment:treatment,tax_mode:f.get("tax_mode"),updated_by:(await client.auth.getUser()).data.user.id,updated_at:new Date().toISOString()};
 const {error}=await client.from("web_pos_restaurant_profiles").upsert(row,{onConflict:"restaurant_id"});if(error)throw error;say("Restaurant profile saved.");
}
async function saveSettings(e){
 e.preventDefault();if(!canManage())throw Error("Only owners and managers can update POS settings.");
 const f=new FormData(e.currentTarget),user=(await client.auth.getUser()).data.user;
 const row={restaurant_id:restaurantId,receipt_footer:String(f.get("receipt_footer")||"").trim(),printer_name:String(f.get("printer_name")||"").trim(),receipt_paper_width:f.get("receipt_paper_width"),auto_print_receipt:f.get("auto_print_receipt")==="on",print_receipt_logo:f.get("print_receipt_logo")==="on",timezone:f.get("timezone"),default_order_type:f.get("default_order_type"),require_table_for_dine_in:f.get("require_table_for_dine_in")==="on",updated_by:user.id,updated_at:new Date().toISOString()};
 const {error}=await client.from("web_pos_settings").upsert(row,{onConflict:"restaurant_id"});if(error)throw error;say("POS settings saved.");
}
async function addIngredient(e){
 e.preventDefault();if(!canManage())throw Error("Only owners and managers can manage ingredients.");
 const form=e.currentTarget;const f=new FormData(form),opening=milli(f.get("opening_stock")),threshold=milli(f.get("low_stock"));
 const {data,error}=await client.from("web_pos_ingredients").insert({restaurant_id:restaurantId,name:String(f.get("ingredient_name")).trim(),unit_code:f.get("unit_code"),stock_quantity_milli:opening,low_stock_threshold_milli:threshold,unit_cost_paise_per_unit:Math.round(Number(f.get("unit_cost_paise_per_unit"))*100)}).select("id").single();if(error)throw error;
 if(opening){const {error:me}=await client.from("web_pos_stock_movements").insert({restaurant_id:restaurantId,ingredient_id:data.id,movement_type:"opening",quantity_delta_milli:opening,idempotency_key:"opening-"+data.id,reason:"Opening stock"});if(me)throw me;}
 form.reset();say("Ingredient added.");await loadInventory();
}
async function adjustStock(e){
 e.preventDefault();if(!canManage())throw Error("Only owners and managers can adjust stock.");
 const form=e.currentTarget;const f=new FormData(form),delta=Math.round(Number(f.get("stock_delta"))*1000),reason=String(f.get("stock_reason")).trim();
 if(!Number.isSafeInteger(delta)||delta===0||!reason)throw Error("Enter a non-zero stock change and reason.");
 const {data,error}=await client.rpc("web_pos_adjust_ingredient_stock",{p_restaurant_id:restaurantId,p_ingredient_id:f.get("adjust_ingredient"),p_delta_milli:delta,p_reason:reason,p_idempotency_key:crypto.randomUUID()});if(error)throw error;
 say("Stock updated. Balance: "+quantity(data));form.reset();await loadInventory();
}
async function saveRecipe(e){
 e.preventDefault();if(!canManage())throw Error("Only owners and managers can manage recipes.");
 const f=new FormData(e.currentTarget),qty=milli(f.get("recipe_quantity"));if(!qty)throw Error("Recipe quantity must be greater than zero.");
 const {error}=await client.from("web_pos_recipe_components").upsert({restaurant_id:restaurantId,menu_item_id:f.get("recipe_item"),ingredient_id:f.get("recipe_ingredient"),quantity_per_menu_unit_milli:qty},{onConflict:"restaurant_id,menu_item_id,ingredient_id"});if(error)throw error;
 say("Recipe component saved.");await loadInventory();
}

root.addEventListener("click",async e=>{
 try{
  const ie=e.target.closest("[data-ingredient-edit]");
  if(ie){
   if(!canManage())return;
   const {data,error}=await client.from("web_pos_ingredients").select("name,unit_code,low_stock_threshold_milli,unit_cost_paise_per_unit").eq("restaurant_id",restaurantId).eq("id",ie.dataset.ingredientEdit).single();
   if(error)throw error;
   const name=prompt("Ingredient name",data.name);if(name===null)return;
   const unit=prompt("Unit code: g, ml or each",data.unit_code);if(unit===null)return;
   const normalizedUnit=unit.trim().toLowerCase();if(!["g","ml","each"].includes(normalizedUnit))throw Error("Unit must be g, ml or each.");
   const low=prompt("Low-stock threshold ("+normalizedUnit+")",quantity(data.low_stock_threshold_milli));if(low===null)return;
   const cost=prompt("Cost per unit (Rupees)",(Number(data.unit_cost_paise_per_unit||0)/100).toFixed(2));if(cost===null)return;
   const rupees=Number(cost);if(!name.trim())throw Error("Ingredient name is required.");
   if(!Number.isFinite(rupees)||rupees<0||rupees>1000000000)throw Error("Enter a valid non-negative cost in rupees.");
   const {data:updated,error:up}=await client.from("web_pos_ingredients").update({name:name.trim(),unit_code:normalizedUnit,low_stock_threshold_milli:milli(low),unit_cost_paise_per_unit:Math.round(rupees*100)}).eq("restaurant_id",restaurantId).eq("id",ie.dataset.ingredientEdit).select("id").maybeSingle();
   if(up)throw up;if(!updated)throw Error("Ingredient was not updated. Refresh the page and try again.");
   say("Ingredient updated.");await loadInventory();return;
  }
  const idel=e.target.closest("[data-ingredient-delete]");
  if(idel){
   if(!canManage())return;
   const id=idel.dataset.ingredientDelete;
   if(!confirm("Permanently delete this ingredient, its stock movement history, and all recipe links? This cannot be undone."))return;
   const {error}=await client.rpc("web_pos_delete_ingredient",{p_restaurant_id:restaurantId,p_ingredient_id:id});if(error)throw error;
   const {data:remaining,error:checkError}=await client.from("web_pos_ingredients").select("id").eq("restaurant_id",restaurantId).eq("id",id).maybeSingle();
   if(checkError)throw checkError;if(remaining)throw Error("The delete request completed, but this ingredient is still present. Check the deployed database migration and delete function.");
   say("Ingredient permanently deleted. Related stock movements and recipe links were removed.");await loadInventory();return;
  }
  const re=e.target.closest("[data-recipe-edit]");
  if(re){
   if(!canManage())return;
   const qty=prompt("Quantity per menu item",quantity(re.dataset.recipeQty));if(qty===null)return;
   const value=milli(qty);if(!value)throw Error("Recipe quantity must be greater than zero.");
   const {data:updated,error}=await client.from("web_pos_recipe_components").update({quantity_per_menu_unit_milli:value}).eq("restaurant_id",restaurantId).eq("id",re.dataset.recipeEdit).select("id").maybeSingle();
   if(error)throw error;if(!updated)throw Error("Recipe component was not updated. Refresh the page and try again.");
   say("Recipe component updated.");await loadInventory();return;
  }
  const rd=e.target.closest("[data-recipe-delete]");
  if(rd){
   if(!canManage())return;
   const id=rd.dataset.recipeDelete;if(!confirm("Permanently delete this recipe component?"))return;
   const {error}=await client.from("web_pos_recipe_components").delete().eq("restaurant_id",restaurantId).eq("id",id);if(error)throw error;
   const {data:remaining,error:checkError}=await client.from("web_pos_recipe_components").select("id").eq("restaurant_id",restaurantId).eq("id",id).maybeSingle();
   if(checkError)throw checkError;if(remaining)throw Error("The recipe component is still present after deletion. Refresh and try again.");
   say("Recipe component permanently deleted.");await loadInventory();
  }
 }catch(err){say(err.message||"Could not update or delete this record.",true);}
});
function bind(form,fn){$(form).addEventListener("submit",async e=>{try{await fn(e);}catch(err){say(err.message||"Could not save changes.",true);}});}
function formatSubscriptionDate(value){
 if(!value)return "Not recorded";
 const date=new Date(value);
 return Number.isNaN(date.getTime())?"Not recorded":date.toLocaleDateString("en-IN",{day:"2-digit",month:"short",year:"numeric"});
}
async function loadSubscription(){
 const plan=$("[data-subscription-plan]"),status=$("[data-subscription-status]"),days=$("[data-subscription-days]"),activated=$("[data-subscription-activated]"),code=$("[data-subscription-code]"),type=$("[data-subscription-type]"),expiry=$("[data-subscription-expiry]"),note=$("[data-subscription-message]");
 if(!plan)return;
 plan.textContent="Loading…";status.textContent="—";days.textContent="—";activated.textContent="—";
 const {data,error}=await client.rpc("get_restaurant_subscription_summary",{p_restaurant_id:restaurantId});
 if(error)throw error;
 const s=data||{};
 plan.textContent=s.plan_name||"Plan not assigned";
 code.textContent=s.plan_code?String(s.plan_code).toUpperCase():"";
 status.textContent=String(s.status||"unknown").replaceAll("_"," ").replace(/\b\w/g,x=>x.toUpperCase());
 type.textContent=s.access_type==="trial"?"Trial access":s.access_type==="free"?"Free workspace access":s.billing_period?String(s.billing_period).toUpperCase()+" billing":"";
 days.textContent=s.no_expiry?"No expiry":Number.isFinite(Number(s.days_remaining))?String(s.days_remaining):"—";
 expiry.textContent=s.no_expiry?"No expiry date":s.expires_at?"Expires "+formatSubscriptionDate(s.expires_at):"Expiry date not recorded";
 activated.textContent=formatSubscriptionDate(s.activated_at);
 note.textContent=s.message||"Subscription details loaded.";
 note.dataset.error=s.status==="expired"?"true":"false";
}
async function ready(){
 if(!client)return say("Account service unavailable.",true);
 restaurantId=root.dataset.restaurantId||"";role=root.dataset.membershipRole||"";
 if(!restaurantId){say(root.dataset.masterMembershipCount?"Select one active restaurant membership before managing More features.":"An active restaurant membership is required to use More features.",true);return;}
 if(!canManage())root.querySelectorAll("[data-admin-only]").forEach(x=>x.hidden=true);
 try{const results=await Promise.allSettled([loadProfile(),loadInventory(),loadSubscription()]);const failed=results.find(x=>x.status==="rejected");if(failed)throw failed.reason;say("");}catch(e){say(e.message,true);}
}
$("[data-subscription-refresh]")?.addEventListener("click",()=>loadSubscription().catch(e=>say(e.message||"Could not load subscription details.",true)));
bind("[data-profile-form]",saveProfile);bind("[data-settings-form]",saveSettings);bind("[data-ingredient-form]",addIngredient);bind("[data-adjust-form]",adjustStock);bind("[data-recipe-form]",saveRecipe);
document.addEventListener("funtastik:workspace-ready",ready,{once:true});
if(root.dataset.restaurantId)ready();
})();