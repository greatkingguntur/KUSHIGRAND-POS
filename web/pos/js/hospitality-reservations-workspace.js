import { callHospitalityReservations } from "./hospitality-reservation-api.js";
import { validateActualCheckoutTime } from "./hospitality-stay-policy.js";

const el=(tag,text,className)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(className)n.className=className;return n;};
const field=(labelText,control)=>{const wrap=el("label",undefined,"field");wrap.append(el("span",labelText),control);return wrap;};
const dateValue=(date)=>{const d=new Date(date);return Number.isNaN(d.valueOf())?"—":d.toLocaleString();};
const toLocalInput=(value)=>{const d=new Date(value);if(Number.isNaN(d.valueOf()))return "";const local=new Date(d.getTime()-d.getTimezoneOffset()*60000);return local.toISOString().slice(0,16);};
const currentLocalInput=()=>toLocalInput(new Date().toISOString());
const money=(paise)=>"₹"+(Number(paise||0)/100).toFixed(2);
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export async function mountHospitalityReservationsEntry({client,restaurant}){
 if(!client||!uuid.test(String(restaurant?.id||"")))throw new Error("Hospitality reservations require an authenticated restaurant.");
 if(!["owner","manager"].includes(restaurant.role))return ()=>{};
 const master=document.querySelector("#masterWorkspace");
 const grid=master?.querySelector(".workspace-grid");
 if(!grid)throw new Error("Master POS workspace is unavailable.");
 const tile=el("button","Hospitality · Reservations","secondary");
 tile.type="button";tile.style.width="100%";tile.style.textAlign="left";
 const tileCard=el("div",undefined,"workspace");tileCard.append(el("strong","Hospitality Reservations"),el("span","Room bookings, availability and guest allocation"),tile);grid.append(tileCard);
 const section=el("section");section.id="hospitalityReservationsWorkspace";section.className="card hidden";
 const heading=el("div",undefined,"row between");const title=el("div");title.append(el("div","HOSPITALITY MANAGEMENT","eyebrow"),el("h1",restaurant.name+" · Room Reservations"),el("p","Manage room availability, guest bookings and venue-collected advances."));const close=el("button","Back to Master POS","secondary");close.type="button";heading.append(title,close);section.append(heading);
 const message=el("div",undefined,"notice");message.setAttribute("aria-live","polite");section.append(message);
 const toolbar=el("div",undefined,"row");const from=document.createElement("input");from.type="date";const to=document.createElement("input");to.type="date";const status=document.createElement("select");const roomFilter=document.createElement("select");roomFilter.append(new Option("All rooms",""));const search=document.createElement("input");search.type="search";search.placeholder="Booking reference";search.maxLength=60;for(const [value,label] of [["","All statuses"],["pending","Pending"],["confirmed","Confirmed"],["cancelled","Cancelled"],["checked_in","Checked in"],["checked_out","Checked out"],["no_show","No show"]])status.append(new Option(label,value));toolbar.append(field("From",from),field("To",to),field("Status",status),field("Room",roomFilter),field("Booking reference",search));const refresh=el("button","Refresh","secondary");refresh.type="button";toolbar.append(refresh);section.append(toolbar);
 const formCard=el("div",undefined,"workspace");formCard.append(el("h2","Create room reservation"));const form=document.createElement("form");form.id="hospitalityReservationForm";
 const room=document.createElement("select");room.required=true;
 const checkIn=document.createElement("input");checkIn.type="datetime-local";checkIn.required=true;
 const checkOut=document.createElement("input");checkOut.type="datetime-local";checkOut.required=true;
 const guests=document.createElement("select");guests.multiple=true;guests.required=true;guests.size=4;
 const primary=document.createElement("select");primary.required=true;
 const advance=document.createElement("input");advance.type="number";advance.min="0";advance.step="0.01";advance.value="0";
 const paymentMode=document.createElement("select");for(const [value,label] of [["","No advance"],["cash","Cash"],["upi","UPI"],["card","Card machine"]])paymentMode.append(new Option(label,value));
 const requests=document.createElement("input");requests.maxLength=2000;
 const availability=el("div","Choose a room and dates to check availability.","notice");
 const submit=el("button","Create reservation");submit.type="submit";
 form.append(field("Room",room),field("Check-in",checkIn),field("Check-out",checkOut),field("Guests (select multiple)",guests),field("Primary guest",primary),field("Advance amount (₹)",advance),field("Advance collected by",paymentMode),field("Special requests",requests),availability,submit);formCard.append(form);section.append(formCard);
 const listCard=el("div",undefined,"workspace");
 const calendarHeading=el("div",undefined,"row between");const monthLabel=el("h2","Reservation calendar");const monthActions=el("div",undefined,"row");const previousMonth=el("button","Previous","secondary");previousMonth.type="button";const nextMonth=el("button","Next","secondary");nextMonth.type="button";monthActions.append(previousMonth,monthLabel,nextMonth);calendarHeading.append(el("span",""),monthActions);listCard.append(calendarHeading);
 const calendar=el("div");calendar.style.display="grid";calendar.style.gridTemplateColumns="repeat(7,minmax(0,1fr))";calendar.style.gap="6px";listCard.append(calendar,el("h2","Bookings"));const list=el("div");listCard.append(list);section.append(listCard);master.after(section);
 const state={rooms:[],guestRows:[],reservations:[],disposed:false,loading:false,month:new Date(new Date().getFullYear(),new Date().getMonth(),1)};
 const setMessage=(text,type="notice")=>{message.className=type;message.textContent=text;};
 const invoke=async(name,body)=>{const {data,error}=await client.functions.invoke(name,{body:{restaurant_id:restaurant.id,...body}});if(error)throw error;if(!data)throw new Error("The Hospitality service returned no data.");if(data.error)throw new Error(data.error);return data;};
 const updatePrimary=()=>{const chosen=[...guests.selectedOptions].map(o=>o.value);const old=primary.value;primary.replaceChildren();for(const id of chosen){const g=state.guestRows.find(x=>x.id===id);if(g)primary.append(new Option(g.full_name,id));}if(chosen.includes(old))primary.value=old;};
 const selectedRoom=()=>state.rooms.find(x=>x.id===room.value);
 const checkAvailability=async()=>{
  if(!room.value||!checkIn.value||!checkOut.value)return;
  try{const result=await callHospitalityReservations({client,restaurantId:restaurant.id,action:"availability",room_id:room.value,check_in_at:new Date(checkIn.value).toISOString(),check_out_at:new Date(checkOut.value).toISOString()});availability.className=result.available?"success":"error";availability.textContent=result.available?"Room is available for the selected period.":(result.reason||"Room is not available for this period.");}
  catch(error){availability.className="error";availability.textContent=error.message||"Unable to check room availability.";}
 };
 const render=()=>{
  calendar.replaceChildren();
  monthLabel.textContent=state.month.toLocaleDateString(undefined,{month:"long",year:"numeric"});
  for(const weekday of ["Sun","Mon","Tue","Wed","Thu","Fri","Sat"]){const cell=el("div",weekday,"muted");cell.style.textAlign="center";cell.style.fontWeight="700";calendar.append(cell);}
  const firstDay=new Date(state.month.getFullYear(),state.month.getMonth(),1).getDay();
  const daysInMonth=new Date(state.month.getFullYear(),state.month.getMonth()+1,0).getDate();
  for(let i=0;i<firstDay;i++){const blank=el("div");blank.style.minHeight="72px";calendar.append(blank);}
  for(let day=1;day<=daysInMonth;day++){
   const date=new Date(state.month.getFullYear(),state.month.getMonth(),day);
   const dayReservations=state.reservations.filter(r=>{const start=new Date(r.check_in_at),end=new Date(r.check_out_at);return date>=new Date(start.getFullYear(),start.getMonth(),start.getDate())&&date<new Date(end.getFullYear(),end.getMonth(),end.getDate());});
   const cell=el("button",undefined,"secondary");cell.type="button";cell.style.minHeight="72px";cell.style.padding="7px";cell.style.display="flex";cell.style.flexDirection="column";cell.style.alignItems="flex-start";cell.style.justifyContent="space-between";cell.append(el("strong",String(day)),el("span",dayReservations.length?dayReservations.length+" booking(s)":"—","muted"));
   cell.addEventListener("click",()=>{from.value=new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,10);to.value=from.value;void loadReservations();});
   calendar.append(cell);
  }
  list.replaceChildren();
  if(!state.reservations.length){list.append(el("p","No reservations found for this period.","muted"));return;}
  for(const reservation of state.reservations){
   const card=el("article",undefined,"restaurant"),details=el("div"),roomRow=state.rooms.find(x=>x.id===reservation.room_id),guest=state.guestRows.find(x=>x.id===reservation.primary_guest_id);
   details.append(el("strong",reservation.booking_reference+" · Room "+(roomRow?.room_number||"—")),el("div",dateValue(reservation.check_in_at)+" → "+dateValue(reservation.check_out_at),"muted"),el("div",(guest?.full_name||"Guest")+" · "+reservation.guest_count+" guest(s) · "+reservation.status.replaceAll("_"," "),"muted"),el("div",(reservation.guests||[]).map(item=>(item.is_primary?"★ ":"")+item.full_name).join(", ")||"Guest list unavailable","muted"),el("div",money(reservation.advance_amount_paise)+" advance · "+(reservation.advance_payment_mode||"not recorded"),"muted"));
   const actions=el("div",undefined,"row");
   if(["pending","confirmed"].includes(reservation.status)){
    const edit=el("button","Reschedule","secondary");edit.type="button";
    const editForm=el("form",undefined,"row");editForm.classList.add("hidden");
    const roomSelect=document.createElement("select");for(const r of state.rooms)roomSelect.append(new Option("Room "+r.room_number,r.id));roomSelect.value=reservation.room_id;
    const start=document.createElement("input");start.type="datetime-local";start.required=true;start.value=toLocalInput(reservation.check_in_at);
    const end=document.createElement("input");end.type="datetime-local";end.required=true;end.value=toLocalInput(reservation.check_out_at);
    const save=el("button","Save changes");save.type="submit";const discard=el("button","Discard","secondary");discard.type="button";
    editForm.append(field("Room",roomSelect),field("Check-in",start),field("Check-out",end),save,discard);
    edit.addEventListener("click",()=>editForm.classList.toggle("hidden"));
    discard.addEventListener("click",()=>editForm.classList.add("hidden"));
    editForm.addEventListener("submit",async event=>{event.preventDefault();save.disabled=true;try{await callHospitalityReservations({client,restaurantId:restaurant.id,action:"update",reservation_id:reservation.id,room_id:roomSelect.value,check_in_at:new Date(start.value).toISOString(),check_out_at:new Date(end.value).toISOString()});setMessage("Reservation updated after availability revalidation.","success");await loadReservations();}catch(error){setMessage(error.message||"Unable to update reservation.","error");}finally{save.disabled=false;}});
    const cancel=el("button","Cancel","secondary");cancel.type="button";cancel.addEventListener("click",async()=>{if(!window.confirm("Cancel reservation "+reservation.booking_reference+"?"))return;cancel.disabled=true;try{await callHospitalityReservations({client,restaurantId:restaurant.id,action:"cancel",reservation_id:reservation.id,reason:"Cancelled from Web POS"});setMessage("Reservation cancelled.","success");await loadReservations();}catch(error){setMessage(error.message,"error");}finally{cancel.disabled=false;}});
    actions.append(edit,cancel);
    if(reservation.status==="confirmed"){
     const checkInAction=el("button","Check in");checkInAction.type="button";
     checkInAction.addEventListener("click",async()=>{if(!window.confirm("Check in "+reservation.booking_reference+" to Room "+(roomRow?.room_number||"")+"?"))return;checkInAction.disabled=true;try{await callHospitalityReservations({client,restaurantId:restaurant.id,action:"check_in",reservation_id:reservation.id});setMessage("Guest checked in. Room status is now Occupied.","success");await loadReservations();}catch(error){setMessage(error.message||"Unable to check in guest.","error");}finally{checkInAction.disabled=false;}});
     actions.append(checkInAction);
    }
    card.append(details,actions,editForm);
   } else if(reservation.status==="checked_in"&&reservation.stay?.id){
    const stayInfo=el("div","Checked in: "+dateValue(reservation.stay.actual_check_in_at)+" · Expected checkout: "+dateValue(reservation.stay.expected_check_out_at),"muted");
    const checkOutAction=el("button","Check out","secondary");checkOutAction.type="button";
    const checkOutForm=el("form",undefined,"row");checkOutForm.classList.add("hidden");
    const actualCheckout=document.createElement("input");actualCheckout.type="datetime-local";actualCheckout.required=true;actualCheckout.value=currentLocalInput();
    const checkoutNotes=document.createElement("input");checkoutNotes.type="text";checkoutNotes.maxLength=2000;checkoutNotes.placeholder="Checkout notes (optional)";
    const confirmCheckout=el("button","Complete checkout");confirmCheckout.type="submit";
    checkOutAction.addEventListener("click",()=>{checkOutForm.classList.toggle("hidden");});
    checkOutForm.append(field("Actual checkout time",actualCheckout),field("Notes",checkoutNotes),confirmCheckout);
    checkOutForm.addEventListener("submit",async(event)=>{
     event.preventDefault();
     let checkout;
     try { checkout = validateActualCheckoutTime(actualCheckout.value, reservation.stay.actual_check_in_at, reservation.stay.expected_check_out_at); }
     catch (error) { setMessage(error.message, "error"); return; }
     const actualTime=new Date(checkout.actualCheckout);
     if(!window.confirm("Complete checkout for "+reservation.booking_reference+" at "+actualTime.toLocaleString()+"? The room will move to Cleaning and a housekeeping task will be created."))return;
     confirmCheckout.disabled=true;
     try{
      await callHospitalityReservations({client,restaurantId:restaurant.id,action:"check_out",stay_id:reservation.stay.id,actual_check_out_at:checkout.actualCheckout,notes:checkoutNotes.value.trim()||null});
      setMessage("Guest checked out ("+checkout.classification.replace("_"," ")+"). Room moved to Cleaning and a housekeeping task was created.","success");
      await loadReferenceData();await loadReservations();
     }catch(error){setMessage(error.message||"Unable to check out guest.","error");}
     finally{confirmCheckout.disabled=false;}
    });
    const extendToggle=el("button","Extend stay","secondary");extendToggle.type="button";
    const extendForm=el("form",undefined,"row");extendForm.classList.add("hidden");
    const newCheckout=document.createElement("input");newCheckout.type="datetime-local";newCheckout.required=true;newCheckout.value=toLocalInput(reservation.stay.expected_check_out_at);
    const extendSave=el("button","Save extension");extendSave.type="submit";
    extendToggle.addEventListener("click",()=>extendForm.classList.toggle("hidden"));
    extendForm.append(field("New expected checkout",newCheckout),extendSave);
    extendForm.addEventListener("submit",async event=>{
     event.preventDefault();
     if(!newCheckout.value||Date.parse(newCheckout.value)<=Date.parse(reservation.stay.expected_check_out_at)){setMessage("Choose a checkout time later than the current expected checkout.","error");return;}
     extendSave.disabled=true;
     try{
      await callHospitalityReservations({client,restaurantId:restaurant.id,action:"extend_stay",stay_id:reservation.stay.id,expected_check_out_at:new Date(newCheckout.value).toISOString()});
      setMessage("Guest stay extended. Room availability was revalidated.","success");
      await loadReservations();
     }catch(error){setMessage(error.message||"Unable to extend guest stay.","error");}
     finally{extendSave.disabled=false;}
    });
    const transferRoom = document.createElement("select");
    transferRoom.setAttribute("aria-label", "Transfer guest to another room");
    transferRoom.append(new Option("Transfer to room…", ""));
    for (const candidate of state.rooms.filter((item) => item.id !== reservation.room_id && item.is_active !== false && ["available", "reserved"].includes(item.status))) {
     transferRoom.append(new Option("Room " + candidate.room_number + " · Floor " + candidate.floor_number, candidate.id));
    }
    const transfer = el("button", "Change room", "secondary"); transfer.type = "button"; transfer.disabled = transferRoom.options.length < 2;
    transfer.addEventListener("click", async () => {
     if (!transferRoom.value) { setMessage("Select an available room before transferring the guest.", "error"); return; }
     const target = state.rooms.find((item) => item.id === transferRoom.value);
     if (!window.confirm("Move this active stay to Room " + (target?.room_number || "") + "? The current room will move to Cleaning.")) return;
     transfer.disabled = true;
     try {
      await callHospitalityReservations({client,restaurantId:restaurant.id,action:"change_room",stay_id:reservation.stay.id,new_room_id:transferRoom.value});
      await loadReferenceData(); await loadReservations();
      setMessage("Guest transferred to Room " + (target?.room_number || "") + ". The previous room is now in Cleaning.", "success");
     } catch (error) { setMessage(error.message || "Unable to transfer guest.", "error"); }
     finally { transfer.disabled = false; }
    });
    actions.append(checkOutAction,extendToggle,transferRoom,transfer);card.append(details,stayInfo,actions,checkOutForm,extendForm);
   } else card.append(details);
   list.append(card);
  }
 };
 const loadReservations=async()=>{
  if(state.loading||state.disposed)return;state.loading=true;setMessage("Loading reservations…");
  try{const result=await callHospitalityReservations({client,restaurantId:restaurant.id,action:"list",from:from.value?new Date(from.value+"T00:00:00").toISOString():undefined,to:to.value?new Date(to.value+"T23:59:59").toISOString():undefined,status:status.value||undefined,room_id:roomFilter.value||undefined,search:search.value.trim()||undefined});state.reservations=result.reservations||[];render();setMessage("Reservations are up to date.","success");}
  catch(error){setMessage(error.message||"Unable to load reservations.","error");}
  finally{state.loading=false;}
 };
 const loadReferenceData=async()=>{
  const [roomsResult,guestsResult]=await Promise.all([invoke("hospitality-room-management",{action:"list"}),invoke("hospitality-guest-management",{action:"list"})]);
  state.rooms=roomsResult.rooms||[];state.guestRows=guestsResult.guests||[];
  room.replaceChildren();roomFilter.replaceChildren(new Option("All rooms",""));for(const r of state.rooms){room.append(new Option(r.room_number+" · Floor "+r.floor_number+" · "+r.status,r.id));roomFilter.append(new Option("Room "+r.room_number,r.id));}
  guests.replaceChildren();for(const g of state.guestRows)guests.append(new Option(g.full_name+(g.mobile_number?" · "+g.mobile_number:""),g.id));
  updatePrimary();
 };
 previousMonth.addEventListener("click",()=>{state.month=new Date(state.month.getFullYear(),state.month.getMonth()-1,1);from.value=new Date(state.month.getFullYear(),state.month.getMonth(),1).toISOString().slice(0,10);to.value=new Date(state.month.getFullYear(),state.month.getMonth()+1,0).toISOString().slice(0,10);void loadReservations();});
 nextMonth.addEventListener("click",()=>{state.month=new Date(state.month.getFullYear(),state.month.getMonth()+1,1);from.value=new Date(state.month.getFullYear(),state.month.getMonth(),1).toISOString().slice(0,10);to.value=new Date(state.month.getFullYear(),state.month.getMonth()+1,0).toISOString().slice(0,10);void loadReservations();});
 tile.addEventListener("click",async()=>{section.classList.remove("hidden");master.classList.add("hidden");if(!state.rooms.length&&!state.guestRows.length){try{setMessage("Loading rooms and guests…");await loadReferenceData();await loadReservations();}catch(error){setMessage(error.message||"Unable to load Hospitality data.","error");}}});
 close.addEventListener("click",()=>{section.classList.add("hidden");master.classList.remove("hidden");});
 refresh.addEventListener("click",async()=>{try{await loadReferenceData();await loadReservations();}catch(error){setMessage(error.message,"error");}});
 for(const control of [from,to,status,roomFilter])control.addEventListener("change",()=>void loadReservations());
 search.addEventListener("input",()=>{clearTimeout(search._debounce);search._debounce=setTimeout(()=>void loadReservations(),250);});
 for(const control of [room,checkIn,checkOut])control.addEventListener("change",()=>void checkAvailability());
 guests.addEventListener("change",updatePrimary);
 advance.addEventListener("input",()=>{if(Number(advance.value)>0&&paymentMode.value==="")paymentMode.value="cash";});
 form.addEventListener("submit",async event=>{
  event.preventDefault();submit.disabled=true;
  try{
   const guestIds=[...guests.selectedOptions].map(o=>o.value);const rupees=Number(advance.value||0);
   if(!Number.isFinite(rupees)||rupees<0||Math.round(rupees*100)>Number.MAX_SAFE_INTEGER)throw new Error("Enter a valid advance amount.");
   const result=await callHospitalityReservations({client,restaurantId:restaurant.id,action:"create",room_id:room.value,check_in_at:new Date(checkIn.value).toISOString(),check_out_at:new Date(checkOut.value).toISOString(),guest_ids:guestIds,primary_guest_id:primary.value,advance_amount_paise:Math.round(rupees*100),advance_payment_mode:rupees>0?paymentMode.value:null,special_requests:requests.value.trim()||null});
   const bookingReference=result.reservation.booking_reference;form.reset();advance.value="0";paymentMode.value="";await loadReservations();await checkAvailability();setMessage("Reservation "+bookingReference+" created.","success");
  }catch(error){setMessage(error.message||"Unable to create reservation.","error");}
  finally{submit.disabled=false;}
 });
 const originalShow=section.classList.contains("hidden");
 return ()=>{state.disposed=true;tileCard.remove();section.remove();if(!originalShow)master.classList.remove("hidden");};
}
