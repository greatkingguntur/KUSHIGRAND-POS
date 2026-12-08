(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s);
let restaurants=[],activeRestaurant=null;
function notice(message,kind="error"){const el=$("[data-dashboard-message]");if(!el)return;el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
function currency(paise,currencyCode){return new Intl.NumberFormat("en-IN",{style:"currency",currency:currencyCode||"INR",maximumFractionDigits:2}).format((Number(paise)||0)/100);}
function dayBounds(timeZone){
 const now=new Date(),parts=new Intl.DateTimeFormat("en-CA",{timeZone,year:"numeric",month:"2-digit",day:"2-digit"}).formatToParts(now);
 const get=k=>Number(parts.find(p=>p.type===k)?.value);
 const utcNow=Date.UTC(get("year"),get("month")-1,get("day"));
 const localNowParts=new Intl.DateTimeFormat("en-US",{timeZone,year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",second:"2-digit",hourCycle:"h23"}).formatToParts(now);
 const v=k=>Number(localNowParts.find(p=>p.type===k)?.value);
 const offset=Date.UTC(v("year"),v("month")-1,v("day"),v("hour"),v("minute"),v("second"))-now.getTime();
 const start=new Date(utcNow-offset);return {start:start.toISOString(),end:new Date(start.getTime()+86400000).toISOString()};
}
function showNoRestaurant(){
 $("[data-restaurant-name]").textContent="Your Funtastik account";
 $("[data-dashboard-title]").textContent="Welcome to Funtastik POS";
 $("[data-dashboard-subtitle]").textContent="Your account is signed in. No restaurant workspace is linked to this account yet.";
 $("[data-overview]").hidden=true;
 notice("No active restaurant membership was found. Your POS workspaces remain available below; ask your restaurant owner to invite this account if you expected to see live sales.", "info");
}
function renderRecent(rows,currencyCode){
 const host=$("[data-recent-orders]");host.replaceChildren();
 if(!rows?.length){const p=document.createElement("p");p.className="muted";p.textContent="No orders recorded today.";host.append(p);return;}
 for(const order of rows){
  const item=document.createElement("div");item.className="recent-order";
  const left=document.createElement("div"),title=document.createElement("strong"),meta=document.createElement("small");
  title.textContent=order.order_number?("Order #"+order.order_number):"Order";
  meta.textContent=[order.customer_name||"Walk-in",order.status||"—",new Date(order.created_at).toLocaleTimeString("en-IN",{hour:"2-digit",minute:"2-digit"})].join(" · ");
  const amount=document.createElement("strong");amount.textContent=currency(order.total_paise,currencyCode);
  left.append(title,meta);item.append(left,amount);host.append(item);
 }
}
async function loadOverview(){
 if(!activeRestaurant)return;
 const rid=activeRestaurant.restaurant_id||activeRestaurant.restaurants?.id;
 const restaurant=activeRestaurant.restaurants||{};
 const bounds=dayBounds(restaurant.timezone||"Asia/Kolkata");
 const queries=await Promise.all([
  client.from("payment_transactions").select("amount_paise,refunded_amount_paise,status,paid_at").eq("restaurant_id",rid).in("status",["paid","partially_refunded"]).gte("paid_at",bounds.start).lt("paid_at",bounds.end),
  client.from("restaurant_orders").select("id").eq("restaurant_id",rid).gte("created_at",bounds.start).lt("created_at",bounds.end),
  client.from("restaurant_orders").select("id,order_number,status,total_paise,created_at,customer_name").eq("restaurant_id",rid).gte("created_at",bounds.start).lt("created_at",bounds.end).order("created_at",{ascending:false}).limit(6),
  client.from("dining_tables").select("id,status").eq("restaurant_id",rid).eq("status","occupied"),
  client.from("kitchen_tickets").select("id,status").eq("restaurant_id",rid).in("status",["new","accepted","preparing"])
 ]);
 const failed=queries.find(q=>q.error);
 if(failed){console.error("Restaurant overview query failed",failed.error);notice("Some overview data could not be loaded. Check restaurant membership and Supabase row-level permissions.");return;}
 const [payments,orderCount,recentOrders,tables,kots]=queries;
 const total=(payments.data||[]).reduce((sum,p)=>sum+Math.max(0,Number(p.amount_paise||0)-Number(p.refunded_amount_paise||0)),0);
 $("[data-sales]").textContent=currency(total,restaurant.currency_code||"INR");
 $("[data-orders]").textContent=String((orderCount.data||[]).length);
 $("[data-tables]").textContent=String((tables.data||[]).length);
 $("[data-kots]").textContent=String((kots.data||[]).length);
 renderRecent(recentOrders.data||[],restaurant.currency_code||"INR");notice("");
}
function selectRestaurant(){
 const picker=$("[data-restaurant-picker]");
 if(restaurants.length>1){picker.hidden=false;picker.replaceChildren(...restaurants.map((r,i)=>{const o=document.createElement("option");o.value=String(i);o.textContent=r.restaurants?.name||"Restaurant";return o;}));picker.onchange=()=>{activeRestaurant=restaurants[Number(picker.value)];$("[data-restaurant-name]").textContent=activeRestaurant.restaurants?.name||"Restaurant";loadOverview().catch(e=>notice(e.message));};}
 activeRestaurant=restaurants[0];if(!activeRestaurant){showNoRestaurant();return;}
 $("[data-restaurant-name]").textContent=activeRestaurant.restaurants?.name||"Restaurant";
 $("[data-account-email]").textContent=window.funtastikAccountEmail||"Google account connected";
 loadOverview().catch(error=>{console.error(error);notice(error.message||"Unable to load restaurant overview.");});
}
async function load(){
 if(!client){notice("Account services are not configured. Please contact support.");return;}
 const {data,error}=await client.auth.getSession();if(error||!data.session){window.location.replace("login.html");return;}
 window.funtastikAccountEmail=data.session.user?.email||"Google account connected";
 $("[data-account-email]").textContent=window.funtastikAccountEmail;
 const {data:dashboard,error:dashboardError}=await client.functions.invoke("restaurant-dashboard",{body:{}});
 if(dashboardError){console.error("Restaurant membership lookup failed",dashboardError);notice("Unable to load your restaurant workspace. Please refresh or contact support.");return;}
 restaurants=dashboard?.restaurants||[];
 selectRestaurant();
}
$("[data-refresh-overview]")?.addEventListener("click",()=>loadOverview().catch(e=>notice(e.message)));
load().catch(error=>{console.error(error);notice(error.message||"Unable to open your dashboard.");});
})();