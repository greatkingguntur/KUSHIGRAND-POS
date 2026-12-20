(function(){
"use strict";
const root=document.querySelector("[data-hotel-overview]");
if(!root)return;
const client=window.funtastikDashboardClient;
const $=selector=>root.querySelector(selector);
const money=paise=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format((Number(paise)||0)/100);
let restaurantId=null,monthCursor=new Date(new Date().getFullYear(),new Date().getMonth(),1),reservations=[],rooms=[],loading=false;
const dateKey=date=>[date.getFullYear(),String(date.getMonth()+1).padStart(2,"0"),String(date.getDate()).padStart(2,"0")].join("-");
function message(text,error=false){const node=$("[data-hotel-overview-message]");node.textContent=text;node.hidden=!text;node.dataset.kind=error?"error":"info";}
function render(){
 const year=monthCursor.getFullYear(),month=monthCursor.getMonth(),first=new Date(year,month,1),days=new Date(year,month+1,0).getDate();
 const title=$("[data-hotel-calendar-title]"),calendar=$("[data-hotel-calendar]"),chart=$("[data-hotel-month-chart]");
 title.textContent=first.toLocaleDateString("en-IN",{month:"long",year:"numeric"});
 const totals=new Map();
 for(const booking of reservations){const amount=Number(booking.advance_amount_paise||0);if(!amount||!booking.created_at)continue;const key=dateKey(new Date(booking.created_at));if(key.startsWith(year+"-"+String(month+1).padStart(2,"0")+"-"))totals.set(key,(totals.get(key)||0)+amount);}
 const values=Array.from({length:days},(_,i)=>totals.get(dateKey(new Date(year,month,i+1)))||0),max=Math.max(1,...values);
 chart.innerHTML=values.map((amount,i)=>'<div class="chart-day" title="'+(i+1)+': '+money(amount)+'"><div class="chart-bar" style="height:'+Math.max(amount?3:1,Math.round(amount/max*100))+'%"></div><span>'+((i===0||i===days-1||(i+1)%5===0)?i+1:"")+'</span></div>').join("");
 const total=values.reduce((sum,value)=>sum+value,0);$("[data-hotel-month-total]").textContent="Recorded advances this month: "+money(total);
 const weekdays=["Sun","Mon","Tue","Wed","Thu","Fri","Sat"];calendar.innerHTML=weekdays.map(day=>'<div class="calendar-weekday">'+day+'</div>').join("");
 for(let i=0;i<first.getDay();i++)calendar.insertAdjacentHTML("beforeend",'<div class="calendar-day empty"></div>');
 for(let day=1;day<=days;day++){const key=dateKey(new Date(year,month,day)),amount=totals.get(key)||0,today=key===dateKey(new Date());calendar.insertAdjacentHTML("beforeend",'<div class="calendar-day '+(today?"today":"")+'"><span class="day-number">'+day+'</span>'+(amount?'<span class="day-sales">'+money(amount)+'</span>':'')+'</div>');}
 $("[data-hotel-calendar-total]").textContent="Daily totals are advances recorded on booking creation.";
}
async function invoke(name,body){const {data,error}=await client.functions.invoke(name,{body:{restaurant_id:restaurantId,...body}});if(error){let detail="";try{const payload=await error.context?.json?.();detail=payload?.error||payload?.message||"";}catch{}throw new Error([error.message, error.context?.status?"HTTP "+error.context.status:"",detail].filter(Boolean).join(" — "));}if(!data||data.error)throw new Error(data?.error||"No data returned from "+name);return data;}
async function refresh(){
 if(loading)return;loading=true;message("Loading hotel sales data…");
 try{
  if(!client)throw new Error("Account services are not configured. Refresh the page and sign in again.");
  const {data:sessionData,error:sessionError}=await client.auth.getSession();if(sessionError)throw sessionError;if(!sessionData.session){window.location.replace("login.html");return;}
  const {data:memberships,error:membershipError}=await client.from("restaurant_memberships").select("restaurant_id,role,restaurants!inner(name,status)").eq("user_id",sessionData.session.user.id).eq("status","active");
  if(membershipError)throw membershipError;const membership=await FuntastikAccess.enter(client,sessionData.session.user,memberships);if(!membership)throw new Error("Select an active hotel profile first. Create or activate the Kushi Grand restaurant membership.");
  restaurantId=membership.restaurant_id;
  const {data:hotel,error:hotelError}=await client.from("restaurants").select("name").eq("id",restaurantId).single();if(hotelError)throw hotelError;
  const [bookingData,roomData]=await Promise.all([invoke("hospitality-room-reservations",{action:"list"}),invoke("hospitality-room-management",{action:"list"})]);
  reservations=bookingData.reservations||[];rooms=roomData.rooms||[];
  const now=new Date(),today=dateKey(now),todayBookings=reservations.filter(item=>item.created_at&&dateKey(new Date(item.created_at))===today);
  const advances=todayBookings.reduce((sum,item)=>sum+Number(item.advance_amount_paise||0),0);
  const checkins=reservations.filter(item=>item.stay?.actual_check_in_at&&dateKey(new Date(item.stay.actual_check_in_at))===today).length;
  $("[data-hotel-overview-name]").textContent=hotel.name||"Hotel";
  $("[data-hotel-overview-date]").textContent=now.toLocaleDateString("en-IN",{weekday:"short",day:"numeric",month:"short",year:"numeric"});
  $("[data-hotel-today-advance]").textContent=money(advances);
  $("[data-hotel-today-bookings]").textContent=String(todayBookings.length);
  $("[data-hotel-occupied-rooms]").textContent=String(rooms.filter(room=>room.status==="occupied").length);
  $("[data-hotel-today-checkins]").textContent=String(checkins);
  render();message("");
 }catch(error){console.error("Hotel sales overview failed",error);message(error.message||"Unable to load hotel sales overview.",true);}
 finally{loading=false;}
}
$("[data-hotel-overview-refresh]")?.addEventListener("click",refresh);
$("[data-hotel-month-prev]")?.addEventListener("click",()=>{monthCursor=new Date(monthCursor.getFullYear(),monthCursor.getMonth()-1,1);render();});
$("[data-hotel-month-next]")?.addEventListener("click",()=>{const next=new Date(monthCursor.getFullYear(),monthCursor.getMonth()+1,1);if(next>new Date(new Date().getFullYear(),new Date().getMonth(),1))return;monthCursor=next;render();});
window.addEventListener("funtastik:workspace-refresh",refresh);
refresh();
})();