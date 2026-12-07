(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s),date=v=>v?new Intl.DateTimeFormat("en-IN",{dateStyle:"medium"}).format(new Date(v)):"—";
const safe=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let data=null,current=null;
function notice(message,kind="error"){const el=$("[data-dashboard-message]");el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
async function loadData(){
 const {data:result,error}=await client.functions.invoke("restaurant-dashboard",{body:{}});
 if(error){let message=error.message||"Dashboard service request failed.";try{const p=await error.context?.clone?.().json();if(p?.error)message="Dashboard service error: "+String(p.error).slice(0,80);}catch(_){}throw new Error(message);}
 if(result?.error)throw new Error("Dashboard service error: "+String(result.error).slice(0,80));
 return result;
}
function showEmpty(){$("[data-create-state]").hidden=false;$("[data-workspace]").hidden=true;}
function showWorkspace(){$("[data-create-state]").hidden=true;$("[data-workspace]").hidden=false;}
const apps=[["Master POS","master-pos.html","Restaurant profile, menu, categories, variants, add-ons, tables, staff and terminals."],["Billing POS","billing-pos.html","Orders, checkout, discounts, taxes, split payments, receipts and refunds."],["Waiter POS","waiter-pos.html","Table service, order entry, item customisations and service progress."],["Kitchen POS","kitchen-pos.html","KOT queue, kitchen stations, ticket routing and preparation status."]];
function render(id){
 current=data.restaurants.find(x=>x.restaurant_id===id)||data.restaurants[0];if(!current)return;
 const restaurant=current.restaurants,devices=(data.devices||[]).filter(x=>x.restaurant_id===current.restaurant_id);
 $("[data-stat-name]").textContent=restaurant.name;$("[data-stat-status]").textContent=restaurant.status;
 $("[data-stat-devices]").textContent=String(devices.length);$("[data-stat-role]").textContent=String(current.role||"member").replace(/^./,c=>c.toUpperCase());
 $("[data-detail-name]").textContent=restaurant.name;$("[data-detail-status]").innerHTML='<span class="status">'+safe(restaurant.status)+'</span>';
 $("[data-detail-currency]").textContent=restaurant.currency_code||"INR";$("[data-detail-timezone]").textContent=restaurant.timezone||"Asia/Kolkata";
 $("[data-detail-id]").textContent=restaurant.id;$("[data-detail-created]").textContent=date(restaurant.created_at);
 $("[data-pos-grid]").innerHTML=apps.map(a=>'<article class="pos-card"><h3>'+a[0]+'</h3><p>'+a[2]+'</p><a href="'+a[1]+'">Open workspace →</a></article>').join("");
 $("[data-device-list]").innerHTML=devices.length?devices.map(d=>'<div class="device-row"><span><strong>'+safe(d.display_name)+'</strong><br><small class="muted">'+safe(d.app_role)+' · '+safe(d.platform)+'</small></span><span class="status">'+safe(d.status)+'</span></div>').join(""):'<p class="muted">No POS devices registered yet. Register terminals from Master POS.</p>';
 const form=$("[data-restaurant-settings-form]");
 if(form){form.elements.name.value=restaurant.name||"";form.elements.timezone.value=restaurant.timezone||"Asia/Kolkata";form.elements.currency_code.value=restaurant.currency_code||"INR";
  if(!form.dataset.bound){form.dataset.bound="true";form.addEventListener("submit",async event=>{event.preventDefault();const button=form.querySelector("button"),message=form.querySelector("[data-settings-message]");button.disabled=true;message.hidden=true;try{const values=new FormData(form);const {error}=await client.rpc("update_restaurant_profile",{p_restaurant_id:current.restaurant_id,p_name:String(values.get("name")||"").trim(),p_timezone:String(values.get("timezone")||"Asia/Kolkata"),p_currency_code:String(values.get("currency_code")||"INR")});if(error)throw error;notice("Restaurant settings saved.","success");await load();}catch(error){message.textContent=error.message||"Unable to save restaurant settings.";message.dataset.kind="error";message.hidden=false;}finally{button.disabled=false;}});}
 }
}
async function load(){
 if(!client){notice("Account services are not configured. Please contact support.");return;}
 const {data:s,error}=await client.auth.getSession();if(error||!s.session){window.location.replace("login.html");return;}
 data=await loadData();
 if(!data.restaurants?.length){showEmpty();return;}
 const select=$("[data-restaurant-select]");select.innerHTML=data.restaurants.map(m=>'<option value="'+m.restaurant_id+'">'+safe(m.restaurants.name)+' · '+safe(m.role)+'</option>').join("");select.hidden=data.restaurants.length<2;
 if(!select.dataset.bound){select.dataset.bound="true";select.addEventListener("change",()=>render(select.value));}
 showWorkspace();render(select.value||data.restaurants[0].restaurant_id);
}
load().catch(error=>{console.error(error);notice(error.message||"Unable to load your restaurant dashboard.");});
})();