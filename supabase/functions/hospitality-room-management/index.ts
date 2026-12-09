import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// These endpoints authenticate every request with the caller's bearer token and verify active restaurant membership. Wildcard CORS is therefore safe here and supports the apex/www domains and deployment previews without preflight origin mismatches.
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-supabase-api-version, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version","Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Max-Age":"86400"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const statuses=["available","reserved","occupied","cleaning","maintenance","checkout_pending"];
const transitions:Record<string,string[]>={available:["reserved","occupied","cleaning","maintenance"],reserved:["available","occupied"],occupied:["cleaning","checkout_pending"],checkout_pending:["cleaning","occupied"],cleaning:["available","maintenance"],maintenance:["cleaning","available"]};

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
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(membershipError)return json(500,{error:"membership_lookup_failed"});
 if(!membership||!["owner","manager"].includes(membership.role))return json(403,{error:"owner_or_manager_required"});
 const roomId=String(body.room_id||"");
 const roomTypeId=String(body.room_type_id||"");
 if(["update_type","deactivate_type"].includes(action)&&!uuid.test(roomTypeId))return json(400,{error:"invalid_room_type_id"});
 if(["update","deactivate","set_status"].includes(action)&&!uuid.test(roomId))return json(400,{error:"invalid_room_id"});
 try{
  if(action==="list_types"){
   const {data,error}=await admin.from("hospitality_room_types").select("id,name,description,default_capacity,amenities,is_active,updated_at").eq("restaurant_id",restaurantId).eq("is_active",true).order("name").limit(200);
   if(error)throw error;return json(200,{room_types:data||[]});
  }
  if(action==="create_type"||action==="update_type"){
   const name=String(body.name||"").trim(),capacity=body.default_capacity??2;
   if(name.length<1||name.length>80||!Number.isInteger(capacity as number)||(capacity as number)<1||(capacity as number)>50)return json(400,{error:"invalid_room_type_fields"});
   const amenities=Array.isArray(body.amenities)?body.amenities.filter((x)=>typeof x==="string").map((x)=>x.trim()).filter(Boolean).slice(0,40):[];
   const values={name,description:typeof body.description==="string"?body.description.trim().slice(0,500)||null:null,default_capacity:capacity,amenities};
   if(action==="create_type"){
    const {data,error}=await admin.from("hospitality_room_types").insert({...values,restaurant_id:restaurantId}).select("*").single();
    if(error){if(error.code==="23505")return json(409,{error:"room_type_name_already_exists"});throw error;}
    return json(201,{room_type:data});
   }
   const {data,error}=await admin.from("hospitality_room_types").update({...values,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",roomTypeId).eq("is_active",true).select("*").maybeSingle();
   if(error){if(error.code==="23505")return json(409,{error:"room_type_name_already_exists"});throw error;}
   if(!data)return json(404,{error:"room_type_not_found"});
   return json(200,{room_type:data});
  }
  if(action==="deactivate_type"){
   const {data,error}=await admin.from("hospitality_room_types").update({is_active:false,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",roomTypeId).eq("is_active",true).select("id,is_active").maybeSingle();
   if(error)throw error;if(!data)return json(404,{error:"room_type_not_found"});
   return json(200,{room_type:data});
  }
  if(action==="list"){
   let query=admin.from("hospitality_rooms").select("id,room_number,room_name,floor_number,room_type_id,capacity,amenities,tariff_paise,tariff_basis,status,is_active,updated_at").eq("restaurant_id",restaurantId).eq("is_active",true).order("floor_number").order("room_number");
   if(typeof body.floor_number==="number"&&Number.isInteger(body.floor_number))query=query.eq("floor_number",body.floor_number);
   if(typeof body.status==="string"&&statuses.includes(body.status))query=query.eq("status",body.status);
   const {data,error}=await query.limit(500);if(error)throw error;
   return json(200,{rooms:data||[]});
  }
  if(action==="create"||action==="update"){
   const roomNumber=String(body.room_number||"").trim(),floor=body.floor_number??0,capacity=body.capacity??2,tariff=body.tariff_paise??0,basis=String(body.tariff_basis||"per_night");
   if(roomNumber.length<1||roomNumber.length>20||!Number.isInteger(floor as number)||(floor as number)<-5||(floor as number)>250||!Number.isInteger(capacity as number)||(capacity as number)<1||(capacity as number)>50||!Number.isSafeInteger(tariff as number)||(tariff as number)<0||!["per_night","per_day","per_hour"].includes(basis))return json(400,{error:"invalid_room_fields"});
   const typeId=body.room_type_id==null||body.room_type_id===""?null:String(body.room_type_id);
   if(typeId!==null&&!uuid.test(typeId))return json(400,{error:"invalid_room_type_id"});
   const amenities=Array.isArray(body.amenities)?body.amenities.filter((x)=>typeof x==="string").map((x)=>x.trim()).filter(Boolean).slice(0,40):[];
   const values={room_number:roomNumber,floor_number:floor,room_name:typeof body.room_name==="string"?body.room_name.trim().slice(0,80)||null:null,room_type_id:typeId,capacity,amenities,tariff_paise:tariff,tariff_basis:basis,updated_by:identity.user.id};
   if(action==="create"){
    const {data,error}=await admin.from("hospitality_rooms").insert({...values,restaurant_id:restaurantId,created_by:identity.user.id}).select("*").single();
    if(error){if(error.code==="23505")return json(409,{error:"room_number_already_exists"});throw error;}
    return json(201,{room:data});
   }
   const {data,error}=await admin.from("hospitality_rooms").update(values).eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).select("*").maybeSingle();
   if(error){if(error.code==="23505")return json(409,{error:"room_number_already_exists"});throw error;}
   if(!data)return json(404,{error:"room_not_found"});
   return json(200,{room:data});
  }
  if(action==="set_status"){
   const next=String(body.status||"");
   if(!statuses.includes(next))return json(400,{error:"invalid_room_status"});
   const {data:room,error:readError}=await admin.from("hospitality_rooms").select("status").eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).maybeSingle();
   if(readError)throw readError;if(!room)return json(404,{error:"room_not_found"});
   if(room.status===next)return json(200,{unchanged:true,status:next});
   if(!transitions[room.status]?.includes(next))return json(409,{error:"invalid_room_status_transition",from:room.status,to:next});
   const {data,error}=await admin.from("hospitality_rooms").update({status:next,updated_by:identity.user.id}).eq("restaurant_id",restaurantId).eq("id",roomId).eq("status",room.status).select("id,status,updated_at").maybeSingle();
   if(error)throw error;if(!data)return json(409,{error:"room_status_changed_concurrently"});
   return json(200,{room:data});
  }
  if(action==="deactivate"){
   const {data:room,error:readError}=await admin.from("hospitality_rooms").select("status").eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).maybeSingle();
   if(readError)throw readError;if(!room)return json(404,{error:"room_not_found"});
   if(!["available","maintenance"].includes(room.status))return json(409,{error:"room_must_be_available_before_delete",status:room.status});
   const {data:activeStay,error:stayError}=await admin.from("hospitality_guest_stays").select("id").eq("restaurant_id",restaurantId).eq("room_id",roomId).eq("status","active").limit(1).maybeSingle();
   if(stayError)throw stayError;
   if(activeStay)return json(409,{error:"room_has_active_stay"});
   const {data:activeReservation,error:reservationError}=await admin.from("hospitality_reservations").select("id,status").eq("restaurant_id",restaurantId).eq("room_id",roomId).in("status",["pending","confirmed","checked_in"]).limit(1).maybeSingle();
   if(reservationError)throw reservationError;
   if(activeReservation)return json(409,{error:"room_has_active_reservation"});
   // Soft-delete: preserve historical guest, reservation, stay and audit references.
   const {data,error}=await admin.from("hospitality_rooms").update({is_active:false,updated_by:identity.user.id}).eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).in("status",["available","maintenance"]).select("id,is_active").maybeSingle();
   if(error)throw error;if(!data)return json(409,{error:"room_changed_concurrently"});
   return json(200,{room:data,deleted:true,mode:"archived"});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){
  const dbError=error as {code?:string;message?:string;details?:string;hint?:string};
  const code=String(dbError?.code||"");
  // A missing Hospitality relation/column means the database migration has not
  // reached this project (or the deployed schema is behind the function).
  if(code==="42P01"||code==="PGRST205"||code==="42703"||code==="PGRST204"){
   console.error("hospitality-room-management schema is not ready",{code,message:dbError?.message,details:dbError?.details,hint:dbError?.hint});
   return json(503,{error:"hospitality_schema_not_ready",message:"Hospitality database schema is not installed or is out of date. Apply the pending Supabase migrations, including 202612260001_hospitality_room_management.sql, then retry."});
  }
  console.error("hospitality-room-management failed",{code:code||"unknown",message:dbError?.message,details:dbError?.details,hint:dbError?.hint});
  return json(500,{error:"room_operation_failed",message:"The room operation failed on the server. Check the hospitality-room-management Edge Function logs for the database error code."});
 }
});
