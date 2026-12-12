import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const types=["passport","national_id","driving_license","voter_id","visa","other"];
const clean=(v:unknown,max:number)=>typeof v==="string"?v.trim().slice(0,max):"";

Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!anon||!service)return json(503,{error:"server_not_configured"});
 let body:Record<string,unknown>;try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 if(!body||typeof body!=="object"||Array.isArray(body))return json(400,{error:"invalid_request"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const action=clean(body.action,40);
 const resolveBooking=async()=>{
  const slug=clean(body.property,160),reference=clean(body.booking_reference,40).toUpperCase(),code=clean(body.access_code,80).toUpperCase();
  if(slug.length<2||reference.length<4||code.length<8)throw new Error("booking_verification_failed");
  const {data:hotel,error:hotelError}=await admin.from("hotel_properties").select("id,restaurant_id,display_name,check_in_time,check_out_time")
   .eq("is_active",true).eq("public_booking_enabled",true).ilike("public_booking_slug",slug).maybeSingle();
  if(hotelError)throw hotelError;if(!hotel)throw new Error("booking_verification_failed");
  const {data:reservation,error}=await admin.from("hotel_reservations").select("id,hotel_id,guest_id,room_id,reservation_number,status,check_in_date,check_out_date,adults,children")
   .eq("hotel_id",hotel.id).eq("reservation_number",reference)
   .eq("guest_portal_access_hash",await (async()=>{const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(code));return [...new Uint8Array(digest)].map(x=>x.toString(16).padStart(2,"0")).join("");})()).maybeSingle();
  if(error)throw error;if(!reservation)throw new Error("booking_verification_failed");
  return {hotel,reservation};
 };
 const requireStaff=async(hotelId:string)=>{
  const authorization=req.headers.get("Authorization");
  if(!authorization?.startsWith("Bearer "))throw new Error("staff_authentication_required");
  const user=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data:{user:identity},error}=await user.auth.getUser();if(error||!identity)throw new Error("invalid_staff_session");
  const {data:hotel,error:hotelError}=await admin.from("hotel_properties").select("restaurant_id").eq("id",hotelId).maybeSingle();
  if(hotelError)throw hotelError;if(!hotel)throw new Error("hotel_not_found");
  const {data:membership,error:memberError}=await admin.from("restaurant_memberships").select("role")
   .eq("restaurant_id",hotel.restaurant_id).eq("user_id",identity.id).eq("status","active").maybeSingle();
  if(memberError)throw memberError;if(!membership||!["owner","manager"].includes(membership.role))throw new Error("owner_or_manager_required");
  return identity;
 };
 try{
  if(action==="lookup"){
   const {hotel,reservation}=await resolveBooking();
   const [{data:guest,error:guestError},{data:submission,error:submissionError},{data:room,error:roomError}]=await Promise.all([
    admin.from("hotel_guests").select("full_name,email,phone,address,nationality").eq("hotel_id",hotel.id).eq("id",reservation.guest_id).maybeSingle(),
    admin.from("hotel_guest_checkin_submissions").select("status,full_legal_name,additional_guests,staff_notes,created_at").eq("hotel_id",hotel.id).eq("reservation_id",reservation.id).maybeSingle(),
    reservation.room_id?admin.from("hotel_rooms").select("room_number,room_name").eq("hotel_id",hotel.id).eq("id",reservation.room_id).maybeSingle():Promise.resolve({data:null,error:null})
   ]);
   if(guestError)throw guestError;if(submissionError)throw submissionError;if(roomError)throw roomError;
   return json(200,{reservation:{reference:reservation.reservation_number,status:reservation.status,check_in:reservation.check_in_date,check_out:reservation.check_out_date,adults:reservation.adults,children:reservation.children,room:room||null},guest:guest||{},submission:submission||null,hotel:{name:hotel.display_name,check_in_time:hotel.check_in_time}});
  }
  if(action==="upload"){
   const {hotel,reservation}=await resolveBooking();
   if(reservation.status!=="confirmed")return json(409,{error:"reservation_not_eligible"});
   const mime=clean(body.content_type,80),base64=clean(body.file_base64,15000000),filename=clean(body.file_name,160);
   if(!["application/pdf","image/jpeg","image/png"].includes(mime)||!base64||!filename)return json(400,{error:"invalid_document"});
   const bytes=Uint8Array.from(atob(base64.replace(/^data:[^,]+,/,"")),c=>c.charCodeAt(0));
   if(bytes.length<1||bytes.length>10485760)return json(413,{error:"document_too_large"});
   const ext=mime==="application/pdf"?"pdf":mime==="image/jpeg"?"jpg":"png";
   const path=hotel.id+"/"+reservation.guest_id+"/"+crypto.randomUUID()+"."+ext;
   const {error}=await admin.storage.from("hotel-guest-identity").upload(path,bytes,{contentType:mime,upsert:false});
   if(error)throw error;
   return json(200,{storage_path:path,file_name:filename,content_type:mime});
  }
  if(action==="submit"){
   const {hotel,reservation}=await resolveBooking();
   if(!["confirmed","checked_in"].includes(reservation.status))return json(409,{error:"reservation_not_eligible"});
   const fullName=clean(body.full_legal_name,160),email=clean(body.email,254).toLowerCase(),phone=clean(body.phone,25),address=clean(body.address,1000),nationality=clean(body.nationality,100);
   const documentType=clean(body.document_type,40),storagePath=clean(body.document_storage_path,500),lastFour=clean(body.document_last_four,4);
   if(fullName.length<2||!/^\S+@\S+\.\S+$/.test(email)||phone.replace(/\D/g,"").length<7||address.length<5||!types.includes(documentType)||!storagePath.startsWith(hotel.id+"/"+reservation.guest_id+"/")||storagePath.length<20||(lastFour!==""&&!/^[A-Za-z0-9]{4}$/.test(lastFour)))
    return json(400,{error:"invalid_guest_registration"});
   const guests=Array.isArray(body.additional_guests)?body.additional_guests:[];
   if(guests.length>19||guests.some((g:any)=>!g||clean(g.full_legal_name,160).length<2||!types.includes(clean(g.document_type,40))))return json(400,{error:"invalid_additional_guests"});
   const {data:stored,error:storedError}=await admin.storage.from("hotel-guest-identity").createSignedUrl(storagePath,60);
   if(storedError||!stored?.signedUrl)return json(400,{error:"uploaded_document_missing"});
   const {error:guestError}=await admin.from("hotel_guests").update({full_name:fullName,email,phone,address,nationality,id_document_type:documentType,id_document_reference:lastFour||null,updated_at:new Date().toISOString()})
    .eq("hotel_id",hotel.id).eq("id",reservation.guest_id);
   if(guestError)throw guestError;
   const {data:submission,error}=await admin.from("hotel_guest_checkin_submissions").upsert({
    hotel_id:hotel.id,reservation_id:reservation.id,guest_id:reservation.guest_id,full_legal_name:fullName,email,phone,address,nationality,
    document_type:documentType,document_last_four:lastFour||null,document_storage_path:storagePath,
    additional_guests:guests.map((g:any)=>({full_legal_name:clean(g.full_legal_name,160),document_type:clean(g.document_type,40),document_last_four:clean(g.document_last_four,4)||null,nationality:clean(g.nationality,100)||null})),
    guest_notes:clean(body.guest_notes,1000)||null,status:"pending",staff_notes:null,reviewed_by:null,reviewed_at:null,updated_at:new Date().toISOString()
   },{onConflict:"hotel_id,reservation_id"}).select("id,status").single();
   if(error)throw error;
   return json(200,{submission, message:"Registration received. Hotel staff must verify your identity before final check-in."});
  }
  if(action==="staff_list"){
   const hotelId=clean(body.hotel_id,36);if(!uuid.test(hotelId))return json(400,{error:"invalid_hotel_id"});
   await requireStaff(hotelId);
   const {data:rows,error}=await admin.from("hotel_guest_checkin_submissions").select("*").eq("hotel_id",hotelId).eq("status","pending").order("created_at",{ascending:true}).limit(100);
   if(error)throw error;
   const results=[];
   for(const row of rows||[]){
    const [{data:reservation},{data:guest},{data:room},{data:doc}]=await Promise.all([
     admin.from("hotel_reservations").select("reservation_number,status,check_in_date,check_out_date,room_id").eq("hotel_id",hotelId).eq("id",row.reservation_id).maybeSingle(),
     admin.from("hotel_guests").select("full_name,email,phone").eq("hotel_id",hotelId).eq("id",row.guest_id).maybeSingle(),
     admin.from("hotel_rooms").select("room_number").eq("hotel_id",hotelId).eq("id",(await admin.from("hotel_reservations").select("room_id").eq("hotel_id",hotelId).eq("id",row.reservation_id).maybeSingle()).data?.room_id||"").maybeSingle(),
     admin.storage.from("hotel-guest-identity").createSignedUrl(row.document_storage_path,300)
    ]);
    results.push({...row,reservation,guest,room,document_url:doc.data?.signedUrl||null});
   }
   return json(200,{submissions:results});
  }
  if(action==="staff_review"){
   const hotelId=clean(body.hotel_id,36),submissionId=clean(body.submission_id,36),decision=clean(body.decision,20),staffNotes=clean(body.staff_notes,1000);
   if(!uuid.test(hotelId)||!uuid.test(submissionId)||!["approve","reject"].includes(decision))return json(400,{error:"invalid_review"});
   const identity=await requireStaff(hotelId);
   const {data:submission,error}=await admin.from("hotel_guest_checkin_submissions").select("*").eq("hotel_id",hotelId).eq("id",submissionId).maybeSingle();
   if(error)throw error;if(!submission)return json(404,{error:"submission_not_found"});if(submission.status!=="pending")return json(409,{error:"submission_already_reviewed"});
   const {data:reservation,error:reservationError}=await admin.from("hotel_reservations").select("id,status,room_id,reservation_number").eq("hotel_id",hotelId).eq("id",submission.reservation_id).maybeSingle();
   if(reservationError)throw reservationError;if(!reservation||reservation.status!=="confirmed")return json(409,{error:"reservation_not_eligible_for_checkin"});
   if(decision==="approve"){
    if(!reservation.room_id)return json(409,{error:"room_assignment_required_before_checkin"});
    const {error:updateError}=await admin.from("hotel_reservations").update({status:"checked_in",checked_in_at:new Date().toISOString(),updated_at:new Date().toISOString()}).eq("hotel_id",hotelId).eq("id",reservation.id).eq("status","confirmed");
    if(updateError)throw updateError;
   }
   const {data:updated,error:updateSubmissionError}=await admin.from("hotel_guest_checkin_submissions").update({
    status:decision==="approve"?"approved":"rejected",staff_notes:staffNotes||null,reviewed_by:identity.id,reviewed_at:new Date().toISOString(),updated_at:new Date().toISOString()
   }).eq("hotel_id",hotelId).eq("id",submissionId).select("id,status").single();
   if(updateSubmissionError)throw updateSubmissionError;
   const {error:auditError}=await admin.from("hotel_audit_events").insert({hotel_id:hotelId,actor_user_id:identity.id,action:"guest_digital_checkin_"+decision,entity_type:"guest_checkin_submission",entity_id:submissionId,details:{reservation_id:submission.reservation_id,reservation_number:reservation.reservation_number}});if(auditError)throw auditError;
   return json(200,{submission:updated,reservation_status:decision==="approve"?"checked_in":"confirmed"});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){
  const message=error instanceof Error?error.message:"guest_checkin_failed";
  const status=message==="booking_verification_failed"?404:message==="owner_or_manager_required"?403:400;
  return json(status,{error:message});
 }
});
