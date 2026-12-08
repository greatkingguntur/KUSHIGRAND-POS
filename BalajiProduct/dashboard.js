(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s);
const money=paise=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(paise/100);
const status=message=>{const el=$("[data-overview-status]");if(el){el.textContent=message;el.dataset.error="true";}};
function notice(message,kind="error"){const el=$("[data-dashboard-message]");if(!el)return;el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
function setMetric(selector,value){const el=$(selector);if(el)el.textContent=String(value);}
function startOfToday(){const now=new Date();return new Date(now.getFullYear(),now.getMonth(),now.getDate()).toISOString();}
async function loadOverview(){
 const statusEl=$("[data-overview-status]");
 if(!client){status("Account services are not configured. Restaurant figures cannot be loaded.");return;}
 statusEl.textContent="Loading live restaurant data…";statusEl.dataset.error="false";
 try{
  const {data:userData,error:userError}=await client.auth.getUser();
  if(userError||!userData?.user)throw userError||new Error("Your session has expired. Please sign in again.");
  const memberships=await client.from("restaurant_memberships").select("restaurant_id").eq("user_id",userData.user.id).eq("status","active");
  if(memberships.error)throw memberships.error;
  const restaurantIds=[...new Set((memberships.data||[]).map(x=>x.restaurant_id).filter(Boolean))];
  if(!restaurantIds.length){
   setMetric("[data-metric-sales]","—");setMetric("[data-metric-orders]","—");setMetric("[data-metric-open-orders]","—");setMetric("[data-metric-tables]","—");setMetric("[data-metric-kots]","—");
   statusEl.textContent="No active restaurant is connected to this Google account yet. Workspace access is still available.";
   return;
  }
  const start=startOfToday();
  const [restaurants,payments,orders,openOrders,tables,kots]=await Promise.all([
   client.from("restaurants").select("name").in("id",restaurantIds),
   client.from("payment_transactions").select("amount_paise,refunded_amount_paise,status,paid_at").in("restaurant_id",restaurantIds).in("status",["paid","partially_refunded"]).gte("paid_at",start),
   client.from("restaurant_orders").select("id",{count:"exact",head:true}).in("restaurant_id",restaurantIds).gte("created_at",start).not("status","in","(cancelled,voided)"),
   client.from("restaurant_orders").select("id",{count:"exact",head:true}).in("restaurant_id",restaurantIds).not("status","in","(completed,cancelled,voided)"),
   client.from("dining_tables").select("id",{count:"exact",head:true}).in("restaurant_id",restaurantIds).eq("status","occupied"),
   client.from("kitchen_tickets").select("id",{count:"exact",head:true}).in("restaurant_id",restaurantIds).in("status",["new","accepted","preparing"])
  ]);
  for(const result of [restaurants,payments,orders,openOrders,tables,kots])if(result.error)throw result.error;
  const netSales=(payments.data||[]).reduce((sum,p)=>sum+Math.max(0,Number(p.amount_paise||0)-Number(p.refunded_amount_paise||0)),0);
  setMetric("[data-metric-sales]",money(netSales));
  setMetric("[data-metric-orders]",orders.count??0);
  setMetric("[data-metric-open-orders]",openOrders.count??0);
  setMetric("[data-metric-tables]",tables.count??0);
  setMetric("[data-metric-kots]",kots.count??0);
  const names=(restaurants.data||[]).map(x=>x.name).filter(Boolean);
  $("[data-overview-subtitle]").textContent=(names.length===1?names[0]:names.length>1?names.length+" restaurants":"Restaurant")+" · Today at a glance · Live cloud data";
  statusEl.textContent="Live figures from all active restaurant memberships. Sales include recorded captured tenders only, less recorded refunds.";
  statusEl.dataset.error="false";
 }catch(error){
  console.error("Restaurant overview could not be loaded",error);
  status("Unable to load live restaurant figures. No sample or fallback totals are being displayed. "+(error.message||"Please refresh."));
  setMetric("[data-metric-sales]","—");setMetric("[data-metric-orders]","—");setMetric("[data-metric-open-orders]","—");setMetric("[data-metric-tables]","—");setMetric("[data-metric-kots]","—");
 }
}
async function load(){
 if(!client){notice("Account services are not configured. Please contact support.");return;}
 const {data,error}=await client.auth.getSession();
 if(error||!data.session){window.location.replace("login.html");return;}
 window.funtastikAccountEmail=data.session.user?.email||"Google account connected";
 const email=$("[data-account-email]");if(email)email.textContent=window.funtastikAccountEmail;
 notice("");
 await loadOverview();
}
$("[data-overview-refresh]")?.addEventListener("click",()=>loadOverview());
load().catch(error=>{console.error(error);notice(error.message||"Unable to open your dashboard.");});
})();