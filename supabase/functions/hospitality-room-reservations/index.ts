import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// These endpoints authenticate every request with the caller's bearer token and verify active restaurant membership. Wildcard CORS is therefore safe here and supports the apex/www domains and deployment previews without preflight origin mismatches.
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-supabase-api-version, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version","Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Max-Age":"86400"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const validDate=(v:unknown)=>typeof v==="string"&&Number.isFinite(Date.parse(v));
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
 let body:Record<string,unknown>;
 try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 if(!body||typeof body!=="object"||Array.isArray(body))return json(400,{error:"invalid_request"});
 const restaurantId=String(body.restaurant_id||""),action=String(body.action||"");
 if(!uuid.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const logRoomConflict=async(operation:string,roomId:string,reservationId:string|null,request:Record<string,unknown>,failure:{code?:string,message?:string})=>{
  const {error:logError}=await admin.from("hospitality_room_reservation_conflicts").insert({
   restaurant_id:restaurantId,room_id:roomId,reservation_id:reservationId,operation,
   request_payload:request,conflict_code:failure.code||"23P01",
   conflict_message:String(failure.message||"Room allocation conflict").slice(0,500),actor_id:identity.user.id
  });
  if(logError)console.error("Unable to persist room allocation conflict audit",logError);
 };
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(membershipError)return json(500,{error:"membership_lookup_failed"});
 if(!membership||!["owner","manager"].includes(membership.role))return json(403,{error:"owner_or_manager_required"});
 try{
  if(action==="availability"){
   const roomId=String(body.room_id||""),checkIn=body.check_in_at,checkOut=body.check_out_at;
   if(!uuid.test(roomId)||!validDate(checkIn)||!validDate(checkOut)||Date.parse(String(checkOut))<=Date.parse(String(checkIn)))return json(400,{error:"invalid_reservation_period"});
   const {data:room,error:roomError}=await admin.from("hospitality_rooms").select("id,room_number,room_type_id,status,capacity,tariff_paise,tariff_basis").eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).maybeSingle();
   if(roomError)throw roomError;if(!room)return json(404,{error:"room_not_found"});
   if(["cleaning","maintenance","checkout_pending"].includes(room.status))return json(200,{available:false,reason:"room_status_unavailable"});
   const {data:conflicts,error}=await admin.from("hospitality_reservations").select("id,booking_reference,check_in_at,check_out_at,status").eq("restaurant_id",restaurantId).eq("room_id",roomId).in("status",["pending","confirmed","checked_in"]).lt("check_in_at",String(checkOut)).gt("check_out_at",String(checkIn)).limit(20);
   if(error)throw error;
   return json(200,{available:(conflicts||[]).length===0,room,conflicts:conflicts||[]});
  }
  if(action==="list"){
   let query=admin.from("hospitality_reservations").select("id,room_id,booking_reference,status,check_in_at,check_out_at,primary_guest_id,guest_count,advance_amount_paise,advance_payment_mode,created_at").eq("restaurant_id",restaurantId).order("check_in_at",{ascending:true}).limit(300);
   if(validDate(body.from))query=query.gte("check_out_at",String(body.from));
   if(validDate(body.to))query=query.lt("check_in_at",String(body.to));
   if(body.status&&["pending","confirmed","cancelled","checked_in","checked_out","no_show"].includes(String(body.status)))query=query.eq("status",String(body.status));
   if(uuid.test(String(body.room_id||"")))query=query.eq("room_id",String(body.room_id));
   if(typeof body.search==="string"&&body.search.trim()){const term=body.search.trim().replace(/[%,_]/g," ").slice(0,60);query=query.ilike("booking_reference","%"+term+"%");}
   const {data,error}=await query;if(error)throw error;
   const reservations=data||[];
   if(!reservations.length)return json(200,{reservations:[]});
   const reservationIds=reservations.map(item=>item.id);
   const {data:links,error:linksError}=await admin.from("hospitality_reservation_guests").select("reservation_id,guest_id,is_primary").eq("restaurant_id",restaurantId).in("reservation_id",reservationIds);
   if(linksError)throw linksError;
   const guestIds=[...new Set((links||[]).map(item=>item.guest_id))];
   const {data:profiles,error:profilesError}=guestIds.length?await admin.from("hospitality_guests").select("id,full_name,mobile_number,email").eq("restaurant_id",restaurantId).in("id",guestIds):{data:[],error:null};
   if(profilesError)throw profilesError;
   const profileMap=new Map((profiles||[]).map(item=>[item.id,item]));
   const guestMap=new Map();
   for(const link of links||[]){const profile=profileMap.get(link.guest_id);if(!profile)continue;const rows=guestMap.get(link.reservation_id)||[];rows.push({...profile,is_primary:link.is_primary});guestMap.set(link.reservation_id,rows);}
   const {data:stays,error:staysError}=await admin.from("hospitality_guest_stays").select("id,reservation_id,status,actual_check_in_at,expected_check_out_at,actual_check_out_at").eq("restaurant_id",restaurantId).in("reservation_id",reservationIds);
   if(staysError)throw staysError;
   const stayMap=new Map((stays||[]).map(item=>[item.reservation_id,item]));
   return json(200,{reservations:reservations.map(item=>({...item,guests:guestMap.get(item.id)||[],stay:stayMap.get(item.id)||null}))});
  }
  if(action==="create"){
   const roomId=String(body.room_id||""),checkIn=body.check_in_at,checkOut=body.check_out_at;
   const guests=body.guest_ids;
   if(!uuid.test(roomId)||!validDate(checkIn)||!validDate(checkOut)||Date.parse(String(checkOut))<=Date.parse(String(checkIn))||!Array.isArray(guests)||guests.length<1||guests.length>50||!guests.every(x=>typeof x==="string"&&uuid.test(x)))return json(400,{error:"invalid_reservation_fields"});
   const primary=String(body.primary_guest_id||"");
   if(!uuid.test(primary)||!guests.includes(primary))return json(400,{error:"primary_guest_must_be_in_guest_list"});
   const advance=body.advance_amount_paise==null?0:Number(body.advance_amount_paise);
   const mode=body.advance_payment_mode==null||body.advance_payment_mode===""?null:String(body.advance_payment_mode);
   if(!Number.isSafeInteger(advance)||advance<0||(advance>0&&!["cash","upi","card"].includes(String(mode)))||(mode!==null&&!["cash","upi","card"].includes(mode)))return json(400,{error:"invalid_advance_payment"});
   const {data,error}=await admin.rpc("hospitality_create_reservation",{p_restaurant_id:restaurantId,p_room_id:roomId,p_check_in_at:new Date(String(checkIn)).toISOString(),p_check_out_at:new Date(String(checkOut)).toISOString(),p_guest_ids:guests,p_primary_guest_id:primary,p_special_requests:typeof body.special_requests==="string"?body.special_requests.trim().slice(0,2000):null,p_advance_amount_paise:advance,p_advance_payment_mode:mode,p_advance_reference:typeof body.advance_reference==="string"?body.advance_reference.trim().slice(0,120):null,p_created_by:identity.user.id});
   if(error){if(error.message.includes("room_already_reserved")||error.message.includes("room_unavailable")){await logRoomConflict("create",roomId,null,{room_id:roomId,check_in_at:checkIn,check_out_at:checkOut},error);return json(409,{error:error.message.includes("room_already_reserved")?"room_already_reserved":"room_unavailable"});}if(error.message.includes("guest_not_found"))return json(400,{error:"guest_not_found_or_inactive"});if(error.message.includes("invalid_"))return json(400,{error:"invalid_reservation"});throw error;}
   return json(201,{reservation:data});
  }
  if(action==="extend_stay"){
   const stayId=String(body.stay_id||""),checkOut=body.expected_check_out_at;
   if(!uuid.test(stayId)||!validDate(checkOut))return json(400,{error:"invalid_stay_extension"});
   const {data,error}=await admin.rpc("hospitality_extend_stay",{p_restaurant_id:restaurantId,p_stay_id:stayId,p_new_expected_check_out_at:new Date(String(checkOut)).toISOString(),p_actor_user_id:identity.user.id});
   if(error){
    const m=error.message||"";
    if(m.includes("stay_not_found"))return json(404,{error:"stay_not_found"});
    if(m.includes("stay_not_active"))return json(409,{error:"stay_not_active"});
    if(m.includes("checkout_must_be_later"))return json(400,{error:"checkout_must_be_later"});
    if(m.includes("room_already_reserved")||m.includes("room_unavailable"))return json(409,{error:"room_unavailable_for_extension"});
    throw error;
   }
   return json(200,{stay:data});
  }
  if(action==="change_room"){
   const stayId=String(body.stay_id||""),newRoomId=String(body.new_room_id||"");
   if(!uuid.test(stayId)||!uuid.test(newRoomId))return json(400,{error:"invalid_room_transfer_fields"});
   const {data,error}=await admin.rpc("hospitality_change_stay_room",{p_restaurant_id:restaurantId,p_stay_id:stayId,p_new_room_id:newRoomId,p_actor_user_id:identity.user.id});
   if(error){
    const m=error.message||"";
    if(m.includes("stay_not_found"))return json(404,{error:"stay_not_found"});
    if(m.includes("room_not_transfer_eligible")||m.includes("room_already_reserved")||m.includes("room_capacity_exceeded"))return json(409,{error:m.includes("capacity")?"room_capacity_exceeded":"room_not_transfer_eligible"});
    if(m.includes("same_room"))return json(400,{error:"same_room_selected"});
    if(m.includes("stay_not_active"))return json(409,{error:"stay_not_active"});
    throw error;
   }
   return json(200,{stay:data});
  }
  if(action==="check_in"){
   const reservationId=String(body.reservation_id||"");
   if(!uuid.test(reservationId))return json(400,{error:"invalid_reservation_id"});
   const actual=body.actual_check_in_at==null?new Date().toISOString():body.actual_check_in_at;
   if(!validDate(actual))return json(400,{error:"invalid_check_in_time"});
   const {data,error}=await admin.rpc("hospitality_check_in_reservation",{p_restaurant_id:restaurantId,p_reservation_id:reservationId,p_actor_user_id:identity.user.id,p_actual_check_in_at:new Date(String(actual)).toISOString(),p_notes:typeof body.notes==="string"?body.notes.trim().slice(0,2000):null});
   if(error){
    const m=error.message||"";
    if(m.includes("reservation_not_found"))return json(404,{error:"reservation_not_found"});
    if(m.includes("not_checkin_eligible"))return json(409,{error:"reservation_not_checkin_eligible"});
    if(m.includes("room_not_checkin_eligible")||m.includes("room_has_active_stay")||m.includes("room_already_reserved"))return json(409,{error:"room_not_checkin_eligible"});
    if(m.includes("capacity_exceeded"))return json(409,{error:"room_capacity_exceeded"});
    if(m.includes("checkout_must_be_after"))return json(400,{error:"invalid_check_in_time"});
    throw error;
   }
   return json(200,{stay:data});
  }
  if(action==="check_out"){
   const stayId=String(body.stay_id||"");
   if(!uuid.test(stayId))return json(400,{error:"invalid_stay_id"});
   const actual=body.actual_check_out_at==null?new Date().toISOString():body.actual_check_out_at;
   if(!validDate(actual))return json(400,{error:"invalid_check_out_time"});
   const {data,error}=await admin.rpc("hospitality_check_out_stay",{p_restaurant_id:restaurantId,p_stay_id:stayId,p_actor_user_id:identity.user.id,p_actual_check_out_at:new Date(String(actual)).toISOString(),p_notes:typeof body.notes==="string"?body.notes.trim().slice(0,2000):null});
   if(error){
    const m=error.message||"";
    if(m.includes("stay_not_found"))return json(404,{error:"stay_not_found"});
    if(m.includes("already_checked_out"))return json(409,{error:"stay_already_checked_out"});
    if(m.includes("checkout_before_checkin"))return json(400,{error:"invalid_check_out_time"});
    throw error;
   }
   return json(200,{stay:data});
  }
  const reservationId=String(body.reservation_id||"");
  if(!uuid.test(reservationId))return json(400,{error:"invalid_reservation_id"});
  if(action==="update"){
   const roomId=String(body.room_id||""),checkIn=body.check_in_at,checkOut=body.check_out_at;
   if(!uuid.test(roomId)||!validDate(checkIn)||!validDate(checkOut)||Date.parse(String(checkOut))<=Date.parse(String(checkIn)))return json(400,{error:"invalid_reservation_period"});
   const {data,error}=await admin.rpc("hospitality_update_reservation",{p_restaurant_id:restaurantId,p_reservation_id:reservationId,p_check_in_at:new Date(String(checkIn)).toISOString(),p_check_out_at:new Date(String(checkOut)).toISOString(),p_room_id:roomId,p_updated_by:identity.user.id});
   if(error){if(error.message.includes("room_already_reserved")||error.message.includes("room_unavailable")){await logRoomConflict("update",roomId,reservationId,{room_id:roomId,check_in_at:checkIn,check_out_at:checkOut},error);return json(409,{error:"room_unavailable"});}if(error.message.includes("not_modifiable"))return json(409,{error:"reservation_not_modifiable"});throw error;}
   return json(200,{reservation:data});
  }
  if(action==="cancel"){
   const reason=typeof body.reason==="string"?body.reason.trim().slice(0,1000):null;
   const {data,error}=await admin.rpc("hospitality_cancel_reservation",{p_restaurant_id:restaurantId,p_reservation_id:reservationId,p_reason:reason,p_updated_by:identity.user.id});
   if(error){if(error.message.includes("not_cancellable"))return json(409,{error:"reservation_not_cancellable"});throw error;}
   return json(200,{reservation:data});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){console.error("hospitality-room-reservations failed",error);return json(500,{error:"reservation_operation_failed"});}
});
