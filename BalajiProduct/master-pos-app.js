(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((n||0)/100);
let restaurantId="",categories=[],items=[],tables=[],options=[],menuQuery="";
function message(s,error=false){const el=$("[data-master-message]");if(el){el.textContent=s;el.dataset.error=error?"true":"false";el.hidden=!s;}}
function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
async function serviceError(error){
 if(!error)return "Unknown service error";
 let detail=error.message||String(error);
 const status=error.context?.status;
 try{
  const response=error.context;
  if(response&&typeof response.clone==="function"){
   const body=await response.clone().json();
   const db=body?.database_error;
   if(db){
    const parts=[db.code,db.message,db.details,db.hint].filter(Boolean);
    detail="Database error: "+parts.join(" · ");
   }else{
    detail=body?.message||body?.error_description||body?.error||body?.msg||detail;
    if(body?.hint)detail+=" · "+body.hint;
   }
   if(body?.restaurant_status)detail+=" (restaurant status: "+body.restaurant_status+")";
  }
 }catch(_){
  try{const raw=await error.context.clone().text();if(raw)detail=raw.slice(0,700);}catch(__){}
 }
 return (status?"HTTP "+status+": ":"")+detail;
}

const load=window.serializePosRefresh?.(readWorkspace) || readWorkspace;
async function readWorkspace(){
 const [c,i,t,o]=await Promise.all([
  client.from("menu_categories").select("id,name,sort_order,is_active").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("menu_items").select("id,category_id,name,description,price_paise,is_available,is_vegetarian,sort_order").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("dining_tables").select("id,name,section,capacity,status,sort_order").eq("restaurant_id",restaurantId).order("sort_order"),
  client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise,is_active,sort_order").eq("restaurant_id",restaurantId).order("sort_order")
 ]);
 for(const r of [c,i,t,o])if(r.error)throw r.error;
 categories=c.data||[];items=i.data||[];tables=t.data||[];options=o.data||[];render();
}
function foodBadge(item){const n=String(item.name||"").toLowerCase();if(item.is_vegetarian!==false)return '<span class="food-mark veg" title="Vegetarian" aria-label="Vegetarian">🌿</span>';if(/prawn|shrimp/.test(n))return '<span class="food-mark nonveg" title="Prawns" aria-label="Prawns">🦐</span>';if(/fish|fillet|surmai|rohu|pomfret|tilapia|salmon|tuna/.test(n))return '<span class="food-mark nonveg" title="Fish" aria-label="Fish">🐟</span>';if(/chicken/.test(n))return '<span class="food-mark nonveg" title="Chicken" aria-label="Chicken">🍗</span>';return '<span class="food-mark nonveg" title="Non-vegetarian" aria-label="Non-vegetarian">🍖</span>';}
function render(){
 const cat=$("[data-category-list]"),item=$("[data-menu-list]"),table=$("[data-table-list]"),optionList=$("[data-option-list]");
 cat.innerHTML=categories.map(x=>'<div class="master-row"><span>'+esc(x.name)+'</span><button type="button" data-delete-category="'+x.id+'">Delete</button></div>').join("")||'<p class="muted">No categories yet.</p>';
 item.innerHTML=items.filter(x=>{const q=menuQuery.trim().toLocaleLowerCase();return !q||String(x.name||"").toLocaleLowerCase().includes(q)||String(categories.find(c=>c.id===x.category_id)?.name||"").toLocaleLowerCase().includes(q);}).map(x=>'<div class="master-row"><span>'+foodBadge(x)+' <strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' · '+esc(categories.find(c=>c.id===x.category_id)?.name||"Uncategorised")+'</small></span><button type="button" data-toggle-item="'+x.id+'">'+(x.is_available?"Mark unavailable":"Make available")+'</button></div>').join("")||'<p class="muted">No matching menu items.</p>';
 optionList.innerHTML=options.map(x=>{const item=items.find(i=>i.id===x.menu_item_id);return '<div class="master-row"><span>'+esc(item?.name||"Menu item")+" · "+esc(x.option_type)+" · "+esc(x.name)+" <small>+"+money(x.price_delta_paise)+"</small></span><button type=\"button\" data-delete-option=\""+x.id+"\">Delete</button></div>";}).join("")||'<p class="muted">No variants or add-ons yet.</p>';
 table.innerHTML=tables.map(x=>'<div class="master-row"><span><strong>'+esc(x.name)+'</strong><small>'+esc(x.section)+' · '+x.capacity+' seats · '+esc(x.status)+'</small></span><button type="button" data-delete-table="'+x.id+'">Delete</button></div>').join("")||'<p class="muted">No tables configured yet.</p>';
 const optionItem=$("[data-option-item]");optionItem.innerHTML=items.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 const select=$("[name=category_id]");select.innerHTML='<option value="">No category</option>'+categories.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 root.querySelectorAll("[data-delete-option]").forEach(b=>b.onclick=()=>remove("menu_item_options",b.dataset.deleteOption,"Option"));
 root.querySelectorAll("[data-delete-category]").forEach(b=>b.onclick=()=>remove("menu_categories",b.dataset.deleteCategory,"Category"));
 root.querySelectorAll("[data-delete-table]").forEach(b=>b.onclick=()=>remove("dining_tables",b.dataset.deleteTable,"Table"));
 root.querySelectorAll("[data-toggle-item]").forEach(b=>b.onclick=async()=>{const x=items.find(v=>v.id===b.dataset.toggleItem);await save(client.from("menu_items").update({is_available:!x.is_available,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",x.id),"Menu availability updated.");});
}
async function save(query,success){message("Saving…");const {error}=await query;if(error){message(error.message,true);return false;}message(success);await load();return true;}
async function remove(table,id,label){if(!window.confirm("Delete this "+label.toLowerCase()+"?"))return;await save(client.from(table).delete().eq("restaurant_id",restaurantId).eq("id",id),label+" deleted.");}
async function loadAdminLists(){
 const staff=$("[data-staff-list]"),devices=$("[data-device-list]");
 staff.innerHTML='<p class="muted">Loading staff invitations…</p>';
 devices.innerHTML='<p class="muted">Loading registered terminals…</p>';
 const [inv,dev]=await Promise.allSettled([
  client.functions.invoke("invite-staff",{body:{action:"list",restaurant_id:restaurantId}}),
  client.from("pos_devices").select("id,display_name,app_role,platform,status,last_seen_at,created_at").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(50)
 ]);
 if(inv.status==="rejected"){
  staff.innerHTML='<p class="muted">Invitation service request failed: '+esc(inv.reason?.message||String(inv.reason))+'</p>';
 }else if(inv.value.error||inv.value.data?.error){
  const err=inv.value.error;
  const detail=(err?await serviceError(err):"")||inv.value.data?.message||inv.value.data?.error||"Unknown service error";
  staff.innerHTML='<p class="muted">Invitation service unavailable: '+esc(detail)+'. Check the status and response detail above before changing secrets or permissions.</p>';
 }else{
  const invitations=inv.value.data?.invitations||[];
  staff.innerHTML=invitations.map(x=>'<div class="master-row"><span><strong>'+esc(x.email)+'</strong><small>'+esc(x.role)+' · '+esc(x.status)+' · expires '+new Date(x.expires_at).toLocaleDateString('en-IN')+'</small></span></div>').join("")||'<p class="muted">No invitations yet. Use the form above to invite your first team member.</p>';
 }
 if(dev.status==="rejected"){
  devices.innerHTML='<p class="muted">Terminal list request failed: '+esc(dev.reason?.message||String(dev.reason))+'</p>';
 }else if(dev.value.error){
  devices.innerHTML='<p class="muted">Could not load terminals: '+esc(dev.value.error.message||"Database request failed")+'. Check owner/manager membership and POS device read access.</p>';
 }else{
  const terminals=dev.value.data||[];
  devices.innerHTML=terminals.map(x=>'<div class="master-row"><span><strong>'+esc(x.display_name)+'</strong><small>'+esc(x.app_role)+' · '+esc(x.platform)+' · '+esc(x.status)+'</small></span>'+(x.status==="pending"?'<button type="button" data-activate-device="'+x.id+'">Activate</button>':x.status==="active"?'<button type="button" data-issue-token="'+x.id+'">Issue token</button>':'')+'</div>').join("")||'<p class="muted">No terminals registered yet. Register a browser or Android terminal using the form above.</p>';
 }
 root.querySelectorAll("[data-activate-device]").forEach(b=>b.onclick=async()=>{message("Activating terminal…");const {data,error}=await client.rpc("activate_pos_device",{p_restaurant_id:restaurantId,p_device_id:b.dataset.activateDevice});if(error||data!==true){message(error?.message||"Terminal could not be activated.",true);return;}message("Terminal activated.");await loadAdminLists();});
 root.querySelectorAll("[data-issue-token]").forEach(b=>b.onclick=async()=>{message("Creating one-time terminal credential…");const {data,error}=await client.functions.invoke("manage-device-credential",{body:{action:"issue",restaurant_id:restaurantId,device_id:b.dataset.issueToken}});if(error||!data?.token){message(data?.error||error?.message||"Credential could not be issued.",true);return;}window.prompt("Copy this terminal token now. It will not be shown again:",data.token);message("Credential issued. Store it securely; it is displayed only once.");});
}
async function importAndroidCatalog(){
 const button=$("[data-import-android-catalog]");
 button.disabled=true;button.textContent="Preparing download…";
 try{
  const response=await fetch("data/kushi-grand-menu-catalog.json",{cache:"no-store"});
  if(!response.ok)throw new Error("The Android menu catalogue could not be loaded.");
  const catalog=await response.json(),entries=Array.isArray(catalog.entries)?catalog.entries:[];
  if(!entries.length)throw new Error("The Android menu catalogue is empty.");
  const blob=new Blob([JSON.stringify(catalog,null,2)],{type:"application/json"});
  const url=URL.createObjectURL(blob),link=document.createElement("a");
  link.href=url;link.download="funtastik-android-menu-catalog.json";
  document.body.append(link);link.click();link.remove();
  setTimeout(()=>URL.revokeObjectURL(url),1000);
  message("Downloaded the Android menu catalogue ("+entries.length+" items). No restaurant membership is required.");
 }catch(error){message(error.message||"Catalogue download failed.",true);}
 finally{button.disabled=false;button.textContent="Download Android menu catalogue";}
}
function init(){
 if(!client){message("Account service unavailable.",true);return;}
 restaurantId=root.dataset.restaurantId||"";
 const importButton=$("[data-import-android-catalog]");
 if(importButton)importButton.addEventListener("click",importAndroidCatalog);
 const menuSearch=$("[data-menu-admin-search]");if(menuSearch)menuSearch.addEventListener("input",()=>{menuQuery=menuSearch.value;render();});
 if(!restaurantId){
  const context=$("[data-master-context]");
  if(context)context.hidden=false;
  const operations=$("[data-master-operations]");
  if(operations)operations.setAttribute("aria-disabled","true");
  root.querySelectorAll("[data-master-operations] form button").forEach(b=>b.disabled=true);
  message(root.dataset.masterMembershipCount?
   "Your account has multiple active restaurant memberships. Select one restaurant to manage its data; multi-restaurant selection is the next access step.":
   "You are signed in and can open Master POS. Menu, staff, table and terminal changes need an existing active restaurant membership. Restaurant creation is intentionally deferred.",false);
  return;
 }
 const context=$("[data-master-context]");
 if(context)context.hidden=true;
 ["[data-category-form]","[data-item-form]","[data-table-form]"].forEach(sel=>$(sel).addEventListener("submit",async e=>{
  e.preventDefault();const form=e.currentTarget,fd=new FormData(form);
  if(sel==="[data-category-form]")await save(client.from("menu_categories").insert({restaurant_id:restaurantId,name:String(fd.get("name")).trim()}),"Category created.");
  else if(sel==="[data-item-form]"){const price=Math.round(Number(fd.get("price"))*100);if(!Number.isSafeInteger(price)||price<0){message("Enter a valid item price.",true);return;}await save(client.from("menu_items").insert({restaurant_id:restaurantId,category_id:fd.get("category_id")||null,name:String(fd.get("name")).trim(),description:String(fd.get("description")||""),price_paise:price,is_vegetarian:fd.get("is_vegetarian")!=="false"}),"Menu item created.");}
  else{const capacity=Number(fd.get("capacity"));if(!Number.isInteger(capacity)||capacity<1||capacity>100){message("Capacity must be between 1 and 100.",true);return;}await save(client.from("dining_tables").insert({restaurant_id:restaurantId,name:String(fd.get("name")).trim(),section:String(fd.get("section")||"Main").trim(),capacity}),"Table created.");}
  form.reset();
 }));
 $("[data-bulk-table-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),prefix=String(fd.get("prefix")).trim(),start=Number(fd.get("start")),count=Number(fd.get("count")),capacity=Number(fd.get("capacity")),section=String(fd.get("section")).trim();
  if(!prefix||!section||!Number.isInteger(start)||start<1||!Number.isInteger(count)||count<1||count>50||!Number.isInteger(capacity)||capacity<1||capacity>100){message("Enter a valid prefix, start number, count (1–50), section and capacity.",true);return;}
  const existing=new Set(tables.map(x=>x.name.toLowerCase())),rows=[];
  for(let i=0;i<count;i++){const name=prefix+" "+(start+i);if(existing.has(name.toLowerCase())){message("Table already exists: "+name+". No tables were created; adjust the range.",true);return;}rows.push({restaurant_id:restaurantId,name,section,capacity,sort_order:tables.length+i});}
  const {error}=await client.from("dining_tables").insert(rows);if(error){message(error.message,true);return;}message(count+" tables created.");e.currentTarget.reset();await load();
 });
 $("[data-option-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget),price=Math.round(Number(fd.get("price_delta"))*100),itemId=String(fd.get("menu_item_id")),type=String(fd.get("option_type"));if(!Number.isSafeInteger(price)){message("Enter a valid option price.",true);return;}message("Saving menu option…");let {data:group,error}=await client.from("menu_option_groups").select("id").eq("restaurant_id",restaurantId).eq("menu_item_id",itemId).eq("option_type",type).eq("name",type==="variant"?"Variants":"Add-ons").limit(1).maybeSingle();if(error){message(error.message,true);return;}if(!group){const created=await client.from("menu_option_groups").insert({restaurant_id:restaurantId,menu_item_id:itemId,name:type==="variant"?"Variants":"Add-ons",option_type:type,selection_mode:"multiple",is_required:false,min_selections:0,max_selections:20}).select("id").single();if(created.error){message(created.error.message,true);return;}group=created.data;}const saved=await client.from("menu_item_options").insert({restaurant_id:restaurantId,menu_item_id:itemId,option_group_id:group.id,option_type:type,name:String(fd.get("name")).trim(),price_delta_paise:price});if(saved.error){message(saved.error.message,true);return;}message("Menu option created.");e.currentTarget.reset();await load();});
 $("[data-staff-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget);message("Sending staff invitation…");const {data,error}=await client.functions.invoke("invite-staff",{body:{restaurant_id:restaurantId,email:String(fd.get("email")).trim().toLowerCase(),role:fd.get("role")}});if(error||data?.error){message((error?await serviceError(error):"")||data?.message||data?.error||"Invitation failed.",true);return;}message("Invitation sent. It expires in seven days.");e.currentTarget.reset();await loadAdminLists();});
 $("[data-device-form]").addEventListener("submit",async e=>{e.preventDefault();const fd=new FormData(e.currentTarget);message("Registering terminal…");const {data,error}=await client.rpc("register_pos_device",{p_restaurant_id:restaurantId,p_display_name:String(fd.get("display_name")).trim(),p_app_role:fd.get("app_role"),p_platform:fd.get("platform"),p_app_version:null});if(error){message(error.message,true);return;}message("Terminal registered and awaiting activation.");e.currentTarget.reset();await loadAdminLists();});
 window.addEventListener("funtastik:workspace-refresh",()=>load().catch(e=>message(e.message||"Realtime refresh failed.",true)));
 Promise.all([load(),loadAdminLists()]).catch(e=>message(e.message||"Could not load restaurant administration.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();