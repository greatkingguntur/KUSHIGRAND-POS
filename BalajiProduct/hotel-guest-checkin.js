(() => {
 "use strict";
 const config=window.FUNTASTIK_SUPABASE_CONFIG;
 const client=window.supabase?.createClient?.(config?.url,config?.anonKey);
 const $=id=>document.getElementById(id);
 const params=new URLSearchParams(location.search),slug=(params.get("property")||"").trim();
 let reservation=null,menuItems=[],guestSubmission=null;
 const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
 const money=v=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:0}).format(Number(v||0)/100);
 const note=(id,msg,type="")=>{$(id).textContent=msg;$(id).className="notice "+type;};
 const invoke=async(body)=>{const {data,error}=await client.functions.invoke("hotel-guest-checkin",{body});if(error)throw new Error(data?.error||error.message||"Request failed");if(data?.error)throw new Error(data.error);return data;};
 const verifiedPayload=()=>({property:slug,booking_reference:$("reference").value.trim(),access_code:$("accessCode").value.trim()});
 const addGuest=()=>{const wrap=document.createElement("div");wrap.className="guest";wrap.innerHTML='<div class="grid"><div class="field"><label>FULL LEGAL NAME</label><input data-name maxlength="160" required></div><div class="field"><label>DOCUMENT TYPE</label><select data-type><option value="passport">Passport</option><option value="national_id">National ID</option><option value="driving_license">Driving licence</option><option value="voter_id">Voter ID</option><option value="visa">Visa</option><option value="other">Other</option></select></div><div class="field"><label>DOCUMENT NUMBER (LAST 4 ONLY)</label><input data-last maxlength="4"></div><div class="field"><label>NATIONALITY</label><input data-nationality maxlength="100"></div></div><div class="actions"><button class="btn secondary" type="button" data-remove>Remove guest</button></div>';wrap.querySelector("[data-remove]").addEventListener("click",()=>wrap.remove());$("additionalGuests").append(wrap);};
 const guests=()=>[...$("additionalGuests").querySelectorAll(".guest")].map(g=>({full_legal_name:g.querySelector("[data-name]").value.trim(),document_type:g.querySelector("[data-type]").value,document_last_four:g.querySelector("[data-last]").value.trim(),nationality:g.querySelector("[data-nationality]").value.trim()}));
 const showBooking=data=>{
  reservation=data.reservation;guestSubmission=data.submission;
  $("propertyName").textContent=data.hotel?.name||"Digital check-in";
  const room=data.reservation.room?.room_number?"Room "+data.reservation.room.room_number:"Room assignment pending";
  $("bookingSummary").innerHTML='<div class="notice success"><strong>'+esc(data.reservation.reference)+'</strong><br>Status: '+esc(data.reservation.status)+' · '+esc(data.reservation.check_in)+' to '+esc(data.reservation.check_out)+'<br>'+esc(room)+' · Guests: '+esc(Number(data.reservation.adults)+Number(data.reservation.children))+'</div>';
  $("bookingSummary").classList.remove("hidden");
  if(data.reservation.status==="checked_in"){
   $("registration").classList.add("hidden");$("roomService").classList.remove("hidden");
   note("roomServiceNotice","You are checked in. Choose menu items and place an order.","success");void loadMenu();void loadOrderStatus();
  }else if(data.reservation.status==="confirmed"){
   $("roomService").classList.add("hidden");$("registration").classList.remove("hidden");
   const g=data.guest||{};$("fullName").value=g.full_name||"";$("email").value=g.email||"";$("phone").value=g.phone||"";$("address").value=g.address||"";$("nationality").value=g.nationality||"";
   if(data.submission?.status==="pending"){
    note("registrationNotice","Your registration is awaiting hotel staff verification. You will be able to order room service after approval.","success");
    $("submitRegistration").disabled=true;
   }else{
    $("submitRegistration").disabled=false;
    if(data.submission?.status==="rejected")note("registrationNotice","The hotel requested an update: "+(data.submission.staff_notes||"Please review your details and submit again."),"error");
    else note("registrationNotice","Complete your guest details and upload an identity document.","");
   }
  }else{
   $("registration").classList.add("hidden");$("roomService").classList.add("hidden");
   note("notice","This reservation is not eligible for digital check-in. Please contact the hotel.","error");
  }
 };
 const verify=async()=>{if(!client||!slug){note("notice","The booking service is not configured for this property.","error");return;}note("notice","Verifying reservation…");$("verify").disabled=true;try{const data=await invoke({action:"lookup",...verifiedPayload()});showBooking(data);note("notice","Reservation verified successfully.","success");}catch(e){note("notice",e.message||"Booking could not be verified. Check the reference and access code.","error");}finally{$("verify").disabled=false;}};
 const base64=async file=>{const bytes=new Uint8Array(await file.arrayBuffer());let binary="";for(let i=0;i<bytes.length;i+=0x8000)binary+=String.fromCharCode(...bytes.subarray(i,i+0x8000));return btoa(binary);};
 const submit=async()=>{
  const file=$("document").files?.[0];if(!file){note("registrationNotice","Upload your identity document before submitting.","error");return;}
  if(file.size>10485760){note("registrationNotice","The identity document must be 10 MB or smaller.","error");return;}
  const payload={...verifiedPayload(),full_legal_name:$("fullName").value.trim(),email:$("email").value.trim(),phone:$("phone").value.trim(),address:$("address").value.trim(),nationality:$("nationality").value.trim(),document_type:$("documentType").value,document_last_four:$("documentLastFour").value.trim(),additional_guests:guests(),guest_notes:$("guestNotes").value.trim()};
  if(payload.full_legal_name.length<2||!payload.email||payload.phone.replace(/\D/g,"").length<7||payload.address.length<5){note("registrationNotice","Enter your full legal name, valid email, mobile number and residential address.","error");return;}
  if(payload.additional_guests.some(g=>g.full_legal_name.length<2)){note("registrationNotice","Enter a full legal name for each additional guest.","error");return;}
  $("submitRegistration").disabled=true;note("registrationNotice","Uploading your identity document securely…");
  try{
   const uploaded=await invoke({action:"upload",...verifiedPayload(),file_name:file.name,content_type:file.type,file_base64:await base64(file)});
   const result=await invoke({action:"submit",...payload,document_storage_path:uploaded.storage_path});
   note("registrationNotice",result.message||"Registration submitted for staff verification.","success");
   $("submitRegistration").textContent="Submitted for verification";
  }catch(e){note("registrationNotice",e.message||"Could not submit registration.","error");$("submitRegistration").disabled=false;}
 };
 const loadOrderStatus=async()=>{
  try{
   const {data,error}=await client.rpc("hotel_guest_portal_room_service_status",{p_slug:slug,p_booking_reference:$("reference").value.trim(),p_access_code:$("accessCode").value.trim()});
   if(error)throw error;$("orderHistory").replaceChildren();
   const orders=Array.isArray(data)?data:[];
   if(!orders.length){const empty=document.createElement("p");empty.className="muted";empty.textContent="No room-service orders yet."; $("orderHistory").append(empty);return;}
   const title=document.createElement("h3");title.textContent="Your room-service orders";$("orderHistory").append(title);
   orders.forEach(order=>{const row=document.createElement("div");row.className="notice";const summary=document.createElement("strong");summary.textContent="Order #"+(order.order_number||String(order.order_id).slice(0,8))+" · "+(order.status||"submitted");const kitchen=document.createElement("p");kitchen.textContent="Kitchen: "+(order.kitchen_status||"Awaiting KOT")+" · "+(order.kitchen_station||"Hotel Room Service");const items=document.createElement("p");items.textContent=(order.items||[]).map(x=>x.quantity+" × "+x.name+" ("+(x.status||"pending")+")").join(" · ");row.append(summary,kitchen,items);$("orderHistory").append(row);});
  }catch(e){note("roomServiceNotice",e.message||"Could not load order status.","error");}
 };
 const loadMenu=async()=>{
  try{
   const {data,error}=await client.rpc("hotel_guest_portal_menu",{p_slug:slug});if(error)throw error;
   menuItems=Array.isArray(data)?data:[];
   $("menu").replaceChildren();
   if(!menuItems.length){$("menu").textContent="No room-service menu items are currently available.";return;}
   menuItems.forEach(item=>{
    const card=document.createElement("article");card.className="item";
    const img=document.createElement("img");const src=item.image_url||item.photo_url||item.image;if(typeof src==="string"&&/^https:\/\//i.test(src))img.src=src;img.alt=item.name||"Menu item";
    const body=document.createElement("div"),name=document.createElement("strong"),price=document.createElement("div"),qty=document.createElement("input"),instruction=document.createElement("input");
    name.textContent=item.name||"Menu item";price.className="muted";price.textContent=money(item.price_paise);qty.type="number";qty.min="0";qty.max="100";qty.value="0";qty.setAttribute("aria-label","Quantity for "+name.textContent);
    instruction.placeholder="Special instructions";instruction.maxLength=500;instruction.style.width="100%";
    body.append(name,price,qty,instruction);
    const options=document.createElement("div");(item.options||[]).forEach(option=>{const label=document.createElement("label"),cb=document.createElement("input");cb.type="checkbox";cb.value=option.id;label.append(cb,document.createTextNode(" "+option.name+(Number(option.price_delta_paise)? " ("+money(option.price_delta_paise)+")":"")));options.append(label,document.createElement("br"));});
    body.append(options);card.append(img,body);$("menu").append(card);
    item._qty=qty;item._instruction=instruction;item._options=[...options.querySelectorAll("input")];
   });
  }catch(e){note("roomServiceNotice",e.message||"Room-service menu is unavailable.","error");}
 };
 const placeOrder=async()=>{
  const items=menuItems.filter(i=>Number(i._qty?.value)>0).map(i=>({menu_item_id:i.id,quantity:Number(i._qty.value),option_ids:(i._options||[]).filter(x=>x.checked).map(x=>x.value),special_instructions:i._instruction?.value||""}));
  if(!items.length){note("roomServiceNotice","Choose at least one menu item.","error");return;}
  if(items.some(i=>!Number.isInteger(i.quantity)||i.quantity<1||i.quantity>100)){note("roomServiceNotice","Item quantities must be between 1 and 100.","error");return;}
  const key="hotel-room-service:"+slug+":"+$("reference").value.trim();
  let requestId=sessionStorage.getItem(key);if(!requestId){requestId=crypto.randomUUID();sessionStorage.setItem(key,requestId);}
  $("placeOrder").disabled=true;note("roomServiceNotice","Sending your order to Kitchen POS…");
  try{
   const {data,error}=await client.rpc("hotel_guest_portal_room_service",{p_slug:slug,p_booking_reference:$("reference").value.trim(),p_access_code:$("accessCode").value.trim(),p_items:items,p_notes:$("orderNotes").value.trim()||null,p_request_id:requestId});
   if(error)throw error;
   sessionStorage.removeItem(key);for(const i of menuItems){i._qty.value="0";i._instruction.value="";for(const c of i._options)c.checked=false;}
   $("orderNotes").value="";
   note("roomServiceNotice","Order submitted to Kitchen POS · Room "+(data.room_number||"confirmed")+" · "+money(data.total_paise)+". Order ID: "+data.order_id,"success");
   await loadOrderStatus();
  }catch(e){note("roomServiceNotice",e.message||"Unable to place room-service order.","error");}
  finally{$("placeOrder").disabled=false;}
 };
 $("property").value=slug;$("backLink").href="hotel-guest-portal.html?property="+encodeURIComponent(slug);
 $("verify").addEventListener("click",verify);$("submitRegistration").addEventListener("click",submit);$("addGuest").addEventListener("click",addGuest);$("placeOrder").addEventListener("click",placeOrder);
 if(params.get("reference"))$("reference").value=params.get("reference");
 if(params.get("code"))$("accessCode").value=params.get("code");
 if(params.get("reference")&&params.get("code"))void verify();
})();