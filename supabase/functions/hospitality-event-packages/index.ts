import {createClient} from "https://esm.sh/@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(s:number,b:Record<string,unknown>)=>new Response(JSON.stringify(b),{status:s,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i,kinds=["breakfast","lunch","dinner","snacks","beverages","bni_meeting","doctor_meeting","birthday_party","custom"];
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");if(!url||!anon||!key)return json(503,{error:"server_not_configured"});
 const auth=req.headers.get("Authorization");if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}}),{data:identity,error:ie}=await user.auth.getUser();if(ie||!identity.user)return json(401,{error:"invalid_session"});
 let b:Record<string,unknown>;try{b=await req.json();}catch{return json(400,{error:"invalid_json"});}if(!b||typeof b!=="object"||Array.isArray(b))return json(400,{error:"invalid_request"});
 const restaurant=String(b.restaurant_id||""),action=String(b.action||"");if(!uuid.test(restaurant))return json(400,{error:"invalid_restaurant_id"});
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}}),{data:m,error:me}=await db.from("restaurant_memberships").select("role").eq("restaurant_id",restaurant).eq("user_id",identity.user.id).eq("status","active").maybeSingle();if(me)return json(500,{error:"membership_lookup_failed"});if(!m||!["owner","manager"].includes(m.role))return json(403,{error:"owner_or_manager_required"});
 try{
 if(action==="list"){const {data,error}=await db.from("web_pos_event_packages").select("*").eq("restaurant_id",restaurant).eq("is_active",true).order("name").limit(300);if(error)throw error;return json(200,{packages:data||[]});}
 if(action==="create"||action==="update"){
 const id=String(b.package_id||""),name=String(b.name||"").trim(),type=String(b.package_type||""),price=b.price_per_person_paise,min=b.min_guests,max=b.max_guests;
 if((action==="update"&&!uuid.test(id))||!name||name.length>120||!kinds.includes(type)||!Number.isSafeInteger(price)||Number(price)<0||!Number.isInteger(min)||!Number.isInteger(max)||Number(min)<1||Number(max)<Number(min)||Number(max)>10000)return json(400,{error:"invalid_package_fields"});
 const items=Array.isArray(b.items)?b.items.filter(x=>x&&typeof x.name==="string"&&x.name.trim()).slice(0,100).map(x=>({name:x.name.trim().slice(0,120),quantity:Math.max(1,Math.min(10000,Math.floor(Number(x.quantity)||1))),unit:typeof x.unit==="string"?x.unit.slice(0,30):"portion"})):[];
 const values={name,package_type:type,description:typeof b.description==="string"?b.description.trim().slice(0,1000)||null:null,items,price_per_person_paise:price,min_guests:min,max_guests:max,updated_at:new Date().toISOString()};
 const q=action==="create"?db.from("web_pos_event_packages").insert({...values,restaurant_id:restaurant,created_by:identity.user.id}):db.from("web_pos_event_packages").update(values).eq("restaurant_id",restaurant).eq("id",id).eq("is_active",true);
 const {data,error}=await q.select("*").maybeSingle();if(error){if(error.code==="23505")return json(409,{error:"package_name_exists"});throw error;}if(!data)return json(404,{error:"package_not_found"});return json(action==="create"?201:200,{package:data});
 }
 if(action==="deactivate"){const id=String(b.package_id||"");if(!uuid.test(id))return json(400,{error:"invalid_package_id"});const {data,error}=await db.from("web_pos_event_packages").update({is_active:false,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurant).eq("id",id).eq("is_active",true).select("id,name").maybeSingle();if(error)throw error;if(!data)return json(404,{error:"package_not_found"});return json(200,{package:data});}
 return json(400,{error:"unsupported_action"});
 }catch(e){console.error("hospitality-event-packages",e);return json(500,{error:"event_package_failed"});}
});