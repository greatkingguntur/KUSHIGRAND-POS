import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!anon||!service)return json(503,{error:"server_not_configured"});
 const authorization=req.headers.get("Authorization");
 if(!authorization?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false,autoRefreshToken:false}});
 const {data:identity,error:identityError}=await user.auth.getUser();
 if(identityError||!identity.user)return json(401,{error:"invalid_session"});
 let body:Record<string,unknown>;try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 if(!body||typeof body!=="object"||Array.isArray(body))return json(400,{error:"invalid_request"});
 const restaurantId=String(body.restaurant_id||""),action=String(body.action||"");
 if(!uuid.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(membershipError)return json(500,{error:"membership_lookup_failed"});
 if(!membership||!["owner","manager","server"].includes(membership.role))return json(403,{error:"room_service_access_required"});
 try{
  if(action==="rooms"){
   // Query the stay table first, then resolve room and guest records explicitly.
   // This avoids fragile PostgREST embedded-relationship joins across composite tenant FKs.
   const {data:stays,error}=await admin.from("hospitality_guest_stays")
    .select("id,room_id,primary_guest_id,actual_check_in_at,expected_check_out_at")
    .eq("restaurant_id",restaurantId).eq("status","active")
    .order("actual_check_in_at",{ascending:true}).limit(300);
   if(error)throw new Error("rooms_stays_query_failed: "+error.message);
   const roomIds=[...new Set((stays||[]).map((s:any)=>s.room_id).filter(Boolean))];
   const guestIds=[...new Set((stays||[]).map((s:any)=>s.primary_guest_id).filter(Boolean))];
   const [{data:rooms,error:roomError},{data:guests,error:guestError}]=await Promise.all([
    roomIds.length?admin.from("hospitality_rooms").select("id,room_number,room_name").eq("restaurant_id",restaurantId).in("id",roomIds):Promise.resolve({data:[],error:null}),
    guestIds.length?admin.from("hospitality_guests").select("id,full_name,mobile_number").eq("restaurant_id",restaurantId).in("id",guestIds):Promise.resolve({data:[],error:null})
   ]);
   if(roomError)throw new Error("rooms_lookup_failed: "+roomError.message);
   if(guestError)throw new Error("guests_lookup_failed: "+guestError.message);
   const roomMap=new Map((rooms||[]).map((r:any)=>[r.id,r]));
   const guestMap=new Map((guests||[]).map((g:any)=>[g.id,g]));
   const legacy=(stays||[]).map((s:any)=>({...s,stay_type:"hospitality",room:roomMap.get(s.room_id)||null,guest:guestMap.get(s.primary_guest_id)||null}));

   // Hotel Management checks guests in through hotel_reservations, not the legacy
   // hospitality_guest_stays table. Include those checked-in reservations as
   // selectable room stays, using the same room-service UI and tenant restaurant.
   const {data:property,error:propertyError}=await admin.from("hotel_properties").select("id").eq("restaurant_id",restaurantId).eq("is_active",true).maybeSingle();
   if(propertyError)throw new Error("hotel_property_lookup_failed: "+propertyError.message);
   let hotelStays:any[]=[];
   if(property?.id){
    const {data:reservations,error:reservationError}=await admin.from("hotel_reservations")
     .select("id,hotel_id,room_id,guest_id,checked_in_at,check_in_date,check_out_date")
     .eq("hotel_id",property.id).eq("status","checked_in").not("room_id","is",null)
     .order("checked_in_at",{ascending:true}).limit(300);
    if(reservationError)throw new Error("hotel_checked_in_reservations_query_failed: "+reservationError.message);
    const hRoomIds=[...new Set((reservations||[]).map((r:any)=>r.room_id).filter(Boolean))];
    const hGuestIds=[...new Set((reservations||[]).map((r:any)=>r.guest_id).filter(Boolean))];
    const [{data:hRooms,error:hRoomError},{data:hGuests,error:hGuestError}]=await Promise.all([
     hRoomIds.length?admin.from("hotel_rooms").select("id,room_number").eq("hotel_id",property.id).in("id",hRoomIds):Promise.resolve({data:[],error:null}),
     hGuestIds.length?admin.from("hotel_guests").select("id,full_name,phone").eq("hotel_id",property.id).in("id",hGuestIds):Promise.resolve({data:[],error:null})
    ]);
    if(hRoomError)throw new Error("hotel_rooms_lookup_failed: "+hRoomError.message);
    if(hGuestError)throw new Error("hotel_guests_lookup_failed: "+hGuestError.message);
    const hRoomMap=new Map((hRooms||[]).map((r:any)=>[r.id,r]));
    const hGuestMap=new Map((hGuests||[]).map((g:any)=>[g.id,g]));
    hotelStays=(reservations||[]).map((r:any)=>({
     id:r.id,room_id:r.room_id,primary_guest_id:r.guest_id,actual_check_in_at:r.checked_in_at||r.check_in_date,
     expected_check_out_at:r.check_out_date,stay_type:"hotel",hotel_id:r.hotel_id,
     room:hRoomMap.get(r.room_id)||null,guest:hGuestMap.get(r.guest_id)||null
    }));
   }
   return json(200,{stays:[...legacy,...hotelStays]});
  }
  if(action==="menu"){
   const {data:items,error}=await admin.from("menu_items").select("id,name,price_paise,category_id,is_available,sort_order").eq("restaurant_id",restaurantId).eq("is_available",true).order("sort_order").limit(1000);
   if(error)throw error;
   const ids=(items||[]).map((x:any)=>x.id);
   const {data:options,error:optionError}=ids.length?await admin.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise,sort_order").eq("restaurant_id",restaurantId).eq("is_active",true).in("menu_item_id",ids).order("sort_order"):{data:[],error:null};
   if(optionError)throw optionError;
   return json(200,{items:(items||[]).map((item:any)=>({...item,options:(options||[]).filter((o:any)=>o.menu_item_id===item.id)}))});
  }
  if(action==="create"){
   const stayId=String(body.stay_id||"");
   if(!uuid.test(stayId)||!Array.isArray(body.items)||body.items.length<1||body.items.length>100)return json(400,{error:"invalid_room_service_order"});
   const clean=body.items.map((item:any)=>({menu_item_id:String(item?.menu_item_id||""),quantity:Number(item?.quantity),option_ids:Array.isArray(item?.option_ids)?item.option_ids.map(String):[],special_instructions:typeof item?.special_instructions==="string"?item.special_instructions.slice(0,500):""}));
   if(clean.some((x:any)=>!uuid.test(x.menu_item_id)||!Number.isInteger(x.quantity)||x.quantity<1||x.quantity>100||x.option_ids.some((id:string)=>!uuid.test(id))))return json(400,{error:"invalid_room_service_items"});
   const notes=typeof body.notes==="string"?body.notes.slice(0,500):null;
   const isHotelStay=body.stay_type==="hotel";
   const {data,error}=isHotelStay
    ?await user.rpc("place_hotel_food_order",{p_hotel_id:String(body.hotel_id||""),p_reservation_id:stayId,p_items:clean,p_notes:notes})
    :await user.rpc("place_hospitality_room_service_order",{p_restaurant_id:restaurantId,p_stay_id:stayId,p_items:clean,p_notes:notes});
   if(error){
    const m=error.message||"";
    if(m.includes("No active guest stay"))return json(409,{error:"active_stay_required"});
    if(m.includes("Menu item unavailable")||m.includes("Menu option is no longer available"))return json(409,{error:"menu_item_unavailable"});
    if(m.includes("folio is closed"))return json(409,{error:"folio_closed"});
    if(m.includes("Room service access"))return json(403,{error:"room_service_access_required"});
    if(m.includes("invalid")||m.includes("quantity")||m.includes("Add at least"))return json(400,{error:"invalid_room_service_order"});
    throw error;
   }
   return json(201,{order_id:data});
  }
  if(action==="history"){
   const {data:orders,error}=await admin.from("restaurant_orders")
    .select("id,order_number,status,created_at,total_paise,notes,hospitality_stay_id,hospitality_room_id")
    .eq("restaurant_id",restaurantId).eq("source","room_service")
    .order("created_at",{ascending:false}).limit(100);
   if(error)throw new Error("history_orders_query_failed: "+error.message);
   const orderIds=(orders||[]).map((o:any)=>o.id);
   const [{data:items,error:itemError},{data:tickets,error:ticketError},{data:folioCharges,error:chargeError},{data:hotelCharges,error:hotelChargeError}]=await Promise.all([
    orderIds.length?admin.from("restaurant_order_items").select("id,order_id,item_name,quantity,status,special_instructions").eq("restaurant_id",restaurantId).in("order_id",orderIds):Promise.resolve({data:[],error:null}),
    orderIds.length?admin.from("kitchen_tickets").select("id,order_id,ticket_number,status,received_at,ready_at").eq("restaurant_id",restaurantId).in("order_id",orderIds):Promise.resolve({data:[],error:null}),
    orderIds.length?admin.from("hospitality_folio_charges").select("order_id,stay_id").eq("restaurant_id",restaurantId).in("order_id",orderIds):Promise.resolve({data:[],error:null}),
    orderIds.length?admin.from("hotel_guest_folio_food_charges").select("order_id,reservation_id,room_id,hotel_id").eq("restaurant_id",restaurantId).in("order_id",orderIds):Promise.resolve({data:[],error:null})
   ]);
   if(itemError)throw new Error("history_items_query_failed: "+itemError.message);
   if(ticketError)throw new Error("history_kitchen_tickets_query_failed: "+ticketError.message);
   if(chargeError)throw new Error("history_folio_charges_query_failed: "+chargeError.message);
   if(hotelChargeError)throw new Error("history_hotel_folio_charges_query_failed: "+hotelChargeError.message);
   // The folio charge is the durable link created with every room-service order.
   // Use it as a fallback for older orders whose hospitality_stay_id/room_id is blank.
   const chargeStayByOrder=new Map((folioCharges||[]).filter((x:any)=>x.order_id&&x.stay_id).map((x:any)=>[x.order_id,x.stay_id]));
   const stayIds=[...new Set([...(orders||[]).map((o:any)=>o.hospitality_stay_id),...(orders||[]).map((o:any)=>chargeStayByOrder.get(o.id))].filter(Boolean))];
   const {data:stayRows,error:stayError}=stayIds.length?await admin.from("hospitality_guest_stays").select("id,room_id").eq("restaurant_id",restaurantId).in("id",stayIds):{data:[],error:null};
   if(stayError)throw new Error("history_stays_query_failed: "+stayError.message);
   const roomIds=[...new Set([...(stayRows||[]).map((s:any)=>s.room_id),...(orders||[]).map((o:any)=>o.hospitality_room_id)].filter(Boolean))];
   const {data:rooms,error:roomError}=roomIds.length?await admin.from("hospitality_rooms").select("id,room_number").eq("restaurant_id",restaurantId).in("id",roomIds):{data:[],error:null};
   if(roomError)throw new Error("history_rooms_query_failed: "+roomError.message);
   const stayMap=new Map((stayRows||[]).map((s:any)=>[s.id,s.room_id]));
   const roomMap=new Map((rooms||[]).map((r:any)=>[r.id,r.room_number]));
   const hotelRoomIds=[...new Set((hotelCharges||[]).map((c:any)=>c.room_id).filter(Boolean))];
   const {data:hotelRooms,error:hotelRoomsError}=hotelRoomIds.length?await admin.from("hotel_rooms").select("id,room_number").in("id",hotelRoomIds):{data:[],error:null};
   if(hotelRoomsError)throw new Error("history_hotel_rooms_query_failed: "+hotelRoomsError.message);
   const hotelRoomMap=new Map((hotelRooms||[]).map((r:any)=>[r.id,r.room_number]));
   const hotelRoomByOrder=new Map((hotelCharges||[]).map((c:any)=>[c.order_id,hotelRoomMap.get(c.room_id)||null]));
   const itemMap=new Map<string,any[]>(),ticketMap=new Map<string,any[]>();
   for(const item of items||[]){const list=itemMap.get(item.order_id)||[];list.push(item);itemMap.set(item.order_id,list);}
   for(const ticket of tickets||[]){const list=ticketMap.get(ticket.order_id)||[];list.push(ticket);ticketMap.set(ticket.order_id,list);}
   return json(200,{orders:(orders||[]).map((o:any)=>({...o,restaurant_order_items:itemMap.get(o.id)||[],kitchen_tickets:ticketMap.get(o.id)||[],room_number:roomMap.get(o.hospitality_room_id)||roomMap.get(stayMap.get(o.hospitality_stay_id||chargeStayByOrder.get(o.id)))||hotelRoomByOrder.get(o.id)||null}))});
  }
  if(action==="folio"){
   const stayId=String(body.stay_id||"");if(!uuid.test(stayId))return json(400,{error:"invalid_stay_id"});
   if(body.stay_type==="hotel"){
    const {data:folio,error}=await admin.from("hotel_guest_folios").select("id,status,hotel_id,reservation_id,room_id,guest_id,created_at").eq("reservation_id",stayId).maybeSingle();
    if(error)throw new Error("hotel_folio_lookup_failed: "+error.message);
    if(!folio)return json(200,{folio:null,charges:[]});
    const {data:charges,error:chargeError}=await admin.from("hotel_guest_folio_charges").select("id,source_type,description,quantity,unit_amount_paise,amount_paise,source_id,created_at").eq("folio_id",folio.id).order("created_at",{ascending:true}).limit(500);
    if(chargeError)throw new Error("hotel_folio_charges_lookup_failed: "+chargeError.message);
    const {data:payments,error:paymentError}=await admin.from("hotel_guest_folio_payments").select("amount_paise").eq("folio_id",folio.id);
    if(paymentError)throw new Error("hotel_folio_payments_lookup_failed: "+paymentError.message);
    const total=(charges||[]).reduce((sum:number,c:any)=>sum+Number(c.amount_paise||0),0);
    const paid=(payments||[]).reduce((sum:number,p:any)=>sum+Number(p.amount_paise||0),0);
    return json(200,{folio:{...folio,total_paise:total,paid_paise:paid},charges:charges||[]});
   }
   const {data:folio,error}=await admin.from("hospitality_guest_folios").select("id,status,subtotal_paise,discount_paise,tax_paise,total_paise,paid_paise,updated_at").eq("restaurant_id",restaurantId).eq("stay_id",stayId).maybeSingle();
   if(error)throw error;
   if(!folio)return json(200,{folio:null,charges:[]});
   const {data:charges,error:chargeError}=await admin.from("hospitality_folio_charges").select("id,charge_type,description,quantity,unit_amount_paise,amount_paise,order_id,created_at").eq("restaurant_id",restaurantId).eq("folio_id",folio.id).order("created_at",{ascending:true}).limit(500);
   if(chargeError)throw chargeError;
   return json(200,{folio,charges:charges||[]});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){
  // Supabase PostgREST errors are plain objects, not always Error instances.
  // Preserve their message so failures never collapse into the misleading "unknown_error".
  const record=error&&typeof error==="object"?error as Record<string,unknown>:{};
  const raw=error instanceof Error?error.message:
   (typeof record.message==="string"?record.message:
    typeof record.details==="string"?record.details:
    typeof record.hint==="string"?record.hint:
    typeof record.code==="string"?record.code:
    typeof error==="string"?error:"unclassified_error");
  const detail=String(raw||"unclassified_error");
  console.error("hospitality-room-service",action,detail);
  // Expose only a stable diagnostic code; never return SQL, credentials or request payloads.
  const parts=detail.split(":");
  const prefix=(parts.shift()||"").replace(/[^a-z0-9_]/gi,"").slice(0,60);
  const diagnostic=parts.join(":").replace(/[^a-z0-9_ -]/gi," ").trim().replace(/\s+/g,"_").slice(0,100);
  const code=prefix||(`${action||"room_service"}_request_failed`);
  // Short sanitized PostgREST diagnostic; excludes SQL, tokens and request payloads.
  return json(500,{error:diagnostic?`${code}__${diagnostic}`:code});
 }
});
