import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.8";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"content-type,x-funtastik-signature","Access-Control-Allow-Methods":"POST,OPTIONS"};
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const hex=(bytes:Uint8Array)=>Array.from(bytes,b=>b.toString(16).padStart(2,"0")).join("");

async function verifySignature(raw:Uint8Array,signature:string,secret:string){
 const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(secret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
 const digest=new Uint8Array(await crypto.subtle.sign("HMAC",key,raw));
 const supplied=signature.replace(/^sha256=/i,"").toLowerCase();
 const expected=hex(digest);
 if(supplied.length!==expected.length)return false;
 let mismatch=0;for(let i=0;i<expected.length;i++)mismatch|=expected.charCodeAt(i)^supplied.charCodeAt(i);
 return mismatch===0;
}

Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json({error:"Method not allowed."},405);
 const secret=Deno.env.get("HOTEL_CHANNEL_WEBHOOK_SECRET");
 const url=Deno.env.get("SUPABASE_URL"),serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!secret||!url||!serviceKey)return json({error:"Webhook verification is not configured on the server."},503);
 const raw=new Uint8Array(await req.arrayBuffer());
 if(raw.length>1024*1024)return json({error:"Webhook payload exceeds the 1 MB limit."},413);
 if(!await verifySignature(raw,req.headers.get("x-funtastik-signature")||"",secret))return json({error:"Invalid webhook signature."},401);
 let body:Record<string,unknown>;
 try{body=JSON.parse(new TextDecoder().decode(raw));}catch{return json({error:"Invalid JSON payload."},400);}
 const provider=String(body.provider||""),externalPropertyId=String(body.external_property_id||"").trim();
 const connectionId=String(body.connection_id||"").trim();
 const eventId=String(body.event_id||"").trim(),eventType=String(body.event_type||"");
 const payload=body.payload;
 if(!["booking_com","expedia","agoda"].includes(provider)||!connectionId||!externalPropertyId||!eventId||
   !["reservation.created","reservation.modified","reservation.cancelled"].includes(eventType)||
   !payload||typeof payload!=="object"||Array.isArray(payload))return json({error:"Invalid normalized channel webhook envelope."},400);
 const admin=createClient(url,serviceKey,{auth:{persistSession:false}});
 const {data:connection,error}=await admin.from("hotel_channel_connections")
  .select("id,hotel_id,provider,connection_mode").eq("id",connectionId).eq("provider",provider)
  .eq("external_property_id",externalPropertyId).maybeSingle();
 if(error)return json({error:"Unable to resolve channel connection."},500);
 if(!connection)return json({error:"Channel property mapping not found."},404);
 if(connection.connection_mode==="mock")return json({error:"Mock connections accept manual test imports, not external webhook traffic."},409);
 const {data:engineConnection,error:engineConnectionError}=await admin.from("integration_engine_connections")
  .select("id").eq("connection_kind","hotel_channel").eq("connection_id",connection.id)
  .eq("tenant_kind","hotel").eq("tenant_id",connection.hotel_id).maybeSingle();
 if(engineConnectionError||!engineConnection)return json({error:"Shared integration connection is not registered."},500);
 const eventVersion=Number(body.event_version||1);
 if(!Number.isInteger(eventVersion)||eventVersion<1||eventVersion>100)return json({error:"Invalid event version."},400);
 const {data:engineEvent,error:engineInboxError}=await admin.from("integration_engine_inbox").insert({
  tenant_kind:"hotel",tenant_id:connection.hotel_id,connection_ref:engineConnection.id,provider_key:provider,
  provider_event_id:eventId,event_type:eventType,event_version:eventVersion,payload:payload,
  signature_verified:true,status:"processing",attempts:1
 }).select("id").maybeSingle();
 if(engineInboxError?.code==="23505")return json({result:{ok:true,duplicate:true}});
 if(engineInboxError||!engineEvent)return json({error:"Shared integration inbox write failed."},500);
 const {data:result,error:syncError}=await admin.rpc("hotel_process_channel_reservation_event",{
  p_connection_id:connection.id,p_provider_event_id:eventId,p_event_type:eventType,p_payload:payload,p_actor_user_id:null
 });
 if(syncError){
  await admin.rpc("integration_engine_finish_inbox",{p_event_id:engineEvent.id,p_success:false,p_error:syncError.message});
  return json({error:"Reservation synchronization could not be queued.",detail:syncError.message},500);
 }
 await admin.rpc("integration_engine_finish_inbox",{p_event_id:engineEvent.id,p_success:result?.ok!==false,p_error:result?.error||null});
 return json({result},result?.ok===false?202:200);
});
