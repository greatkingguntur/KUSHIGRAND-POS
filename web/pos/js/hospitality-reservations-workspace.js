import { callHospitalityReservations } from "./hospitality-reservation-api.js";

const el=(tag,text,className)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(className)n.className=className;return n;};
const field=(labelText,control)=>{const wrap=el("label",undefined,"field");wrap.append(el("span",labelText),control);return wrap;};
const dateValue=(date)=>{const d=new Date(date);return Number.isNaN(d.valueOf())?"—":d.toLocaleString();};
const toLocalInput=(value)=>{const d=new Date(value);if(Number.isNaN(d.valueOf()))return "";const local=new Date(d.getTime()-d.getTimezoneOffset()*60000);return local.toISOString().slice(0,16);};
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
 const toolbar=el("div",undefined,"row");const from=document.createElement("input");from.type="date";const to=document.createElement("input");to.type="date";const status=document.createElement("select");for(const [value,label] of [["","All statuses"],["pending","Pending"],["confirmed","Confirmed"],["cancelled","Cancelled"],["checked_in","Checked in"],["checked_out","Checked out"],["no_show","No show"]])status.append(new Option(label,value));toolbar.append(field("From",from),field("To",to),field("Status",status));const refresh=el("button","Refresh","secondary");refresh.type="button";toolbar.append(refresh);section.append(toolbar);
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
 const listCard=el("div",undefined,"workspace");listCard.append(el("h2","Reservation calendar and bookings"));const list=el("div");listCard.append(list);section.append(listCard);master.after(section);
 const state={rooms:[],guestRows:[],reservations:[],disposed:false,loading:false};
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
  list.replaceChildren();
  if(!state.reservations.length){list.append(el("p","No reservations found for this period.","muted"));return;}
  for(const reservation of state.reservations){
   const card=el("article",undefined,"restaurant"),details=el("div"),roomRow=state.rooms.find(x=>x.id===reservation.room_id),guest=state.guestRows.find(x=>x.id===reservation.primary_guest_id);
   details.append(el("strong",reservation.booking_reference+" · Room "+(roomRow?.room_number||"—")),el("div",dateValue(reservation.check_in_at)+" → "+dateValue(reservation.check_out_at),"muted"),el("div",(guest?.full_name||"Guest")+" · "+reservation.guest_count+" guest(s) · "+reservation.status.replaceAll("_"," "),"muted"),el("div",money(reservation.advance_amount_paise)+" advance · "+(reservation.advance_payment_mode||"not recorded"),"muted"));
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
    actions.append(edit,cancel);card.append(details,actions,editForm);
   } else card.append(details);
   list.append(card);
  }
 };
 const loadReservations=async()=>{
  if(state.loading||state.disposed)return;state.loading=true;setMessage("Loading reservations…");
  try{const result=await callHospitalityReservations({client,restaurantId:restaurant.id,action:"list",from:from.value?new Date(from.value+"T00:00:00").toISOString():undefined,to:to.value?new Date(to.value+"T23:59:59").toISOString():undefined,status:status.value||undefined});state.reservations=result.reservations||[];render();setMessage("Reservations are up to date.","success");}
  catch(error){setMessage(error.message||"Unable to load reservations.","error");}
  finally{state.loading=false;}
 };
 const loadReferenceData=async()=>{
  const [roomsResult,guestsResult]=await Promise.all([invoke("hospitality-room-management",{action:"list"}),invoke("hospitality-guest-management",{action:"list"})]);
  state.rooms=roomsResult.rooms||[];state.guestRows=guestsResult.guests||[];
  room.replaceChildren();for(const r of state.rooms)room.append(new Option(r.room_number+" · Floor "+r.floor_number+" · "+r.status,r.id));
  guests.replaceChildren();for(const g of state.guestRows)guests.append(new Option(g.full_name+(g.mobile_number?" · "+g.mobile_number:""),g.id));
  updatePrimary();
 };
 tile.addEventListener("click",async()=>{section.classList.remove("hidden");master.classList.add("hidden");if(!state.rooms.length&&!state.guestRows.length){try{setMessage("Loading rooms and guests…");await loadReferenceData();await loadReservations();}catch(error){setMessage(error.message||"Unable to load Hospitality data.","error");}}});
 close.addEventListener("click",()=>{section.classList.add("hidden");master.classList.remove("hidden");});
 refresh.addEventListener("click",async()=>{try{await loadReferenceData();await loadReservations();}catch(error){setMessage(error.message,"error");}});
 for(const control of [from,to,status])control.addEventListener("change",()=>void loadReservations());
 for(const control of [room,checkIn,checkOut])control.addEventListener("change",()=>void checkAvailability());
 guests.addEventListener("change",updatePrimary);
 advance.addEventListener("input",()=>{if(Number(advance.value)>0&&paymentMode.value==="")paymentMode.value="cash";});
 form.addEventListener("submit",async event=>{
  event.preventDefault();submit.disabled=true;
  try{
   const guestIds=[...guests.selectedOptions].map(o=>o.value);const rupees=Number(advance.value||0);
   if(!Number.isFinite(rupees)||rupees<0||Math.round(rupees*100)>Number.MAX_SAFE_INTEGER)throw new Error("Enter a valid advance amount.");
   const result=await callHospitalityReservations({client,restaurantId:restaurant.id,action:"create",room_id:room.value,check_in_at:new Date(checkIn.value).toISOString(),check_out_at:new Date(checkOut.value).toISOString(),guest_ids:guestIds,primary_guest_id:primary.value,advance_amount_paise:Math.round(rupees*100),advance_payment_mode:rupees>0?paymentMode.value:null,special_requests:requests.value.trim()||null});
   setMessage("Reservation "+result.reservation.booking_reference+" created.","success");form.reset();advance.value="0";paymentMode.value="";await loadReservations();await checkAvailability();
  }catch(error){setMessage(error.message||"Unable to create reservation.","error");}
  finally{submit.disabled=false;}
 });
 const originalShow=section.classList.contains("hidden");
 return ()=>{state.disposed=true;tileCard.remove();section.remove();if(!originalShow)master.classList.remove("hidden");};
}
