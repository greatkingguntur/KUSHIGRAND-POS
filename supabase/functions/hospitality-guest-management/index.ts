import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// These endpoints authenticate every request with the caller's bearer token and verify active restaurant membership. Wildcard CORS is therefore safe here and supports the apex/www domains and deployment previews without preflight origin mismatches.
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-supabase-api-version, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version","Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Max-Age":"86400"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const docTypes=["passport","national_id","drivers_license","other"];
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
 const guestId=String(body.guest_id||"");
 if(["update","deactivate","add_document","list_documents","stay_history","create_document_upload","get_document_download"].includes(action)&&!uuid.test(guestId))return json(400,{error:"invalid_guest_id"});
 try{
  if(action==="list"){
   const search=String(body.search||"").trim().slice(0,100);
   let query=admin.from("hospitality_guests").select("id,full_name,mobile_number,email,address,notes,is_active,created_at,updated_at").eq("restaurant_id",restaurantId).eq("is_active",true).order("full_name").limit(200);
   if(search)query=query.or("full_name.ilike.%"+search.replace(/[^a-zA-Z0-9@+ .-]/g," ")+"%,mobile_number.ilike.%"+search.replace(/[%_,]/g," ")+"%,email.ilike.%"+search.replace(/[%_,]/g," ")+"%");
   const {data,error}=await query;if(error)throw error;
   return json(200,{guests:data||[]});
  }
  if(action==="stay_history"){
   const {data:guest,error:guestError}=await admin.from("hospitality_guests").select("id").eq("restaurant_id",restaurantId).eq("id",guestId).maybeSingle();
   if(guestError)throw guestError;if(!guest)return json(404,{error:"guest_not_found"});
   const {data:guestLinks,error:linksError}=await admin.from("hospitality_reservation_guests").select("reservation_id,is_primary").eq("restaurant_id",restaurantId).eq("guest_id",guestId);
   if(linksError)throw linksError;
   const primaryByReservation=new Map((guestLinks||[]).map((link)=>[link.reservation_id,link.is_primary]));
   const reservationIds=[...primaryByReservation.keys()];if(!reservationIds.length)return json(200,{stays:[]});
   const {data:stays,error:stayError}=await admin.from("hospitality_guest_stays").select("id,reservation_id,room_id,primary_guest_id,status,actual_check_in_at,expected_check_out_at,actual_check_out_at").eq("restaurant_id",restaurantId).in("reservation_id",reservationIds).order("actual_check_in_at",{ascending:false}).limit(100);
   if(stayError)throw stayError;
   const rows=stays||[],roomIds=[...new Set(rows.map((x)=>x.room_id))],stayReservationIds=[...new Set(rows.map((x)=>x.reservation_id))];
   const [roomsResult,reservationsResult]=await Promise.all([
    roomIds.length?admin.from("hospitality_rooms").select("id,room_number").eq("restaurant_id",restaurantId).in("id",roomIds):Promise.resolve({data:[],error:null}),
    stayReservationIds.length?admin.from("hospitality_reservations").select("id,booking_reference,check_in_at,check_out_at,status").eq("restaurant_id",restaurantId).in("id",stayReservationIds):Promise.resolve({data:[],error:null})
   ]);
   if(roomsResult.error)throw roomsResult.error;if(reservationsResult.error)throw reservationsResult.error;
   const roomMap=new Map((roomsResult.data||[]).map((x)=>[x.id,x.room_number]));
   const reservationMap=new Map((reservationsResult.data||[]).map((x)=>[x.id,x]));
   return json(200,{stays:rows.map((stay)=>({...stay,room_number:roomMap.get(stay.room_id)||null,is_primary_guest:primaryByReservation.get(stay.reservation_id)===true,reservation:reservationMap.get(stay.reservation_id)||null}))});
  }
  if(action==="create"||action==="update"){
   const fullName=String(body.full_name||"").trim(),mobile=body.mobile_number==null||body.mobile_number===""?null:String(body.mobile_number).trim(),email=body.email==null||body.email===""?null:String(body.email).trim().toLowerCase(),address=body.address==null||body.address===""?null:String(body.address).trim();
   if(fullName.length<1||fullName.length>160||(mobile!==null&&(mobile.length<5||mobile.length>25||!/^[+0-9() .-]+$/.test(mobile)))||(email!==null&&(email.length>254||!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)))||(address!==null&&address.length>1000))return json(400,{error:"invalid_guest_fields"});
   const values={full_name:fullName,mobile_number:mobile,email,address,notes:typeof body.notes==="string"?body.notes.trim().slice(0,1000)||null:null,updated_by:identity.user.id};
   if(action==="create"){
    const {data,error}=await admin.from("hospitality_guests").insert({...values,restaurant_id:restaurantId,created_by:identity.user.id}).select("id,full_name,mobile_number,email,address,notes,is_active,created_at").single();
    if(error)throw error;return json(201,{guest:data});
   }
   const {data,error}=await admin.from("hospitality_guests").update(values).eq("restaurant_id",restaurantId).eq("id",guestId).eq("is_active",true).select("id,full_name,mobile_number,email,address,notes,is_active,updated_at").maybeSingle();
   if(error)throw error;if(!data)return json(404,{error:"guest_not_found"});return json(200,{guest:data});
  }
  if(action==="deactivate"){
   const {data,error}=await admin.from("hospitality_guests").update({is_active:false,updated_by:identity.user.id}).eq("restaurant_id",restaurantId).eq("id",guestId).eq("is_active",true).select("id,is_active").maybeSingle();
   if(error)throw error;if(!data)return json(404,{error:"guest_not_found"});return json(200,{guest:data});
  }
  if(action==="create_document_upload"){
   const type=String(body.document_type||""),contentType=String(body.content_type||"");
   if(!docTypes.includes(type)||!["image/jpeg","image/png","application/pdf"].includes(contentType))return json(400,{error:"invalid_document_upload"});
   const {data:guest,error:guestError}=await admin.from("hospitality_guests").select("id").eq("restaurant_id",restaurantId).eq("id",guestId).eq("is_active",true).maybeSingle();
   if(guestError)throw guestError;if(!guest)return json(404,{error:"guest_not_found"});
   const extension=contentType==="image/jpeg"?"jpg":contentType==="image/png"?"png":"pdf";
   const path=restaurantId+"/"+guestId+"/"+crypto.randomUUID()+"."+extension;
   const {data,error}=await admin.storage.from("hospitality-guest-identity").createSignedUploadUrl(path);
   if(error)throw error;return json(200,{storage_path:path,token:data.token});
  }
  if(action==="add_document"){
   const type=String(body.document_type||""),path=String(body.storage_path||"").trim(),lastFour=body.document_last_four==null||body.document_last_four===""?null:String(body.document_last_four).trim();
   if(!docTypes.includes(type)||path.length<1||path.length>500||!path.startsWith(restaurantId+"/"+guestId+"/")||(lastFour!==null&&!/^[A-Za-z0-9]{4}$/.test(lastFour)))return json(400,{error:"invalid_document_reference"});
   const {data:guest,error:guestError}=await admin.from("hospitality_guests").select("id").eq("restaurant_id",restaurantId).eq("id",guestId).eq("is_active",true).maybeSingle();
   if(guestError)throw guestError;if(!guest)return json(404,{error:"guest_not_found"});
   const {data:stored,error:storageError}=await admin.storage.from("hospitality-guest-identity").createSignedUrl(path,60);
   if(storageError||!stored?.signedUrl)return json(400,{error:"uploaded_document_missing"});
   const {data,error}=await admin.from("hospitality_guest_identity_documents").insert({restaurant_id:restaurantId,guest_id:guestId,document_type:type,storage_path:path,document_last_four:lastFour,created_by:identity.user.id}).select("id,document_type,document_last_four,created_at").single();
   if(error)throw error;return json(201,{document:data});
  }
  if(action==="get_document_download"){
   const documentId=String(body.document_id||"");if(!uuid.test(documentId))return json(400,{error:"invalid_document_id"});
   const {data:document,error:documentError}=await admin.from("hospitality_guest_identity_documents").select("storage_path").eq("restaurant_id",restaurantId).eq("guest_id",guestId).eq("id",documentId).maybeSingle();
   if(documentError)throw documentError;if(!document)return json(404,{error:"document_not_found"});
   const {data,error}=await admin.storage.from("hospitality-guest-identity").createSignedUrl(document.storage_path,60);
   if(error)throw error;return json(200,{signed_url:data.signedUrl,expires_in_seconds:60});
  }
  if(action==="list_documents"){
   const {data,error}=await admin.from("hospitality_guest_identity_documents").select("id,document_type,document_last_four,created_at").eq("restaurant_id",restaurantId).eq("guest_id",guestId).order("created_at",{ascending:false}).limit(50);
   if(error)throw error;return json(200,{documents:data||[]});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){
  console.error("hospitality-guest-management failed",error);
  return json(500,{error:"guest_operation_failed"});
 }
});
