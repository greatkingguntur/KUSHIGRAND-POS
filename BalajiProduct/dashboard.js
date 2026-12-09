(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format((Number(n)||0)/100);
let restaurant=null,restaurantRole=null,monthCursor=new Date(new Date().getFullYear(),new Date().getMonth(),1),monthlyRows=[],busy=false;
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
async function loadOverview(){
 if(busy)return;busy=true;notice("Loading live restaurant data…");
 try{
  const {data:sessionData,error:sessionError}=await client.auth.getSession();
  if(sessionError||!sessionData.session){window.location.replace("login.html");return;}
  const user=sessionData.session.user;
  const memberships=await client.from("restaurant_memberships").select("restaurant_id,role").eq("user_id",user.id).eq("status","active");
  if(memberships.error)throw memberships.error;
  const member=memberships.data?.[0];
  if(!member){$("[data-restaurant-name]").textContent="No active restaurant linked";notice("Your account is connected, but no active restaurant membership was found. Open Master POS to complete restaurant setup.");return;}
  const restaurantResult=await client.from("restaurants").select("id,name,timezone,currency_code").eq("id",member.restaurant_id).single();
  if(restaurantResult.error)throw restaurantResult.error;
  restaurant=restaurantResult.data;restaurantRole=member.role;$("[data-restaurant-name]").textContent=restaurant.name;const hospitalityLink=$("[data-open-hospitality]");if(hospitalityLink)hospitalityLink.hidden=!["owner","manager"].includes(restaurantRole);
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

const hospitality={rooms:[],guests:[],reservations:[],editingRoom:null,editingGuest:null};
const hq=s=>root.querySelector(s);
const hmsg=(message,error=false)=>{const el=hq("[data-hospitality-message]");el.textContent=message;el.hidden=!message;el.className="dash-message "+(error?"hospitality-error":"hospitality-status");};
const hinvoke=async(name,body)=>{if(!restaurant?.id)throw new Error("Select an active restaurant first.");const {data,error}=await client.functions.invoke(name,{body:{restaurant_id:restaurant.id,...body}});if(error){let detail="";try{detail=error.context?.json?String((await error.context.json()).error||""):"";}catch{}const messages={hospitality_entitlement_inactive:"Hospitality Management is not enabled for this restaurant. Contact support to activate it.",owner_or_manager_required:"Only restaurant owners and managers can manage Hospitality.",authentication_required:"Your session expired. Please sign in again."};throw new Error(messages[detail]||error.message||"Hospitality request failed.");}if(!data)throw new Error("Hospitality service returned no data.");if(data.error)throw new Error(data.error);return data;};
const hformData=form=>Object.fromEntries(new FormData(form).entries());
const hnode=(tag,text,cls)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=String(text);if(cls)n.className=cls;return n;};
const hbutton=(label,fn)=>{const b=hnode("button",label,"hospitality-action");b.type="button";b.addEventListener("click",fn);return b;};
const hrow=(title,detail,actions)=>{const row=hnode("article",undefined,"hospitality-row"),copy=hnode("div");copy.append(hnode("strong",title),hnode("small",detail));row.append(copy,actions);return row;};
function showHospitalityTab(tab){root.querySelectorAll("[data-hospitality-tab]").forEach(b=>b.setAttribute("aria-selected",String(b.dataset.hospitalityTab===tab)));root.querySelectorAll("[data-hospitality-panel]").forEach(p=>p.hidden=p.dataset.hospitalityPanel!==tab);if(tab==="rooms")void loadRooms();if(tab==="guests")void loadGuests();if(tab==="reservations")void Promise.all([loadRooms(),loadGuests()]).then(()=>loadReservations());}
function resetRoomForm(){hospitality.editingRoom=null;const form=hq("[data-room-form]");form.reset();form.elements.floor_number.value="0";form.elements.capacity.value="2";form.elements.tariff_rupees.value="0";hq("[data-room-form-title]").textContent="Add room";hq("[data-room-cancel]").hidden=true;}
function resetGuestForm(){hospitality.editingGuest=null;hq("[data-guest-form]").reset();hq("[data-guest-form-title]").textContent="Add guest";hq("[data-guest-cancel]").hidden=true;}
async function loadRooms(){try{const result=await hinvoke("hospitality-room-management",{action:"list"});hospitality.rooms=result.rooms||[];renderRooms();populateReservationOptions();}catch(e){hmsg(e.message,true);}}
function renderRooms(){const list=hq("[data-room-list]");list.replaceChildren();if(!hospitality.rooms.length){list.append(hnode("p","No rooms created yet.","restaurant-name"));return;}for(const room of hospitality.rooms){const actions=hnode("div",undefined,"hospitality-actions");actions.append(hbutton("Edit",()=>{hospitality.editingRoom=room.id;const f=hq("[data-room-form]");for(const key of ["room_number","room_name","floor_number","capacity","tariff_basis"])f.elements[key].value=room[key]??"";f.elements.tariff_rupees.value=(Number(room.tariff_paise||0)/100).toFixed(2);f.elements.amenities.value=(room.amenities||[]).join(", ");hq("[data-room-form-title]").textContent="Edit room "+room.room_number;hq("[data-room-cancel]").hidden=false;f.scrollIntoView({behavior:"smooth",block:"center"});}));const status=document.createElement("select");for(const s of ["available","reserved","occupied","cleaning","maintenance","checkout_pending"])status.append(new Option(s.replaceAll("_"," "),s));status.value=room.status;status.setAttribute("aria-label","Status for room "+room.room_number);status.addEventListener("change",async()=>{try{await hinvoke("hospitality-room-management",{action:"set_status",room_id:room.id,status:status.value});hmsg("Room "+room.room_number+" status updated.");await loadRooms();}catch(e){hmsg(e.message,true);await loadRooms();}});actions.append(status,hbutton("Deactivate",async()=>{if(!confirm("Deactivate room "+room.room_number+"?"))return;try{await hinvoke("hospitality-room-management",{action:"deactivate",room_id:room.id});hmsg("Room deactivated.");await loadRooms();}catch(e){hmsg(e.message,true);}}));list.append(hrow("Room "+room.room_number+(room.room_name?" · "+room.room_name:""),"Floor "+room.floor_number+" · "+room.capacity+" guests · ₹"+(Number(room.tariff_paise||0)/100).toFixed(2)+" "+room.tariff_basis.replaceAll("_"," ")+" · "+room.status,actions));}}
async function loadGuests(){try{const result=await hinvoke("hospitality-guest-management",{action:"list",search:hq("[data-guest-search]").value.trim()});hospitality.guests=result.guests||[];renderGuests();populateReservationOptions();}catch(e){hmsg(e.message,true);}}
function renderGuests(){const list=hq("[data-guest-list]");list.replaceChildren();if(!hospitality.guests.length){list.append(hnode("p","No guest profiles found.","restaurant-name"));return;}for(const guest of hospitality.guests){const actions=hnode("div",undefined,"hospitality-actions");actions.append(hbutton("Edit",()=>{hospitality.editingGuest=guest.id;const f=hq("[data-guest-form]");for(const key of ["full_name","mobile_number","email","address"])f.elements[key].value=guest[key]||"";f.elements.notes.value="";hq("[data-guest-form-title]").textContent="Edit guest";hq("[data-guest-cancel]").hidden=false;f.scrollIntoView({behavior:"smooth",block:"center"});}),hbutton("Deactivate",async()=>{if(!confirm("Deactivate guest "+guest.full_name+"?"))return;try{await hinvoke("hospitality-guest-management",{action:"deactivate",guest_id:guest.id});hmsg("Guest profile deactivated.");await loadGuests();}catch(e){hmsg(e.message,true);}}));list.append(hrow(guest.full_name,[guest.mobile_number,guest.email,guest.address].filter(Boolean).join(" · ")||"No contact details",actions));}}
function populateReservationOptions(){const form=hq("[data-reservation-form]");if(!form)return;const room=form.elements.room_id,guest=form.elements.guest_id,oldRoom=room.value,oldGuest=guest.value;room.replaceChildren(new Option("Select room",""));hospitality.rooms.filter(r=>r.status==="available").forEach(r=>room.append(new Option("Room "+r.room_number+" · Floor "+r.floor_number,r.id)));guest.replaceChildren(new Option("Select guest",""));hospitality.guests.forEach(g=>guest.append(new Option(g.full_name+(g.mobile_number?" · "+g.mobile_number:""),g.id)));if([...room.options].some(o=>o.value===oldRoom))room.value=oldRoom;if([...guest.options].some(o=>o.value===oldGuest))guest.value=oldGuest;}
async function loadReservations(){try{const result=await hinvoke("hospitality-room-reservations",{action:"list"});hospitality.reservations=result.reservations||[];const list=hq("[data-reservation-list]");list.replaceChildren();if(!hospitality.reservations.length){list.append(hnode("p","No reservations yet.","restaurant-name"));return;}for(const r of hospitality.reservations){const room=hospitality.rooms.find(x=>x.id===r.room_id);const guest=hospitality.guests.find(x=>x.id===r.primary_guest_id);const actions=hnode("div",undefined,"hospitality-actions");if(["pending","confirmed"].includes(r.status))actions.append(hbutton("Cancel",async()=>{if(!confirm("Cancel reservation "+r.booking_reference+"?"))return;try{await hinvoke("hospitality-room-reservations",{action:"cancel",reservation_id:r.id,reason:"Cancelled from Hospitality dashboard"});hmsg("Reservation cancelled.");await loadReservations();await loadRooms();}catch(e){hmsg(e.message,true);}}));list.append(hrow(r.booking_reference+" · Room "+(room?.room_number||"—"),(guest?.full_name||"Guest")+" · "+new Date(r.check_in_at).toLocaleString()+" → "+new Date(r.check_out_at).toLocaleString()+" · "+r.status.replaceAll("_"," ")+" · "+Number(r.guest_count||1)+" guest(s)",actions));}}catch(e){hmsg(e.message,true);}}
hq("[data-open-hospitality]")?.addEventListener("click",event=>{event.preventDefault();hq("#hospitalityManagement").hidden=false;hq("#hospitalityManagement").scrollIntoView({behavior:"smooth",block:"start"});showHospitalityTab("rooms");});
root.querySelectorAll("[data-hospitality-tab]").forEach(b=>b.addEventListener("click",()=>showHospitalityTab(b.dataset.hospitalityTab)));
hq("[data-hospitality-refresh]")?.addEventListener("click",async()=>{hmsg("Refreshing Hospitality data…");await Promise.all([loadRooms(),loadGuests()]);await loadReservations();});
hq("[data-room-cancel]")?.addEventListener("click",resetRoomForm);hq("[data-guest-cancel]")?.addEventListener("click",resetGuestForm);
hq("[data-room-form]")?.addEventListener("submit",async event=>{event.preventDefault();const form=event.currentTarget,d=hformData(form),rupees=Number(d.tariff_rupees);if(!Number.isFinite(rupees)||rupees<0||Math.round(rupees*100)>Number.MAX_SAFE_INTEGER){hmsg("Enter a valid room tariff.",true);return;}const payload={action:hospitality.editingRoom?"update":"create",room_id:hospitality.editingRoom||undefined,room_number:d.room_number,room_name:d.room_name,floor_number:Number(d.floor_number),capacity:Number(d.capacity),tariff_paise:Math.round(rupees*100),tariff_basis:d.tariff_basis,amenities:d.amenities.split(",").map(x=>x.trim()).filter(Boolean)};try{await hinvoke("hospitality-room-management",payload);hmsg("Room saved successfully.");resetRoomForm();await loadRooms();}catch(e){hmsg(e.message,true);}});
hq("[data-guest-form]")?.addEventListener("submit",async event=>{event.preventDefault();const d=hformData(event.currentTarget);try{await hinvoke("hospitality-guest-management",{action:hospitality.editingGuest?"update":"create",guest_id:hospitality.editingGuest||undefined,...d});hmsg("Guest profile saved successfully.");resetGuestForm();await loadGuests();}catch(e){hmsg(e.message,true);}});
hq("[data-guest-search]")?.addEventListener("input",()=>{clearTimeout(hq("[data-guest-search]")._debounce);hq("[data-guest-search]")._debounce=setTimeout(()=>void loadGuests(),250);});
hq("[data-reservation-form]")?.addEventListener("submit",async event=>{event.preventDefault();const form=event.currentTarget,d=hformData(form),advance=Number(d.advance_rupees||0);if(!Number.isFinite(advance)||advance<0||Math.round(advance*100)>Number.MAX_SAFE_INTEGER){hmsg("Enter a valid advance amount.",true);return;}try{await hinvoke("hospitality-room-reservations",{action:"create",room_id:d.room_id,check_in_at:new Date(d.check_in_at).toISOString(),check_out_at:new Date(d.check_out_at).toISOString(),guest_ids:[d.guest_id],primary_guest_id:d.guest_id,advance_amount_paise:Math.round(advance*100),advance_payment_mode:advance>0?(d.advance_payment_mode||"cash"):null,special_requests:d.special_requests});form.reset();form.elements.advance_rupees.value="0";hmsg("Reservation created successfully.");await loadReservations();await loadRooms();}catch(e){hmsg(e.message,true);}});

async function init(){if(!client){notice("Account services are not configured.","error");return;}await loadOverview();}
$("[data-refresh]").addEventListener("click",()=>loadOverview());
$("[data-month-prev]").addEventListener("click",async()=>{monthCursor=new Date(monthCursor.getFullYear(),monthCursor.getMonth()-1,1);await loadOverview();});
$("[data-month-next]").addEventListener("click",async()=>{const next=new Date(monthCursor.getFullYear(),monthCursor.getMonth()+1,1);if(next>new Date(new Date().getFullYear(),new Date().getMonth(),1))return;monthCursor=next;await loadOverview();});
window.addEventListener("funtastik:workspace-refresh",()=>loadOverview());
init().catch(e=>notice(e.message||"Unable to open dashboard.","error"));
})();