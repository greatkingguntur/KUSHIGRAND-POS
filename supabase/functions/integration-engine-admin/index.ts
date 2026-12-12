import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.8";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization,x-client-info,apikey,content-type","Access-Control-Allow-Methods":"POST,OPTIONS"};
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"content-type":"application/json","cache-control":"no-store"}});
const enc=new TextEncoder();
const b64=(b:Uint8Array)=>btoa(String.fromCharCode(...b));
const from64=(s:string)=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
async function encrypt(value:Record<string,unknown>){
 const secret=Deno.env.get("INTEGRATION_CREDENTIALS_ENCRYPTION_KEY");
 if(!secret)throw new Error("Server credential encryption is not configured.");
 const raw=from64(secret); if(raw.length!==32)throw new Error("Encryption key must decode to 32 bytes.");
 const key=await crypto.subtle.importKey("raw",raw,"AES-GCM",false,["encrypt"]);
 const nonce=crypto.getRandomValues(new Uint8Array(12));
 const ciphertext=await crypto.subtle.encrypt({name:"AES-GCM",iv:nonce},key,enc.encode(JSON.stringify(value)));
 return {ciphertext:b64(new Uint8Array(ciphertext)),nonce:b64(nonce),key_version:"v1"};
}
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json({error:"method_not_allowed"},405);
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!anon||!service)return json({error:"server_configuration_missing"},500);
 const authorization=req.headers.get("Authorization")||"";
 if(!authorization.startsWith("Bearer "))return json({error:"authentication_required"},401);
 const user=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false}});
 const {data:auth,error:authError}=await user.auth.getUser();
 if(authError||!auth.user)return json({error:"authentication_required"},401);
 let body:Record<string,unknown>;try{body=await req.json();}catch{return json({error:"invalid_json"},400);}
 const restaurantId=String(body.restaurant_id||"");
 if(!/^[0-9a-f-]{36}$/i.test(restaurantId))return json({error:"valid_restaurant_required"},400);
 const admin=createClient(url,service,{auth:{persistSession:false}});
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships")
  .select("role,status").eq("restaurant_id",restaurantId).eq("user_id",auth.user.id).eq("status","active")
  .in("role",["owner","manager"]).maybeSingle();
 if(membershipError||!membership)return json({error:"owner_or_manager_access_required"},403);
 const action=String(body.action||"");
 try{
  if(action==="save_connection"){
   const provider=String(body.provider||"");
   if(!["swiggy","zomato","funtastik_direct"].includes(provider))return json({error:"unsupported_delivery_provider"},400);
   const outlet=String(body.external_outlet_reference||"").trim()||"default";
   if(provider!=="funtastik_direct"&&outlet==="default")return json({error:"external_outlet_reference_required"},400);
   const credentials=body.credentials&&typeof body.credentials==="object"&&!Array.isArray(body.credentials)?body.credentials as Record<string,unknown>:{};
   if(provider!=="funtastik_direct"&&(!credentials.partner_client_id||!credentials.partner_client_secret||!credentials.webhook_secret))
    return json({error:"partner_client_id_partner_client_secret_and_webhook_secret_required"},400);
   const encrypted=Object.keys(credentials).length?await encrypt(credentials):null;
   const {data:connection,error}=await admin.from("delivery_partner_connections").upsert({
    restaurant_id:restaurantId,provider_key:provider,display_name:provider==="funtastik_direct"?"Funtastik Direct":provider==="swiggy"?"Swiggy":"Zomato",
    external_outlet_reference:outlet||null,connection_status:provider==="funtastik_direct"?"active":"pending",
    auth_mode:provider==="funtastik_direct"?"webhook_secret":"oauth",credentials_configured:Boolean(encrypted),
    sandbox_enabled:true,live_enabled:false,created_by:auth.user.id,last_error:null,updated_at:new Date().toISOString()
   },{onConflict:"restaurant_id,provider_key,external_outlet_reference"}).select("id,provider_key,connection_status,live_enabled,external_outlet_reference").single();
   if(error)throw error;
   const {data:registry,error:registryError}=await admin.from("integration_engine_connections").select("id")
    .eq("connection_kind","delivery_partner").eq("connection_id",connection.id).eq("tenant_id",restaurantId).single();
   if(registryError||!registry)throw new Error("Shared integration registry could not be synchronized.");
   if(encrypted){
    const {error:credentialError}=await admin.from("integration_engine_credentials").upsert({
     tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,...encrypted,updated_at:new Date().toISOString()
    },{onConflict:"connection_ref"});
    if(credentialError)throw credentialError;
   }
   await admin.from("integration_engine_activity_logs").insert({tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,
    event_type:"connection_saved",status:"pending",message:"Delivery provider connection saved; live activation remains gated.",actor_user_id:auth.user.id});
   return json({connection,message:"Credentials encrypted server-side. Swiggy/Zomato live mode remains disabled until partner authorization and sandbox certification are verified."});
  }
  const connectionId=String(body.connection_id||"");
  if(!connectionId)return json({error:"connection_id_required"},400);
  const {data:connection,error:connectionError}=await admin.from("delivery_partner_connections")
   .select("id,provider_key,connection_status,live_enabled,restaurant_id").eq("id",connectionId).eq("restaurant_id",restaurantId).maybeSingle();
  if(connectionError)throw connectionError;if(!connection)return json({error:"connection_not_found"},404);
  const {data:registry,error:registryError}=await admin.from("integration_engine_connections").select("id")
   .eq("connection_kind","delivery_partner").eq("connection_id",connectionId).eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).maybeSingle();
  if(registryError)throw registryError;if(!registry)return json({error:"shared_connection_not_registered"},409);
  if(action==="pause"){
   const now=new Date().toISOString();
   const [{error:a},{error:b}]=await Promise.all([
    admin.from("delivery_partner_connections").update({connection_status:"paused",updated_at:now}).eq("id",connectionId).eq("restaurant_id",restaurantId),
    admin.from("integration_engine_connections").update({connection_status:"paused",paused_at:now,updated_at:now}).eq("id",registry.id).eq("tenant_id",restaurantId)
   ]);
   if(a||b)throw a||b;
   await admin.from("integration_engine_activity_logs").insert({tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,event_type:"connection_paused",status:"success",message:"Provider dispatch paused by an authorized owner or manager.",actor_user_id:auth.user.id});
  }else if(action==="reconnect"){
   const now=new Date().toISOString();
   const [{error:a},{error:b}]=await Promise.all([
    admin.from("delivery_partner_connections").update({connection_status:"pending",last_error:null,updated_at:now}).eq("id",connectionId).eq("restaurant_id",restaurantId),
    admin.from("integration_engine_connections").update({connection_status:"pending",paused_at:null,last_error:null,updated_at:now}).eq("id",registry.id).eq("tenant_id",restaurantId)
   ]);
   if(a||b)throw a||b;
   await admin.from("integration_engine_circuit_breakers").upsert({connection_ref:registry.id,state:"closed",failure_count:0,opened_at:null,next_probe_at:null,last_failure:null,updated_at:now},{onConflict:"connection_ref"});
   await admin.from("integration_engine_activity_logs").insert({tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,event_type:"reconnect_requested",status:"pending",message:"Reconnect requested; live provider activation remains gated.",actor_user_id:auth.user.id});
  }else if(action==="manual_sync"){
   if(connection.connection_status!=="active")return json({error:"connection_must_be_active_before_manual_sync"},409);
   if(connection.provider_key!=="funtastik_direct"&&!connection.live_enabled)return json({error:"provider_authorization_and_sandbox_certification_required"},409);
   const {error}=await admin.from("integration_engine_outbox").insert({
    tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,aggregate_type:"delivery_connection",
    aggregate_id:connectionId,event_key:crypto.randomUUID(),event_type:"manual_sync_requested",event_version:1,
    payload:{requested_by:auth.user.id,requested_at:new Date().toISOString()}
   });
   if(error)throw error;
   await admin.from("integration_engine_activity_logs").insert({tenant_kind:"restaurant",tenant_id:restaurantId,connection_ref:registry.id,event_type:"manual_sync_requested",status:"pending",message:"Manual sync request queued in the shared provider outbox.",actor_user_id:auth.user.id});
  }else if(action!=="health")return json({error:"unsupported_action"},400);
  const [{data:latest},{data:logs}]=await Promise.all([
   admin.from("integration_engine_connections").select("id,provider_key,connection_status,last_success_at,last_error,updated_at").eq("id",registry.id).maybeSingle(),
   admin.from("integration_engine_activity_logs").select("event_type,status,message,created_at").eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).eq("connection_ref",registry.id).order("created_at",{ascending:false}).limit(20)
  ]);
  return json({connection:latest,activity:logs||[],message:action==="manual_sync"?"Manual synchronization request queued in the shared outbox.":action==="pause"?"Connection paused.":action==="reconnect"?"Reconnect requested; live access remains gated.":"Integration health loaded."});
 }catch(error){return json({error:error instanceof Error?error.message:"integration_engine_request_failed"},400);}
});
