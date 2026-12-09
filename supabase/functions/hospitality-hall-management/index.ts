import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Max-Age":"86400"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const arrangements=["theatre","classroom","u_shape","conference","birthday_party"];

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
 if(!membership||!["owner","manager"].includes(membership.role))return json(403,{error:"owner_or_manager_required"});
 try{
  if(action==="list"){
   const {data,error}=await admin.from("web_pos_halls").select("id,name,description,capacity,facilities,seating_arrangements,hourly_rent_paise,half_day_rent_paise,full_day_rent_paise,is_active,created_at,updated_at").eq("restaurant_id",restaurantId).eq("is_active",true).order("name").limit(200);
   if(error)throw error;return json(200,{halls:data||[]});
  }
  if(action==="create"||action==="update"){
   const hallId=String(body.hall_id||""),name=String(body.name||"").trim(),capacity=body.capacity;
   const money=["hourly_rent_paise","half_day_rent_paise","full_day_rent_paise"].map(k=>body[k]??0);
   if(action==="update"&&!uuid.test(hallId))return json(400,{error:"invalid_hall_id"});
   if(!name||name.length>120||!Number.isInteger(capacity)||Number(capacity)<1||Number(capacity)>10000||money.some(v=>!Number.isSafeInteger(v)||Number(v)<0))return json(400,{error:"invalid_hall_fields"});
   const facilities=Array.isArray(body.facilities)?body.facilities.filter(x=>typeof x==="string").map(x=>x.trim()).filter(Boolean).slice(0,80):[];
   const seating=Array.isArray(body.seating_arrangements)?[...new Set(body.seating_arrangements.filter(x=>arrangements.includes(String(x))))]:[];
   const values={name,description:typeof body.description==="string"?body.description.trim().slice(0,1000)||null:null,capacity,facilities,seating_arrangements:seating,hourly_rent_paise:money[0],half_day_rent_paise:money[1],full_day_rent_paise:money[2],updated_at:new Date().toISOString()};
   const query=action==="create"
    ?admin.from("web_pos_halls").insert({...values,restaurant_id:restaurantId,created_by:identity.user.id})
    :admin.from("web_pos_halls").update(values).eq("restaurant_id",restaurantId).eq("id",hallId).eq("is_active",true);
   const {data,error}=await query.select("*").maybeSingle();
   if(error){if(error.code==="23505")return json(409,{error:"hall_name_already_exists"});throw error;}
   if(!data)return json(404,{error:"hall_not_found"});
   return json(action==="create"?201:200,{hall:data});
  }
  if(action==="deactivate"){
   const hallId=String(body.hall_id||"");if(!uuid.test(hallId))return json(400,{error:"invalid_hall_id"});
   const {data,error}=await admin.from("web_pos_halls").update({is_active:false,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",hallId).eq("is_active",true).select("id,name,is_active").maybeSingle();
   if(error)throw error;if(!data)return json(404,{error:"hall_not_found"});
   return json(200,{hall:data});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){console.error("hospitality-hall-management failed",error);return json(500,{error:"hospitality_hall_request_failed"});}
});
