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

async function loadBusinessPortfolio(){
 const list=$("[data-business-profile-list]");if(!list||!client)return;
 try{
  const {data:sessionData,error:sessionError}=await client.auth.getSession();if(sessionError)throw sessionError;if(!sessionData.session)return;
  const memberships=await client.from("restaurant_memberships").select("restaurant_id,role").eq("user_id",sessionData.session.user.id).eq("status","active");
  if(memberships.error)throw memberships.error;const rows=memberships.data||[];
  if(!rows.length){$("[data-portfolio-count]").textContent="No active profiles";$("[data-portfolio-business-count]").textContent="0";list.innerHTML='<p class="chart-empty">No active Restaurant or Hotel profiles are linked to this account.</p>';return;}
  const result=await client.from("restaurants").select("id,name,business_type,status").in("id",rows.map(x=>x.restaurant_id)).eq("status","active");if(result.error)throw result.error;
  const profiles=result.data||[],today=new Date(),start=new Date(today.getFullYear(),today.getMonth(),today.getDate()),end=new Date(today.getFullYear(),today.getMonth(),today.getDate()+1);
  let revenueTotal=0,ordersTotal=0,roomsOccupied=0;
  const cards=await Promise.all(profiles.map(async p=>{
   const hotel=p.business_type==="hotel";
   const [payments,orders,tables]=await Promise.all([
    client.from("payment_transactions").select("amount_paise").eq("restaurant_id",p.id).eq("status","paid").gte("paid_at",start.toISOString()).lt("paid_at",end.toISOString()),
    hotel?Promise.resolve({count:0,error:null}):client.from("restaurant_orders").select("id",{count:"exact",head:true}).eq("restaurant_id",p.id).gte("created_at",start.toISOString()).lt("created_at",end.toISOString()).neq("status","cancelled"),
    hotel?Promise.resolve({count:0,error:null}):client.from("dining_tables").select("id",{count:"exact",head:true}).eq("restaurant_id",p.id).eq("status","occupied")
   ]);
   for(const q of [payments,orders,tables])if(q.error)throw q.error;
   const revenue=(payments.data||[]).reduce((n,x)=>n+Number(x.amount_paise||0),0);let occupied=Number(tables.count||0),rooms=0,arrivals=0;
   if(hotel){try{
    const rr=await client.functions.invoke("hospitality-room-management",{body:{restaurant_id:p.id,action:"list"}});if(rr.error)throw rr.error;
    const roomRows=rr.data?.rooms||[];rooms=roomRows.filter(x=>x.is_active!==false).length;occupied=roomRows.filter(x=>x.status==="occupied").length;
    const br=await client.functions.invoke("hospitality-room-reservations",{body:{restaurant_id:p.id,action:"list"}});if(br.error)throw br.error;
    arrivals=(br.data?.reservations||[]).filter(x=>x.status==="confirmed"&&new Date(x.check_in_at)>=start&&new Date(x.check_in_at)<end).length;
   }catch(e){console.warn("Hotel overview data unavailable",p.id,e);}}
   revenueTotal+=revenue;ordersTotal+=Number(orders.count||0);if(hotel)roomsOccupied+=occupied;
   return {p,hotel,revenue,orders:Number(orders.count||0),occupied,rooms,arrivals};
  }));
  $("[data-portfolio-count]").textContent=profiles.length+" active profile"+(profiles.length===1?"":"s");$("[data-portfolio-business-count]").textContent=String(profiles.length);$("[data-portfolio-revenue]").textContent=money(revenueTotal);$("[data-portfolio-orders]").textContent=String(ordersTotal);$("[data-portfolio-occupied]").textContent=String(roomsOccupied);
  list.innerHTML=cards.map(x=>'<article class="workspace-tile"><span class="tile-icon">'+(x.hotel?"🏨":"🍽️")+'</span><strong>'+esc(x.p.name)+'</strong><span>'+(x.hotel?"Hotel":"Restaurant")+' · '+esc(money(x.revenue))+' collected today</span><small>'+(x.hotel?x.occupied+" / "+x.rooms+" rooms occupied · "+x.arrivals+" arrivals today":x.orders+" orders today · "+x.occupied+" tables occupied")+'</small></article>').join("");
  $("[data-portfolio-note]").textContent="Combined collections use recorded paid transactions. Restaurant orders/tables and hotel room occupancy are shown separately. Operational data remains isolated by business profile.";
 }catch(e){console.error("Business portfolio overview failed",e);$("[data-portfolio-count]").textContent="Unable to load";list.innerHTML='<p class="chart-empty">'+esc(e.message||"Could not load business profiles.")+'</p>';}
}

async function loadOverview(){
 if(busy)return;busy=true;notice("Loading live restaurant data…");
 try{
  const {data:sessionData,error:sessionError}=await client.auth.getSession();
  if(sessionError||!sessionData.session){window.location.replace("login.html");return;}
  const user=sessionData.session.user;
  const memberships=await client.from("restaurant_memberships").select("restaurant_id,role").eq("user_id",user.id).eq("status","active");
  if(memberships.error)throw memberships.error;
  const memberRows=memberships.data||[];
  if(!memberRows.length){$("[data-restaurant-name]").textContent="No active business profile linked";notice("Your account is connected, but no active business profile membership was found. Create or link a Restaurant or Hotel profile in Master POS.");return;}
  const profileResult=await client.from("restaurants").select("id,name,timezone,currency_code,business_type").in("id",memberRows.map(x=>x.restaurant_id));
  if(profileResult.error)throw profileResult.error;
  const profiles=profileResult.data||[];
  const restaurantMember=memberRows.find(m=>profiles.some(p=>p.id===m.restaurant_id&&p.business_type!=="hotel"))||memberRows[0];
  const member=restaurantMember,restaurantResult={data:profiles.find(p=>p.id===member.restaurant_id),error:null};
  if(!restaurantResult.data)throw new Error("The active business profile could not be loaded.");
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
const hinvoke=async(name,body)=>{if(!restaurant?.id)throw new Error("Select an active restaurant first.");const {data,error}=await client.functions.invoke(name,{body:{restaurant_id:restaurant.id,...body}});if(error){let detail="";try{const response=error.context;if(response&&typeof response.json==="function"){const payload=await response.json();detail=String(payload?.error||payload?.message||"");}}catch{}const status=error.context?.status;const messages={hospitality_entitlement_inactive:"Hospitality Management is not enabled for this restaurant. Contact support to activate it.",owner_or_manager_required:"Only restaurant owners and managers can manage Hospitality.",authentication_required:"Your session expired. Please sign in again.",invalid_session:"Your session expired. Please sign in again."};const friendly=messages[detail];if(friendly)throw new Error(friendly);const diagnostic=[error.message||"Hospitality request failed",status?"HTTP "+status:"",detail].filter(Boolean).join(" — ");throw new Error(diagnostic+" (Function: "+name+"). Check the browser Network request and Supabase Edge Function logs if this is a network/CORS failure.");}if(!data)throw new Error("Hospitality service returned no data from "+name+".");if(data.error)throw new Error(data.error+" (Function: "+name+").");return data;};
const hformData=form=>Object.fromEntries(new FormData(form).entries());
const hnode=(tag,text,cls)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=String(text);if(cls)n.className=cls;return n;};
const hbutton=(label,fn)=>{const b=hnode("button",label,"hospitality-action");b.type="button";b.addEventListener("click",fn);return b;};
const hrow=(title,detail,actions)=>{const row=hnode("article",undefined,"hospitality-row"),copy=hnode("div");copy.append(hnode("strong",title),hnode("small",detail));row.append(copy,actions);return row;};
function showHospitalityTab(tab){root.querySelectorAll("[data-hospitality-tab]").forEach(b=>b.setAttribute("aria-selected",String(b.dataset.hospitalityTab===tab)));root.querySelectorAll("[data-hospitality-panel]").forEach(p=>p.hidden=p.dataset.hospitalityPanel!==tab);if(tab==="rooms")void loadRooms();if(tab==="guests")void loadGuests();if(tab==="reservations")void Promise.all([loadRooms(),loadGuests()]).then(()=>loadReservations());}
function resetRoomForm(){hospitality.editingRoom=null;const form=hq("[data-room-form]");form.reset();form.elements.floor_number.value="0";form.elements.capacity.value="2";form.elements.tariff_rupees.value="0";hq("[data-room-form-title]").textContent="Add room";hq("[data-room-cancel]").hidden=true;}
function resetGuestForm(){hospitality.editingGuest=null;hq("[data-guest-form]").reset();hq("[data-guest-form-title]").textContent="Add guest";hq("[data-guest-cancel]").hidden=true;}
async function loadRooms(){try{const result=await hinvoke("hospitality-room-management",{action:"list"});hospitality.rooms=result.rooms||[];renderRooms();populateReservationOptions();}catch(e){hmsg(e.message,true);}}
function renderRooms(){const list=hq("[data-room-list]");list.replaceChildren();if(!hospitality.rooms.length){list.append(hnode("p","No rooms created yet.","restaurant-name"));return;}for(const room of hospitality.rooms){const actions=hnode("div",undefined,"hospitality-actions");actions.append(hbutton("Edit",()=>{hospitality.editingRoom=room.id;const f=hq("[data-room-form]");for(const key of ["room_number","room_name","floor_number","capacity","tariff_basis"])f.elements[key].value=room[key]??"";f.elements.tariff_rupees.value=(Number(room.tariff_paise||0)/100).toFixed(2);f.elements.amenities.value=(room.amenities||[]).join(", ");hq("[data-room-form-title]").textContent="Edit room "+room.room_number;hq("[data-room-cancel]").hidden=false;f.scrollIntoView({behavior:"smooth",block:"center"});}));const status=document.createElement("select");for(const s of ["available","reserved","occupied","cleaning","maintenance","checkout_pending"])status.append(new Option(s.replaceAll("_"," "),s));status.value=room.status;status.setAttribute("aria-label","Status for room "+room.room_number);status.addEventListener("change",async()=>{try{await hinvoke("hospitality-room-management",{action:"set_status",room_id:room.id,status:status.value});hmsg("Room "+room.room_number+" status updated.");await loadRooms();}catch(e){hmsg(e.message,true);await loadRooms();}});const remove=hbutton("Delete",async()=>{if(!["available","maintenance"].includes(room.status)){hmsg("Check out the guest, finish housekeeping and set this room to Available before deleting it.",true);return;}if(!confirm("Delete Room "+room.room_number+" from active inventory? Historical guest and booking records will be retained."))return;remove.disabled=true;try{await hinvoke("hospitality-room-management",{action:"deactivate",room_id:room.id});hmsg("Room deleted from active inventory. Historical records are retained.");await loadRooms();}catch(e){hmsg(e.message,true);}finally{remove.disabled=false;}});remove.disabled=!["available","maintenance"].includes(room.status);actions.append(status,remove);list.append(hrow("Room "+room.room_number+(room.room_name?" · "+room.room_name:""),"Floor "+room.floor_number+" · "+room.capacity+" guests · ₹"+(Number(room.tariff_paise||0)/100).toFixed(2)+" "+room.tariff_basis.replaceAll("_"," ")+" · "+room.status,actions));}}
async function loadGuests(){try{const result=await hinvoke("hospitality-guest-management",{action:"list",search:hq("[data-guest-search]").value.trim()});hospitality.guests=result.guests||[];renderGuests();populateReservationOptions();}catch(e){hmsg(e.message,true);}}
function renderGuests(){const list=hq("[data-guest-list]");list.replaceChildren();if(!hospitality.guests.length){list.append(hnode("p","No guest profiles found.","restaurant-name"));return;}for(const guest of hospitality.guests){const actions=hnode("div",undefined,"hospitality-actions");actions.append(hbutton("Edit",()=>{hospitality.editingGuest=guest.id;const f=hq("[data-guest-form]");for(const key of ["full_name","mobile_number","email","address"])f.elements[key].value=guest[key]||"";f.elements.notes.value="";hq("[data-guest-form-title]").textContent="Edit guest";hq("[data-guest-cancel]").hidden=false;f.scrollIntoView({behavior:"smooth",block:"center"});}),hbutton("Deactivate",async()=>{if(!confirm("Deactivate guest "+guest.full_name+"?"))return;try{await hinvoke("hospitality-guest-management",{action:"deactivate",guest_id:guest.id});hmsg("Guest profile deactivated.");await loadGuests();}catch(e){hmsg(e.message,true);}}));list.append(hrow(guest.full_name,[guest.mobile_number,guest.email,guest.address].filter(Boolean).join(" · ")||"No contact details",actions));}}
function populateReservationOptions(){const form=hq("[data-reservation-form]");if(!form)return;const room=form.elements.room_id,guest=form.elements.guest_id,oldRoom=room.value,oldGuest=guest.value;room.replaceChildren(new Option("Select room",""));hospitality.rooms.filter(r=>r.status==="available").forEach(r=>room.append(new Option("Room "+r.room_number+" · Floor "+r.floor_number,r.id)));guest.replaceChildren(new Option("Select guest",""));hospitality.guests.forEach(g=>guest.append(new Option(g.full_name+(g.mobile_number?" · "+g.mobile_number:""),g.id)));if([...room.options].some(o=>o.value===oldRoom))room.value=oldRoom;if([...guest.options].some(o=>o.value===oldGuest))guest.value=oldGuest;}
function hmsDate(value){const d=new Date(value);return Number.isNaN(d.valueOf())?"—":d.toLocaleDateString("en-IN",{day:"numeric",month:"short",year:"numeric"});}
function hmsDuration(start,end){const ms=new Date(end)-new Date(start);return Number.isFinite(ms)&&ms>0?Math.ceil(ms/86400000)+" days":"—";}
async function loadReservations(){try{const result=await hinvoke("hospitality-room-reservations",{action:"list"});hospitality.reservations=result.reservations||[];renderReservations();}catch(e){hmsg(e.message,true);}}
function renderReservations(){const list=hq("[data-reservation-list]");list.replaceChildren();const term=(hq("[data-booking-search]")?.value||"").trim().toLowerCase();const rows=hospitality.reservations.filter(r=>{const room=hospitality.rooms.find(x=>x.id===r.room_id);const guest=hospitality.guests.find(x=>x.id===r.primary_guest_id);return !term||[r.booking_reference,room?.room_number,room?.room_name,guest?.full_name,guest?.mobile_number,r.status].some(v=>String(v||"").toLowerCase().includes(term));});if(!rows.length){list.append(hnode("div",hospitality.reservations.length?"No bookings match your search.":"No bookings yet. Select New booking to create the first reservation.","hms-empty"));return;}const wrap=hnode("table",undefined,"hms-booking-table"),thead=document.createElement("thead"),headRow=document.createElement("tr");["Customer / Booking","Room","Check-in","Check-out","Duration","Guests","Advance received","Booking status","Actions"].forEach(label=>headRow.append(hnode("th",label)));thead.append(headRow);const tbody=document.createElement("tbody");for(const r of rows){const room=hospitality.rooms.find(x=>x.id===r.room_id);const guest=hospitality.guests.find(x=>x.id===r.primary_guest_id);const tr=document.createElement("tr");const customer=document.createElement("td");customer.append(hnode("strong",guest?.full_name||"Guest"),hnode("div",r.booking_reference,"muted"));const roomCell=hnode("td","Room "+(room?.room_number||"—"));const checkIn=hnode("td",hmsDate(r.check_in_at));const checkOut=hnode("td",hmsDate(r.check_out_at));const duration=hnode("td",hmsDuration(r.check_in_at,r.check_out_at));const guests=hnode("td",String(r.guest_count||1));const advance=hnode("td","₹"+(Number(r.advance_amount_paise||0)/100).toFixed(2));const statusCell=document.createElement("td");const pill=hnode("span",r.status.replaceAll("_"," "),"hms-status-pill");pill.dataset.status=r.status;statusCell.append(pill);const actionCell=document.createElement("td"),actions=hnode("div",undefined,"hms-table-actions");if(r.status==="confirmed"){actions.append((()=>{const b=hbutton("Check in",async()=>{if(!confirm("Check in "+(guest?.full_name||"this guest")+" to Room "+(room?.room_number||"")+"?"))return;b.disabled=true;try{await hinvoke("hospitality-room-reservations",{action:"check_in",reservation_id:r.id});hmsg("Guest checked in. Room status is now Occupied.");await Promise.all([loadReservations(),loadRooms()]);}catch(e){hmsg(e.message,true);}finally{b.disabled=false;}});b.classList.add("primary");return b;})());}else if(r.status==="checked_in"&&r.stay?.id){actions.append((()=>{const b=hbutton("Check out",async()=>{if(!confirm("Check out "+(guest?.full_name||"this guest")+"? The room will move to Cleaning and a housekeeping task will be created."))return;b.disabled=true;try{await hinvoke("hospitality-room-reservations",{action:"check_out",stay_id:r.stay.id});hmsg("Guest checked out. Room moved to Cleaning and housekeeping was notified.");await Promise.all([loadReservations(),loadRooms()]);}catch(e){hmsg(e.message,true);}finally{b.disabled=false;}});b.classList.add("primary");return b;})());}if(["pending","confirmed"].includes(r.status))actions.append(hbutton("Cancel",async()=>{if(!confirm("Cancel reservation "+r.booking_reference+"?"))return;try{await hinvoke("hospitality-room-reservations",{action:"cancel",reservation_id:r.id,reason:"Cancelled from Hospitality dashboard"});hmsg("Reservation cancelled.");await Promise.all([loadReservations(),loadRooms()]);}catch(e){hmsg(e.message,true);}}));actionCell.append(actions);[customer,roomCell,checkIn,checkOut,duration,guests,advance,statusCell,actionCell].forEach(td=>tr.append(td));tbody.append(tr);}wrap.append(thead,tbody);list.append(wrap);}
hq("[data-hms-dashboard]")?.addEventListener("click",()=>{window.location.href="dashboard.html";});
hq("[data-new-booking]")?.addEventListener("click",()=>{const card=hq("[data-reservation-form-card]");card.hidden=!card.hidden;if(!card.hidden)card.scrollIntoView({behavior:"smooth",block:"start"});});
hq("[data-booking-search]")?.addEventListener("input",renderReservations);
hq("[data-hms-coming-soon]")?.setAttribute("disabled","disabled");
hq("[data-open-hospitality]")?.addEventListener("click",event=>{event.preventDefault();hq("#hospitalityManagement").hidden=false;hq("#hospitalityManagement").scrollIntoView({behavior:"smooth",block:"start"});showHospitalityTab("rooms");});
root.querySelectorAll("[data-hospitality-tab]").forEach(b=>b.addEventListener("click",()=>{root.querySelectorAll("[data-hospitality-tab]").forEach(x=>x.removeAttribute("aria-current"));b.setAttribute("aria-current","page");showHospitalityTab(b.dataset.hospitalityTab);}));
hq("[data-hospitality-refresh]")?.addEventListener("click",async()=>{hmsg("Refreshing Hospitality data…");await Promise.all([loadRooms(),loadGuests()]);await loadReservations();});
hq("[data-room-cancel]")?.addEventListener("click",resetRoomForm);hq("[data-guest-cancel]")?.addEventListener("click",resetGuestForm);
hq("[data-room-form]")?.addEventListener("submit",async event=>{event.preventDefault();const form=event.currentTarget,d=hformData(form),rupees=Number(d.tariff_rupees);if(!Number.isFinite(rupees)||rupees<0||Math.round(rupees*100)>Number.MAX_SAFE_INTEGER){hmsg("Enter a valid room tariff.",true);return;}const payload={action:hospitality.editingRoom?"update":"create",room_id:hospitality.editingRoom||undefined,room_number:d.room_number,room_name:d.room_name,floor_number:Number(d.floor_number),capacity:Number(d.capacity),tariff_paise:Math.round(rupees*100),tariff_basis:d.tariff_basis,amenities:d.amenities.split(",").map(x=>x.trim()).filter(Boolean)};try{await hinvoke("hospitality-room-management",payload);hmsg("Room saved successfully.");resetRoomForm();await loadRooms();}catch(e){hmsg(e.message,true);}});
hq("[data-guest-form]")?.addEventListener("submit",async event=>{event.preventDefault();const d=hformData(event.currentTarget);try{await hinvoke("hospitality-guest-management",{action:hospitality.editingGuest?"update":"create",guest_id:hospitality.editingGuest||undefined,...d});hmsg("Guest profile saved successfully.");resetGuestForm();await loadGuests();}catch(e){hmsg(e.message,true);}});
hq("[data-guest-search]")?.addEventListener("input",()=>{clearTimeout(hq("[data-guest-search]")._debounce);hq("[data-guest-search]")._debounce=setTimeout(()=>void loadGuests(),250);});
showHospitalityTab("reservations");
hq("[data-reservation-form]")?.addEventListener("submit",async event=>{event.preventDefault();const form=event.currentTarget,d=hformData(form),advance=Number(d.advance_rupees||0);if(!Number.isFinite(advance)||advance<0||Math.round(advance*100)>Number.MAX_SAFE_INTEGER){hmsg("Enter a valid advance amount.",true);return;}try{await hinvoke("hospitality-room-reservations",{action:"create",room_id:d.room_id,check_in_at:new Date(d.check_in_at).toISOString(),check_out_at:new Date(d.check_out_at).toISOString(),guest_ids:[d.guest_id],primary_guest_id:d.guest_id,advance_amount_paise:Math.round(advance*100),advance_payment_mode:advance>0?(d.advance_payment_mode||"cash"):null,special_requests:d.special_requests});form.reset();form.elements.advance_rupees.value="0";hmsg("Reservation created successfully.");await loadReservations();await loadRooms();}catch(e){hmsg(e.message,true);}});

async function loadHospitalityRestaurantContext(){
 const {data:sessionData,error:sessionError}=await client.auth.getSession();
 if(sessionError)throw sessionError;
 if(!sessionData.session){window.location.replace("login.html");return false;}
 const user=sessionData.session.user;
 const membershipsResult=await client.from("restaurant_memberships").select("restaurant_id,role").eq("user_id",user.id).eq("status","active").in("role",["owner","manager"]).order("created_at",{ascending:true});
 if(membershipsResult.error)throw membershipsResult.error;
 const member=membershipsResult.data?.[0];
 if(!member){hmsg("No active hotel membership found for "+(user.email||"this account")+". Verify the restaurant_memberships row for this Google user.",true);return false;}
 const restaurantResult=await client.from("restaurants").select("id,name,timezone,currency_code").eq("id",member.restaurant_id).eq("status","active").single();
 if(restaurantResult.error)throw restaurantResult.error;
 restaurant=restaurantResult.data;restaurantRole=member.role;
 const name=hq("[data-hotel-overview-name]");if(name)name.textContent=restaurant.name;
 hmsg("Connected to "+restaurant.name+".");return true;
}
async function init(){
 if(!client){notice("Account services are not configured.","error");return;}
 try{
  if(root.hasAttribute("data-hospitality-page")){
   if(await loadHospitalityRestaurantContext())showHospitalityTab("reservations");
   return;
  }
  await loadOverview();
  await loadBusinessPortfolio();
 }catch(error){console.error("Dashboard initialization failed",error);if(root.hasAttribute("data-hospitality-page"))hmsg(error.message||"Unable to load hotel account.",true);else notice(error.message||"Unable to open dashboard.","error");}
}
$("[data-refresh]")?.addEventListener("click",()=>loadOverview());
$("[data-month-prev]")?.addEventListener("click",async()=>{monthCursor=new Date(monthCursor.getFullYear(),monthCursor.getMonth()-1,1);await loadOverview();});
$("[data-month-next]")?.addEventListener("click",async()=>{const next=new Date(monthCursor.getFullYear(),monthCursor.getMonth()+1,1);if(next>new Date(new Date().getFullYear(),new Date().getMonth(),1))return;monthCursor=next;await loadOverview();});
window.addEventListener("funtastik:workspace-refresh",()=>loadOverview());
init().catch(e=>notice(e.message||"Unable to open dashboard.","error"));
})();