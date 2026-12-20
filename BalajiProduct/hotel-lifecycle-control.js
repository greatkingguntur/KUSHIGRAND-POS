(function(){
 const $=id=>document.getElementById(id), notice=$("notice");
 const esc=value=>String(value??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
 const money=value=>"₹"+(Number(value||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});
 const uuidPattern=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
 let client,hotel,role;
 function message(text,error){notice.textContent=text;notice.className=error?"notice error":"notice";}
 function optionalUuid(id){const value=$(id).value.trim();if(!value)return null;if(!uuidPattern.test(value))throw new Error("Enter a valid UUID for "+id+".");return value;}
 async function load(){
  if(!client)throw new Error("Supabase configuration unavailable.");
  const {data:{session},error:sessionError}=await client.auth.getSession();if(sessionError)throw sessionError;if(!session){location.replace("login.html");return;}
  $("logout").onclick=async()=>{await client.auth.signOut();location.replace("login.html");};
  const {data:members,error:memberError}=await client.from("restaurant_memberships").select("restaurant_id,role,status").eq("user_id",session.user.id).eq("status","active");if(memberError)throw memberError;
  const allowed=(members||[]).filter(m=>["owner","manager"].includes(m.role));if(!allowed.length)throw new Error("Active hotel owner or manager membership is required.");
  const outlet=window.bindHotelSession && allowed.length===1 && session.user.email_confirmed_at
    ? allowed[0] : await FuntastikAccess.enter(client,session.user,allowed);
  const {data:properties,error:propertyError}=await client.from("hotel_properties").select("id,restaurant_id,display_name,created_at").eq("restaurant_id",outlet.restaurant_id).order("created_at");if(propertyError)throw propertyError;if(!properties?.length)throw new Error("No hotel property is configured.");
  hotel=properties[0];role=allowed.find(m=>m.restaurant_id===hotel.restaurant_id)?.role;$("propertyName").textContent=hotel.display_name||"Hotel operations";
  await refresh();
 }
 async function refresh(){
  const days=Number($("period").value),to=new Date(),from=new Date(to.getTime()-days*86400000);
  const {data,error}=await client.rpc("hotel_guest_lifecycle_dashboard",{p_hotel_id:hotel.id,p_from:from.toISOString(),p_to:to.toISOString()});if(error)throw error;
  $("roomsTotal").textContent=data.rooms_total;$("roomsOccupied").textContent=data.rooms_occupied;$("arrivals").textContent=data.arrivals;$("departures").textContent=data.departures;$("reservations").textContent=data.reservations;$("openFolios").textContent=data.open_folios;$("charges").textContent=money(data.folio_charges_paise);$("payments").textContent=money(data.folio_payments_paise);
  const events=data.recent_events||[];$("eventCount").textContent=events.length+" recent events";$("events").replaceChildren();
  if(!events.length){$("events").textContent="No lifecycle events have been recorded yet."; }
  for(const event of events){const article=document.createElement("article");article.className="event";const title=document.createElement("strong");title.textContent=String(event.event_type||"event").replaceAll("_"," ");const meta=document.createElement("small");meta.textContent=new Date(event.occurred_at).toLocaleString("en-IN")+" · "+[event.reservation_id,event.guest_id,event.room_id].filter(Boolean).join(" · ");const detail=document.createElement("small");detail.textContent=JSON.stringify(event.details||{});article.append(title,meta,detail);$("events").append(article);}
  const {data:messages,error:messagesError}=await client.from("hotel_guest_notification_outbox").select("template_key,channel,status,created_at").eq("hotel_id",hotel.id).in("status",["queued","failed"]).order("created_at",{ascending:false}).limit(30);if(messagesError)throw messagesError;
  $("notifications").replaceChildren();for(const item of messages||[]){const tr=document.createElement("tr");for(const value of [item.template_key,item.channel,item.status,new Date(item.created_at).toLocaleString("en-IN")]){const td=document.createElement("td");td.textContent=value;tr.append(td);}$("notifications").append(tr);}
  message("Hotel lifecycle data refreshed for "+(hotel.display_name||"this property")+".");
 }
 async function recordEvent(){
  const details=JSON.parse($("details").value||"{}");if(!details||Array.isArray(details)||typeof details!=="object")throw new Error("Event details must be a JSON object.");
  const idempotencyKey=crypto.randomUUID();
  const {error}=await client.rpc("hotel_record_guest_lifecycle_event",{p_hotel_id:hotel.id,p_event_type:$("eventType").value,p_idempotency_key:idempotencyKey,p_reservation_id:optionalUuid("reservationId"),p_guest_id:optionalUuid("guestId"),p_room_id:optionalUuid("roomId"),p_source_type:"hotel_lifecycle_console",p_details:details});if(error)throw error;
  $("details").value="{}";$("reservationId").value="";$("guestId").value="";$("roomId").value="";await refresh();
 }
 async function queueNotification(){
  const payload=JSON.parse($("payload").value||"{}");if(!payload||Array.isArray(payload)||typeof payload!=="object")throw new Error("Notification payload must be a JSON object.");
  const {error}=await client.rpc("hotel_queue_guest_notification",{p_hotel_id:hotel.id,p_channel:$("channel").value,p_template_key:$("template").value.trim(),p_recipient:$("recipient").value.trim(),p_idempotency_key:crypto.randomUUID(),p_reservation_id:optionalUuid("notifyReservation"),p_guest_id:optionalUuid("notifyGuest"),p_payload:payload});if(error)throw error;
  $("recipient").value="";$("notifyReservation").value="";$("notifyGuest").value="";$("payload").value="{}";await refresh();
 }
 $("refresh").addEventListener("click",()=>refresh().catch(e=>message(e.message,true)));$("period").addEventListener("change",()=>refresh().catch(e=>message(e.message,true)));
 $("recordEvent").addEventListener("click",()=>recordEvent().catch(e=>message(e.message,true)));
 $("queueNotification").addEventListener("click",()=>queueNotification().catch(e=>message(e.message,true)));
 try{if(!window.FUNTASTIK_SUPABASE_CONFIG?.url||!window.FUNTASTIK_SUPABASE_CONFIG?.anonKey)throw new Error("Supabase configuration is missing.");client=window.supabase.createClient(window.FUNTASTIK_SUPABASE_CONFIG.url,window.FUNTASTIK_SUPABASE_CONFIG.anonKey);load().catch(e=>message(e.message,true));}catch(e){message(e.message,true);}
})();