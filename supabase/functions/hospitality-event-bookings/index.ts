import {createClient} from "https://esm.sh/@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(s:number,b:Record<string,unknown>)=>new Response(JSON.stringify(b),{status:s,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i,types=["bni_meeting","doctor_meeting","birthday_party","business_meeting","conference","other"];
const date=(v:unknown)=>typeof v==="string"&&Number.isFinite(Date.parse(v));
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");if(!url||!anon||!key)return json(503,{error:"server_not_configured"});
 const auth=req.headers.get("Authorization");if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}}),{data:identity,error:ie}=await user.auth.getUser();if(ie||!identity.user)return json(401,{error:"invalid_session"});
 let b:Record<string,unknown>;try{b=await req.json();}catch{return json(400,{error:"invalid_json"});}
 if(!b||typeof b!=="object"||Array.isArray(b))return json(400,{error:"invalid_request"});
 const restaurant=String(b.restaurant_id||""),action=String(b.action||"");if(!uuid.test(restaurant))return json(400,{error:"invalid_restaurant_id"});
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}}),{data:member,error:me}=await db.from("restaurant_memberships").select("role").eq("restaurant_id",restaurant).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(me)return json(500,{error:"membership_lookup_failed"});if(!member||!["owner","manager","receptionist"].includes(member.role))return json(403,{error:"booking_role_required"});
 try{
 if(action==="list"){let q=db.from("web_pos_hall_bookings").select("*").eq("restaurant_id",restaurant).order("starts_at").limit(500);if(date(b.from))q=q.gte("starts_at",String(b.from));if(date(b.to))q=q.lt("starts_at",String(b.to));const {data,error}=await q;if(error)throw error;return json(200,{bookings:data||[]});}
 if(action==="create"||action==="update"){
 const id=String(b.booking_id||""),hall=String(b.hall_id||""),name=String(b.event_name||"").trim(),kind=String(b.event_type||""),organiser=String(b.organiser_name||"").trim(),start=String(b.starts_at||""),end=String(b.ends_at||""),guests=b.expected_guests,total=b.total_amount_paise??0,advance=b.advance_amount_paise??0;
 if(action==="update"&&!uuid.test(id)||!uuid.test(hall)||!name||name.length>160||!types.includes(kind)||!organiser||organiser.length>160||!date(start)||!date(end)||Date.parse(end)<=Date.parse(start)||!Number.isInteger(guests)||Number(guests)<1||!Number.isSafeInteger(total)||Number(total)<0||!Number.isSafeInteger(advance)||Number(advance)<0||Number(advance)>Number(total))return json(400,{error:"invalid_booking_fields"});
 const {data:h,error:he}=await db.from("web_pos_halls").select("capacity,is_active").eq("restaurant_id",restaurant).eq("id",hall).maybeSingle();if(he)throw he;if(!h||!h.is_active)return json(404,{error:"active_hall_not_found"});if(Number(guests)>h.capacity)return json(400,{error:"guest_count_exceeds_hall_capacity"});
 const values={hall_id:hall,event_name:name,event_type:kind,organiser_name:organiser,organiser_mobile:b.organiser_mobile?String(b.organiser_mobile).slice(0,25):null,organiser_email:b.organiser_email?String(b.organiser_email).slice(0,254).toLowerCase():null,starts_at:start,ends_at:end,expected_guests:guests,event_requirements:typeof b.event_requirements==="string"?b.event_requirements.slice(0,3000):null,total_amount_paise:total,advance_amount_paise:advance,updated_by:identity.user.id,updated_at:new Date().toISOString()};
 const q=action==="create"?db.from("web_pos_hall_bookings").insert({...values,restaurant_id:restaurant,created_by:identity.user.id}):db.from("web_pos_hall_bookings").update(values).eq("restaurant_id",restaurant).eq("id",id).in("status",["pending","confirmed"]);
 const {data,error}=await q.select("*").maybeSingle();if(error){if(error.code==="23P01")return json(409,{error:"hall_booking_overlap"});throw error;}if(!data)return json(404,{error:"booking_not_found"});return json(action==="create"?201:200,{booking:data});
 }
 if(action==="set_status"){const id=String(b.booking_id||""),status=String(b.status||"");if(!uuid.test(id)||!["confirmed","cancelled","completed"].includes(status))return json(400,{error:"invalid_booking_status"});const {data,error}=await db.from("web_pos_hall_bookings").update({status,updated_by:identity.user.id,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurant).eq("id",id).in("status",["pending","confirmed"]).select("*").maybeSingle();if(error)throw error;if(!data)return json(404,{error:"booking_not_found"});return json(200,{booking:data});}
 return json(400,{error:"unsupported_action"});
 }catch(e){console.error("hospitality-event-bookings",e);return json(500,{error:"event_booking_failed"});}
});