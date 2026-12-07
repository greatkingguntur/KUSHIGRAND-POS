(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((n||0)/100);
let restaurantId="",localMode=false,categories=[],items=[],tables=[],options=[];
const draftKey="funtastik:master-pos:drafts:v1";
function readDrafts(){try{const d=JSON.parse(localStorage.getItem(draftKey)||"{}");categories=d.categories||[];items=d.items||[];tables=d.tables||[];options=d.options||[];}catch(_){categories=[];items=[];tables=[];options=[];}}
function writeDrafts(){localStorage.setItem(draftKey,JSON.stringify({categories,items,tables,options,updatedAt:new Date().toISOString()}));}
function draftId(){return crypto.randomUUID?crypto.randomUUID():"draft-"+Date.now()+"-"+Math.random().toString(16).slice(2);}
function message(s,error=false){const el=$("[data-master-message]");if(el){el.textContent=s;el.dataset.error=error?"true":"false";el.hidden=!s;}}
function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
async function load(){
 if(localMode){readDrafts();render();return;}
 const [c,i,t,o]=await Promise.all([
  client.from("menu_categories").select("id,name,sort_order,is_active").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("menu_items").select("id,category_id,name,description,price_paise,is_available,sort_order").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("dining_tables").select("id,name,section,capacity,status,sort_order").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise,is_active,sort_order").eq("restaurant_id",restaurantId).order("sort_order")
 ]);
 for(const r of [c,i,t,o])if(r.error)throw r.error;
 categories=c.data||[];items=i.data||[];tables=t.data||[];options=o.data||[];render();
}
function render(){
 const cat=$("[data-category-list]"),item=$("[data-menu-list]"),table=$("[data-table-list]"),optionList=$("[data-option-list]");
 cat.innerHTML=categories.map(x=>'<div class="master-row"><span>'+esc(x.name)+'</span><button type="button" data-delete-category="'+x.id+'">Delete</button></div>').join("")||'<p class="muted">No categories yet.</p>';
 item.innerHTML=items.map(x=>'<div class="master-row"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' · '+esc(categories.find(c=>c.id===x.category_id)?.name||"Uncategorised")+'</small></span><button type="button" data-toggle-item="'+x.id+'">'+(x.is_available?"Mark unavailable":"Make available")+'</button></div>').join("")||'<p class="muted">No menu items yet.</p>';
 optionList.innerHTML=options.map(x=>{const item=items.find(i=>i.id===x.menu_item_id);return '<div class="master-row"><span>'+esc(item?.name||"Menu item")+" · "+esc(x.option_type)+" · "+esc(x.name)+" <small>+"+money(x.price_delta_paise)+"</small></span><button type=\"button\" data-delete-option=\""+x.id+"\">Delete</button></div>";}).join("")||'<p class="muted">No variants or add-ons yet.</p>';
 table.innerHTML=tables.map(x=>'<div class="master-row"><span><strong>'+esc(x.name)+'</strong><small>'+esc(x.section)+' · '+x.capacity+' seats · '+esc(x.status)+'</small></span><button type="button" data-delete-table="'+x.id+'">Delete</button></div>').join("")||'<p class="muted">No tables configured yet.</p>';
 const optionItem=$("[data-option-item]");optionItem.innerHTML=items.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 const select=$("[name=category_id]");select.innerHTML='<option value="">No category</option>'+categories.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 root.querySelectorAll("[data-delete-option]").forEach(b=>b.onclick=()=>remove("menu_item_options",b.dataset.deleteOption,"Option"));
 root.querySelectorAll("[data-delete-category]").forEach(b=>b.onclick=()=>remove("menu_categories",b.dataset.deleteCategory,"Category"));
 root.querySelectorAll("[data-delete-table]").forEach(b=>b.onclick=()=>remove("dining_tables",b.dataset.deleteTable,"Table"));
 root.querySelectorAll("[data-toggle-item]").forEach(b=>b.onclick=async()=>{const x=items.find(v=>v.id===b.dataset.toggleItem);if(localMode){x.is_available=!x.is_available;writeDrafts();render();message("Menu availability updated in this browser.");return;}await save(client.from("menu_items").update({is_available:!x.is_available,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",x.id),"Menu availability updated.");});
}
async function save(query,success){message("Saving…");const {error}=await query;if(error){message(error.message,true);return false;}message(success);await load();return true;}
async function remove(table,id,label){if(!window.confirm("Delete this "+label.toLowerCase()+"?"))return;if(localMode){if(table==="menu_categories")categories=categories.filter(x=>x.id!==id);else if(table==="menu_item_options")options=options.filter(x=>x.id!==id);else if(table==="dining_tables")tables=tables.filter(x=>x.id!==id);writeDrafts();render();message(label+" deleted from this browser.");return;}await save(client.from(table).delete().eq("restaurant_id",restaurantId).eq("id",id),label+" deleted.");}
async function loadAdminLists(){
 if(localMode)return;
 const [inv,dev]=await Promise.all([
  client.functions.invoke("invite-staff",{body:{action:"list",restaurant_id:restaurantId}}),
  client.from("pos_devices").select("id,display_name,app_role,platform,status,last_seen_at,created_at").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(50)
 ]);
 const staff=$("[data-staff-list]"),devices=$("[data-device-list]");
 staff.innerHTML=inv.error||inv.data?.error?'<p class="muted">Staff invitations are unavailable.</p>':(inv.data?.invitations||[]).map(x=>'<div class="master-row"><span><strong>'+esc(x.email)+'</strong><small>'+esc(x.role)+' · '+esc(x.status)+' · expires '+new Date(x.expires_at).toLocaleDateString('en-IN')+'</small></span></div>').join("")||'<p class="muted">No staff invitations yet.</p>';
 devices.innerHTML=dev.error?'<p class="muted">Terminal list is unavailable.</p>':(dev.data||[]).map(x=>'<div class="master-row"><span><strong>'+esc(x.display_name)+'</strong><small>'+esc(x.app_role)+' · '+esc(x.platform)+' · '+esc(x.status)+'</small></span>'+(x.status==="pending"?'<button type="button" data-activate-device="'+x.id+'">Activate</button>':x.status==="active"?'<button type="button" data-issue-token="'+x.id+'">Issue token</button>':'')+'</div>').join("")||'<p class="muted">No terminals registered yet.</p>';
 root.querySelectorAll("[data-activate-device]").forEach(b=>b.onclick=async()=>{message("Activating terminal…");const {data,error}=await client.rpc("activate_pos_device",{p_restaurant_id:restaurantId,p_device_id:b.dataset.activateDevice});if(error||data!==true){message(error?.message||"Terminal could not be activated.",true);return;}message("Terminal activated.");await loadAdminLists();});
 root.querySelectorAll("[data-issue-token]").forEach(b=>b.onclick=async()=>{message("Creating one-time terminal credential…");const {data,error}=await client.functions.invoke("manage-device-credential",{body:{action:"issue",restaurant_id:restaurantId,device_id:b.dataset.issueToken}});if(error||!data?.token){message(data?.error||error?.message||"Credential could not be issued.",true);return;}window.prompt("Copy this terminal token now. It will not be shown again:",data.token);message("Credential issued. Store it securely; it is displayed only once.");});
}
async function importAndroidCatalog(){
 const button=$("[data-import-android-catalog]");button.disabled=true;button.textContent="Preparing download…";
 try{
  const response=await fetch("data/kushi-grand-menu-catalog.json",{cache:"no-store"});
  if(!response.ok)throw new Error("The Android menu catalogue could not be loaded.");
  const catalog=await response.json(),entries=Array.isArray(catalog.entries)?catalog.entries:[];
  if(!entries.length)throw new Error("The Android menu catalogue is empty.");
  const blob=new Blob([JSON.stringify(catalog,null,2)],{type:"application/json"});
  const url=URL.createObjectURL(blob),link=document.createElement("a");link.href=url;link.download="funtastik-android-menu-catalog.json";document.body.append(link);link.click();link.remove();URL.revokeObjectURL(url);
  message("Downloaded the complete Android menu catalogue ("+entries.length+" items). No restaurant membership or database access is needed.");
 }catch(error){message(error.message||"Menu catalogue download failed.",true);}
 finally{button.disabled=false;button.textContent="Download Android menu catalogue";}
}
function init(){
 if(!client){message("Account service unavailable.",true);return;}
 restaurantId=root.dataset.restaurantId||"";
 localMode=!restaurantId;
 const importButton=$("[data-import-android-catalog]");
 if(importButton)importButton.addEventListener("click",importAndroidCatalog);
 const context=$("[data-master-context]");
 if(context)context.hidden=!localMode;
 if(localMode){
  const admin=root.querySelector(".admin-grid");if(admin)admin.hidden=true;
  readDrafts();
  message("Local workspace mode: categories, menu items, options and tables save in this browser. Cloud staff, terminal and shared restaurant records need an existing restaurant membership.",false);
 }
 ["[data-category-form]","[data-item-form]","[data-table-form]"].forEach(sel=>$(sel).addEventListener("submit",async e=>{
  e.preventDefault();const form=e.currentTarget,fd=new FormData(form);
  if(sel==="[data-category-form]"){const name=String(fd.get("name")).trim();if(localMode){categories.push({id:draftId(),name,sort_order:categories.length,is_active:true});writeDrafts();render();message("Category saved in this browser.");}else await save(client.from("menu_categories").insert({restaurant_id:restaurantId,name}),"Category created.");}
  else if(sel==="[data-item-form]"){const price=Math.round(Number(fd.get("price"))*100);if(!Number.isSafeInteger(price)||price<0){message("Enter a valid item price.",true);return;}const payload={name:String(fd.get("name")).trim(),category_id:fd.get("category_id")||null,description:String(fd.get("description")||""),price_paise:price,is_available:true};if(localMode){items.push({id:draftId(),...payload});writeDrafts();render();message("Menu item saved in this browser.");}else await save(client.from("menu_items").insert({restaurant_id:restaurantId,...payload}),"Menu item created.");}
  else{const capacity=Number(fd.get("capacity"));if(!Number.isInteger(capacity)||capacity<1||capacity>100){message("Capacity must be between 1 and 100.",true);return;}const payload={name:String(fd.get("name")).trim(),section:String(fd.get("section")||"Main").trim(),capacity,status:"available",sort_order:tables.length};if(localMode){tables.push({id:draftId(),...payload});writeDrafts();render();message("Table saved in this browser.");}else await save(client.from("dining_tables").insert({restaurant_id:restaurantId,...payload}),"Table created.");}
  form.reset();
 }));
 $("[data-option-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget),price=Math.round(Number(fd.get("price_delta"))*100),itemId=String(fd.get("menu_item_id")),type=String(fd.get("option_type"));if(!Number.isSafeInteger(price)){message("Enter a valid option price.",true);return;}if(localMode){options.push({id:draftId(),menu_item_id:itemId,option_type:type,name:String(fd.get("name")).trim(),price_delta_paise:price});writeDrafts();message("Menu option saved in this browser.");e.currentTarget.reset();await load();return;}message("Saving menu option…");let {data:group,error}=await client.from("menu_option_groups").select("id").eq("restaurant_id",restaurantId).eq("menu_item_id",itemId).eq("option_type",type).eq("name",type==="variant"?"Variants":"Add-ons").limit(1).maybeSingle();if(error){message(error.message,true);return;}if(!group){const created=await client.from("menu_option_groups").insert({restaurant_id:restaurantId,menu_item_id:itemId,name:type==="variant"?"Variants":"Add-ons",option_type:type,selection_mode:"multiple",is_required:false,min_selections:0,max_selections:20}).select("id").single();if(created.error){message(created.error.message,true);return;}group=created.data;}const saved=await client.from("menu_item_options").insert({restaurant_id:restaurantId,menu_item_id:itemId,option_group_id:group.id,option_type:type,name:String(fd.get("name")).trim(),price_delta_paise:price});if(saved.error){message(saved.error.message,true);return;}message("Menu option created.");e.currentTarget.reset();await load();});
 if(!localMode){$("[data-staff-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget);message("Sending staff invitation…");const {data,error}=await client.functions.invoke("invite-staff",{body:{restaurant_id:restaurantId,email:String(fd.get("email")).trim().toLowerCase(),role:fd.get("role")}});if(error||data?.error){message(data?.error||error?.message||"Invitation failed.",true);return;}message("Invitation sent. It expires in seven days.");e.currentTarget.reset();await loadAdminLists();});
 $("[data-device-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget);message("Registering terminal…");const {data,error}=await client.rpc("register_pos_device",{p_restaurant_id:restaurantId,p_display_name:String(fd.get("display_name")).trim(),p_app_role:fd.get("app_role"),p_platform:fd.get("platform"),p_app_version:null});if(error){message(error.message,true);return;}message("Terminal registered and awaiting activation.");e.currentTarget.reset();await loadAdminLists();});
 window.addEventListener("funtastik:workspace-refresh",()=>load().catch(e=>message(e.message||"Realtime refresh failed.",true)));
 }
 Promise.all([load(),loadAdminLists()]).catch(e=>message(e.message||"Could not load restaurant administration.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();