(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format((Number(n)||0)/100),moneyRupees=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(Number(n)||0);
let restaurant=null,monthCursor=new Date(new Date().getFullYear(),new Date().getMonth(),1),monthlyRows=[],busy=false;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
function notice(message,kind="info"){const el=$("[data-dashboard-message]");if(!el)return;el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
function dateKey(date){return [date.getFullYear(),String(date.getMonth()+1).padStart(2,"0"),String(date.getDate()).padStart(2,"0")].join("-");}
function rangeForMonth(date){const start=new Date(date.getFullYear(),date.getMonth(),1),end=new Date(date.getFullYear(),date.getMonth()+1,1);return {start:start.toISOString(),end:end.toISOString(),days:new Date(date.getFullYear(),date.getMonth()+1,0).getDate()};}
function renderMonth(){
 const title=$("[data-calendar-title]"),calendar=$("[data-calendar]"),chart=$("[data-month-chart]");
 const year=monthCursor.getFullYear(),month=monthCursor.getMonth(),first=new Date(year,month,1),days=new Date(year,month+1,0).getDate();
 title.textContent=first.toLocaleDateString("en-IN",{month:"long",year:"numeric"});
 const totals=new Map();for(const p of monthlyRows){const d=new Date(p.paid_at);const k=dateKey(d);totals.set(k,(totals.get(k)||0)+Number(p.amount_paise||0));}
 const max=Math.max(1,...totals.values()),week=["Sun","Mon","Tue","Wed","Thu","Fri","Sat"];
 calendar.innerHTML=week.map(x=>'<div class="calendar-weekday">'+x+'</div>').join("");
 for(let i=0;i<first.getDay();i++)calendar.insertAdjacentHTML("beforeend",'<div class="calendar-day empty"></div>');
 for(let day=1;day<=days;day++){const key=dateKey(new Date(year,month,day)),amount=totals.get(key)||0,isToday=key===dateKey(new Date());calendar.insertAdjacentHTML("beforeend",'<div class="calendar-day '+(isToday?"today":"")+'"><span class="day-number">'+day+'</span>'+(amount?'<span class="day-sales">'+esc(money(amount))+'</span>':'')+'</div>');}
 const values=Array.from({length:days},(_,i)=>totals.get(dateKey(new Date(year,month,i+1)))||0);
 chart.innerHTML=values.map((v,i)=>'<div class="chart-day" title="'+(i+1)+': '+money(v)+'"><div class="chart-bar" style="height:'+Math.max(v?3:1,Math.round(v/max*100))+'%"></div><span>'+((i===0||i===days-1||(i+1)%5===0)?i+1:"")+'</span></div>').join("");
 const total=values.reduce((a,b)=>a+b,0);$("[data-month-total]").textContent="Collected this month: "+money(total);$("[data-calendar-total]").textContent="Daily totals show recorded collections; blank days had no recorded collection.";
}
async function loadHotelOverview(restaurantId){
 const name=$("[data-hotel-name]");
 const fields=["[data-hotel-rooms]","[data-hotel-occupied]","[data-hotel-reserved]","[data-hotel-available]","[data-hotel-cleaning]","[data-hotel-maintenance]","[data-hotel-revenue-today]","[data-hotel-revenue-month]"];
 fields.forEach(selector=>{const el=$(selector);if(el)el.textContent="—";});
 if(name)name.textContent="Loading hotel overview…";
 try{
  const propertyResult=await client.from("hotel_properties").select("id,display_name").eq("restaurant_id",restaurantId).maybeSingle();
  if(propertyResult.error)throw propertyResult.error;
  const hotel=propertyResult.data;
  if(!hotel){
   if(name)name.textContent="No hotel property configured";
   fields.forEach(selector=>{const el=$(selector);if(el)el.textContent="—";});
   return;
  }
  if(name)name.textContent=hotel.display_name||"Hotel property";
  const now=new Date(),todayStart=new Date(now.getFullYear(),now.getMonth(),now.getDate()),tomorrow=new Date(now.getFullYear(),now.getMonth(),now.getDate()+1);
  const monthStart=new Date(now.getFullYear(),now.getMonth(),1),monthEnd=new Date(now.getFullYear(),now.getMonth()+1,1);
  const [roomsResult,todayBookings,monthBookings]=await Promise.all([
   client.from("hotel_rooms").select("operational_status").eq("hotel_id",hotel.id),
   client.from("hotel_reservations").select("total_amount").eq("hotel_id",hotel.id).in("status",["confirmed","checked_in","checked_out"]).gte("created_at",todayStart.toISOString()).lt("created_at",tomorrow.toISOString()),
   client.from("hotel_reservations").select("total_amount").eq("hotel_id",hotel.id).in("status",["confirmed","checked_in","checked_out"]).gte("created_at",monthStart.toISOString()).lt("created_at",monthEnd.toISOString())
  ]);
  for(const result of [roomsResult,todayBookings,monthBookings])if(result.error)throw result.error;
  const rooms=roomsResult.data||[];
  const count=status=>rooms.filter(room=>String(room.operational_status||"").toLowerCase()===status).length;
  const sum=rows=>(rows||[]).reduce((total,row)=>total+Number(row.total_amount||0),0);
  const values={
   "[data-hotel-rooms]":rooms.length,
   "[data-hotel-occupied]":count("occupied"),
   "[data-hotel-reserved]":count("reserved"),
   "[data-hotel-available]":count("available"),
   "[data-hotel-cleaning]":count("cleaning"),
   "[data-hotel-maintenance]":count("maintenance"),
   "[data-hotel-revenue-today]":moneyRupees(sum(todayBookings.data)),
   "[data-hotel-revenue-month]":moneyRupees(sum(monthBookings.data))
  };
  Object.entries(values).forEach(([selector,value])=>{const el=$(selector);if(el)el.textContent=String(value);});
 }catch(error){
  console.error("Hotel dashboard load failed",error);
  if(name)name.textContent="Hotel overview unavailable";
  fields.forEach(selector=>{const el=$(selector);if(el)el.textContent="—";});
 }
}
async function loadOverview(){
 if(busy)return;busy=true;notice("Loading live restaurant data…");
 try{
  const {data:sessionData,error:sessionError}=await client.auth.getSession();
  if(sessionError||!sessionData.session){window.location.replace("login.html");return;}
  const user=sessionData.session.user;
  const memberships=await client.from("restaurant_memberships").select("restaurant_id,role,restaurants!inner(name,status)").eq("user_id",user.id).eq("status","active").eq("restaurants.status","active");
  if(memberships.error)throw memberships.error;
  const member=await FuntastikAccess.enter(client,user,memberships.data);
  if(member && !["owner","manager"].includes(String(member.role||"").toLowerCase())){
   const role=String(member.role||"").toLowerCase();
   const target=role==="cashier"?"billing-pos.html":role==="server"||role==="waiter"?"waiter-pos.html":role==="kitchen"?"kitchen-pos.html":"login.html";
   notice("Sales dashboards are restricted to restaurant owners and managers. Opening your assigned POS workspace.");
   window.location.replace(target);
   return;
  }
  if(!member){$("[data-restaurant-name]").textContent="No active restaurant linked";notice("Your account is connected, but no active restaurant membership was found. Open Master POS to complete restaurant setup.");return;}
  const restaurantResult=await client.from("restaurants").select("id,name,timezone,currency_code").eq("id",member.restaurant_id).single();
  if(restaurantResult.error)throw restaurantResult.error;
  restaurant=restaurantResult.data;window.funtastikActiveRestaurantId=restaurant.id;$("[data-restaurant-name]").textContent=restaurant.name;await loadHotelOverview(restaurant.id);
  const now=new Date(),todayStart=new Date(now.getFullYear(),now.getMonth(),now.getDate()),tomorrow=new Date(now.getFullYear(),now.getMonth(),now.getDate()+1);
  const monthStart=new Date(monthCursor.getFullYear(),monthCursor.getMonth(),1),monthEnd=new Date(monthCursor.getFullYear(),monthCursor.getMonth()+1,1);
  const [todayPayments,todayOrders,occupied,kots,monthPayments]=await Promise.all([
   client.from("payment_transactions").select("amount_paise,method,paid_at").eq("restaurant_id",restaurant.id).eq("status","paid").gte("paid_at",todayStart.toISOString()).lt("paid_at",tomorrow.toISOString()),
   client.from("restaurant_orders").select("id",{count:"exact",head:true}).eq("restaurant_id",restaurant.id).gte("created_at",todayStart.toISOString()).lt("created_at",tomorrow.toISOString()).neq("status","cancelled"),
   client.from("dining_tables").select("id",{count:"exact",head:true}).eq("restaurant_id",restaurant.id).eq("status","occupied"),
   client.from("kitchen_tickets").select("id",{count:"exact",head:true}).eq("restaurant_id",restaurant.id).in("status",["new","accepted","preparing"]),
   client.from("payment_transactions").select("amount_paise,method,paid_at").eq("restaurant_id",restaurant.id).eq("status","paid").gte("paid_at",monthStart.toISOString()).lt("paid_at",monthEnd.toISOString()).order("paid_at",{ascending:true})
  ]);
  for(const result of [todayPayments,todayOrders,occupied,kots,monthPayments])if(result.error)throw result.error;
  const today=todayPayments.data||[],sum=rows=>rows.reduce((n,p)=>n+Number(p.amount_paise||0),0);
  $("[data-today-total]").textContent=money(sum(today));
  $("[data-cash-sales]").textContent=money(sum(today.filter(p=>p.method==="cash")));
  $("[data-upi-sales]").textContent=money(sum(today.filter(p=>p.method==="upi")));
  $("[data-today-orders]").textContent=String(todayOrders.count??0);
  $("[data-occupied-tables]").textContent=String(occupied.count??0);
  $("[data-pending-kots]").textContent=String(kots.count??0);
  $("[data-overview-date]").textContent=now.toLocaleDateString("en-IN",{weekday:"short",day:"numeric",month:"short",year:"numeric"});
  monthlyRows=monthPayments.data||[];renderMonth();notice("");
 }catch(error){console.error("Restaurant dashboard load failed",error);notice(error.message||"Could not load restaurant overview. Check your restaurant access and Supabase policies.","error");}
 finally{busy=false;}
}
async function init(){if(!client){notice("Account services are not configured.","error");return;}await loadOverview();}
$("[data-refresh]").addEventListener("click",()=>loadOverview());
$("[data-month-prev]").addEventListener("click",async()=>{monthCursor=new Date(monthCursor.getFullYear(),monthCursor.getMonth()-1,1);await loadOverview();});
$("[data-month-next]").addEventListener("click",async()=>{const next=new Date(monthCursor.getFullYear(),monthCursor.getMonth()+1,1);if(next>new Date(new Date().getFullYear(),new Date().getMonth(),1))return;monthCursor=next;await loadOverview();});
window.addEventListener("funtastik:workspace-refresh",()=>loadOverview());
init().catch(e=>notice(e.message||"Unable to open dashboard.","error"));
})();