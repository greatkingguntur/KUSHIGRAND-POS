import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.8";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization,x-client-info,apikey,content-type","Access-Control-Allow-Methods":"POST,OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"content-type":"application/json","cache-control":"no-store"}});
const safe=(value:unknown,max:number)=>String(value??"").replace(/[\r\n\t]/g," ").replace(/(bearer\s+)[a-z0-9._~+/-]+=*/gi,"$1[redacted]").replace(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi,"[email]").replace(/\b\+?\d[\d ()-]{7,}\d\b/g,"[phone]").slice(0,max);
Deno.serve(async(req)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!anon||!service)return json(503,{error:"server_not_configured"});
 const authorization=req.headers.get("Authorization")||"";
 if(!authorization.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false}});
 const {data:auth,error:authError}=await user.auth.getUser();
 if(authError||!auth.user)return json(401,{error:"invalid_session"});
 let body:Record<string,unknown>;try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 const source=String(body.source||""),severity=String(body.severity||"error"),restaurantId=body.restaurant_id?String(body.restaurant_id):null;
 if(!["android","flutter_web","website","edge_function","sync","integration"].includes(source))return json(400,{error:"invalid_source"});
 if(!["info","warning","error","fatal"].includes(severity))return json(400,{error:"invalid_severity"});
 if(restaurantId&&!/^[0-9a-f-]{36}$/i.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
 if(restaurantId){
  const {data:membership,error}=await user.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",auth.user.id).eq("status","active").maybeSingle();
  if(error||!membership)return json(403,{error:"restaurant_access_required"});
 }
 const eventCode=safe(body.event_code,120),fingerprint=safe(body.fingerprint,128);
 if(!eventCode||fingerprint.length<8)return json(400,{error:"event_code_and_fingerprint_required"});
 const metadata=body.metadata&&typeof body.metadata==="object"&&!Array.isArray(body.metadata)?body.metadata as Record<string,unknown>:{};
 const allowedMetadata:Record<string,unknown>={};
 for(const key of ["route","workflow","http_status","retry_count","sync_state"])if(metadata[key]!==undefined)allowedMetadata[key]=safe(metadata[key],100);
 const admin=createClient(url,service,{auth:{persistSession:false}});
 const {error}=await admin.from("production_diagnostic_events").insert({
  restaurant_id:restaurantId,user_id:auth.user.id,source,app_version:safe(body.app_version||"unknown",80),
  platform:safe(body.platform||"unknown",40),severity,event_code,fingerprint,
  safe_message:safe(body.message||"",500),metadata:allowedMetadata,
  occurred_at:body.occurred_at&&Number.isFinite(Date.parse(String(body.occurred_at)))?new Date(String(body.occurred_at)).toISOString():new Date().toISOString()
 });
 if(error){console.error("Diagnostic event insert failed",error.code);return json(503,{error:"telemetry_unavailable"});}
 return json(202,{accepted:true});
});
