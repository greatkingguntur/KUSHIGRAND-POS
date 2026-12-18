(function(){
"use strict";
const root=document.querySelector("[data-pr8-kiosk]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=v=>"₹"+(Number(v||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});
let restaurants=[],terminals=[];
const el=s=>root.querySelector(s);
function msg(s,bad=false){const e=el("[data-pr8-message]");e.textContent=s;e.hidden=!s;e.dataset.error=String(bad);}
function restaurantId(){return el("[name=pr8_restaurant]").value;}
function dateRange(){const from=new Date(el("[name=pr8_from]").value+"T00:00:00+05:30");const to=new Date(el("[name=pr8_to]").value+"T23:59:59+05:30");return {from:from.toISOString(),to:to.toISOString()};}
async function loadRestaurants(){
 if(!db){msg("Supabase configuration is unavailable.",true);return;}
 const {data:u,error:ue}=await db.auth.getUser();if(ue)throw ue;if(!u.user){msg("Sign in to manage kiosk devices.",true);return;}
 const {data,error}=await db.from("restaurant_memberships").select("restaurant_id,role,status,restaurants(name)").eq("user_id",u.user.id).eq("status","active").in("role",["owner","manager"]);
 if(error)throw error;restaurants=data||[];
 el("[name=pr8_restaurant]").innerHTML=restaurants.map(x=>'<option value="'+x.restaurant_id+'">'+esc(x.restaurants?.name||x.restaurant_id)+' · '+esc(x.role)+'</option>').join("");
 if(!restaurants.length){msg("No owner/manager restaurant access was found.",true);return;}
 await refresh();
}
async function refresh(){
 const id=restaurantId();if(!id)return;
 const [deviceResult,reportResult]=await Promise.all([
  db.rpc("get_kiosk_terminal_status",{p_restaurant_id:id}),
  db.rpc("get_kiosk_sales_report",{p_restaurant_id:id,p_from:dateRange().from,p_to:dateRange().to})
 ]);
 if(deviceResult.error)throw deviceResult.error;if(reportResult.error)throw reportResult.error;
 terminals=deviceResult.data||[];
 const reports=reportResult.data||[];
 const tbody=el("[data-pr8-devices]");
 tbody.innerHTML=terminals.map(t=>'<tr><td>'+esc(t.terminal_name)+'</td><td>'+esc(t.outlet_id)+'</td><td>'+esc(String(t.terminal_status).toUpperCase())+'</td><td>'+esc(t.last_seen_at?new Date(t.last_seen_at).toLocaleString():"—")+'</td><td>'+esc(t.orders_total)+'</td><td>'+money(t.sales_total_paise)+'</td><td>'+esc(t.failed_checkouts_total)+'</td><td>'+esc(t.abandoned_sessions_total)+'</td></tr>').join("")||"<tr><td colspan='8'>No registered kiosk devices yet. Launch the Kiosk app on an enrolled device to register it.</td></tr>";
 const totals=reports.reduce((a,r)=>({orders:a.orders+Number(r.orders_count||0),gross:a.gross+Number(r.gross_sales_paise||0),collected:a.collected+Number(r.collected_paise||0),unpaid:a.unpaid+Number(r.unpaid_orders||0)}),{orders:0,gross:0,collected:0,unpaid:0});
 el("[data-pr8-orders]").textContent=String(totals.orders);el("[data-pr8-gross]").textContent=money(totals.gross);el("[data-pr8-collected]").textContent=money(totals.collected);el("[data-pr8-unpaid]").textContent=String(totals.unpaid);
 el("[data-pr8-daily]").innerHTML=reports.map(r=>'<tr><td>'+esc(r.business_day)+'</td><td>'+esc(r.orders_count)+'</td><td>'+money(r.gross_sales_paise)+'</td><td>'+money(r.collected_paise)+'</td><td>'+esc(r.unpaid_orders)+'</td></tr>').join("")||"<tr><td colspan='5'>No kiosk orders in this date range.</td></tr>";
}
el("[name=pr8_restaurant]").addEventListener("change",()=>refresh().catch(e=>msg(e.message,true)));
el("[data-pr8-refresh]").addEventListener("click",()=>refresh().then(()=>msg("Kiosk status and sales report refreshed.")).catch(e=>msg(e.message,true)));
el("[data-pr8-report]").addEventListener("click",()=>refresh().then(()=>msg("Sales report updated.")).catch(e=>msg(e.message,true)));
el("[data-pr8-toggle]").addEventListener("click",async()=>{
 try{
  const id=restaurantId(),outlet=el("[name=pr8_outlet]").value;
  if(!outlet.trim())throw new Error("Enter the outlet ID used in the kiosk device settings.");
  const enabled=el("[name=pr8_enabled]").checked,maintenance=el("[name=pr8_maintenance]").checked;
  const {error}=await db.rpc("set_kiosk_outlet_availability",{p_restaurant_id:id,p_outlet_id:outlet.trim(),p_is_enabled:enabled,p_maintenance_mode:maintenance});
  if(error)throw error;msg("Kiosk availability settings saved for outlet "+outlet+".");await refresh();
 }catch(e){msg(e.message,true);}
});
const today=new Date(),prior=new Date(today);prior.setDate(prior.getDate()-29);
const iso=d=>d.getFullYear()+"-"+String(d.getMonth()+1).padStart(2,"0")+"-"+String(d.getDate()).padStart(2,"0");
el("[name=pr8_to]").value=iso(today);el("[name=pr8_from]").value=iso(prior);
loadRestaurants().catch(e=>msg(e.message||"Unable to load kiosk management.",true));
})();