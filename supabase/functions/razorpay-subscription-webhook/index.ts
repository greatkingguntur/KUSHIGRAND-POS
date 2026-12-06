import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const hex=(bytes:ArrayBuffer)=>Array.from(new Uint8Array(bytes),b=>b.toString(16).padStart(2,"0")).join("");
const hmac=async(secret:string,bytes:Uint8Array)=>{const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(secret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);return hex(await crypto.subtle.sign("HMAC",key,bytes));};
const equal=(a:string,b:string)=>{if(a.length!==b.length)return false;let d=0;for(let i=0;i<a.length;i++)d|=a.charCodeAt(i)^b.charCodeAt(i);return d===0;};
Deno.serve(async(req:Request)=>{
 if(req.method!=="POST")return new Response("method_not_allowed",{status:405});
 const secret=Deno.env.get("RAZORPAY_SUBSCRIPTION_WEBHOOK_SECRET"),url=Deno.env.get("SUPABASE_URL"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!secret||!url||!service)return new Response("not_configured",{status:503});
 const raw=new Uint8Array(await req.arrayBuffer());if(raw.length>1024*1024)return new Response("too_large",{status:413});
 const signature=req.headers.get("x-razorpay-signature")??"";if(!equal(await hmac(secret,raw),signature.toLowerCase()))return new Response("invalid_signature",{status:401});
 let event:Record<string,unknown>;try{event=JSON.parse(new TextDecoder().decode(raw));}catch{return new Response("invalid_json",{status:400});}
 const eventId=req.headers.get("x-razorpay-event-id");if(!eventId||eventId.length>128||typeof event.event!=="string")return new Response("invalid_event",{status:400});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {error:saveError}=await admin.from("razorpay_subscription_webhook_events").insert({event_id:eventId,event_type:event.event,payload:event});
 if(saveError){
   if(saveError.code!=="23505")return new Response("event_persist_failed",{status:500});
   const {data:existing,error:lookupError}=await admin.from("razorpay_subscription_webhook_events")
     .select("event_type,payload,processed_at").eq("event_id",eventId).maybeSingle();
   if(lookupError||!existing)return new Response("event_lookup_failed",{status:500});
   if(existing.event_type!==event.event)return new Response("event_id_conflict",{status:409});
   if(existing.processed_at)return new Response("accepted",{status:200});
   // Retry only the originally persisted signed payload, never a replacement body
   // that reuses an existing provider event ID.
   event=existing.payload as Record<string,unknown>;
 }
 if(event.event==="payment.captured"){
   const payload=event.payload as Record<string,unknown>|undefined;
   const box=payload?.payment as Record<string,unknown>|undefined;
   const payment=box?.entity as Record<string,unknown>|undefined;
   if(!payment||typeof payment.order_id!=="string"||typeof payment.id!=="string"||
      !Number.isSafeInteger(payment.amount)||payment.amount<=0||
      payment.currency!=="INR"||payment.status!=="captured"){
     await admin.from("razorpay_subscription_webhook_events").update({processing_error:"invalid_captured_payment_payload"}).eq("event_id",eventId);
     return new Response("invalid_captured_payment_payload",{status:400});
   }
   const {data:knownOrder,error:orderLookupError}=await admin.from("razorpay_subscription_orders")
     .select("id").eq("razorpay_order_id",payment.order_id).maybeSingle();
   if(orderLookupError){
     await admin.from("razorpay_subscription_webhook_events").update({processing_error:"subscription_order_lookup_failed"}).eq("event_id",eventId);
     return new Response("order_lookup_failed",{status:500});
   }
   // This endpoint may receive other Funtastik Razorpay payments.
   // A valid captured order not created by subscription checkout is acknowledged but never activated here.
   if(knownOrder){
     const {error}=await admin.rpc("activate_razorpay_subscription",{p_order_id:payment.order_id,p_payment_id:payment.id,p_amount_paise:payment.amount,p_currency:"INR"});
     if(error){
       await admin.from("razorpay_subscription_webhook_events").update({processing_error:"subscription_activation_failed"}).eq("event_id",eventId);
       return new Response("activation_failed",{status:500});
     }
   }
 }
 const {error:done}=await admin.from("razorpay_subscription_webhook_events").update({processed_at:new Date().toISOString(),processing_error:null}).eq("event_id",eventId);
 return done?new Response("processing_failed",{status:500}):new Response("accepted",{status:200});
});
