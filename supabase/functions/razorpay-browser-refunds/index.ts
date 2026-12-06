import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";
const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),keyId=Deno.env.get("RAZORPAY_KEY_ID"),keySecret=Deno.env.get("RAZORPAY_KEY_SECRET");
 if(!url||!anon||!service||!keyId||!keySecret)return json(503,{error:"refund_service_not_configured"});
 const auth=req.headers.get("Authorization");if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
 const {data:session,error:authError}=await user.auth.getUser();if(authError||!session.user?.email_confirmed_at)return json(401,{error:"verified_session_required"});
 const parsed=await readBoundedJson(req,12*1024);if(!parsed.ok)return json(parsed.error==="request_too_large"?413:400,{error:parsed.error});
 if(!parsed.value||typeof parsed.value!=="object"||Array.isArray(parsed.value))return json(400,{error:"invalid_request"});
 const b=parsed.value as Record<string,unknown>,restaurantId=b.restaurant_id,intentId=b.intent_id,amount=b.amount_paise,reason=b.reason,idempotencyKey=b.idempotency_key;
 if(typeof restaurantId!=="string"||typeof intentId!=="string"||!Number.isSafeInteger(amount)||(amount as number)<100||typeof reason!=="string"||reason.trim().length<1||reason.trim().length>500||typeof idempotencyKey!=="string"||!/^[A-Za-z0-9_-]{10,128}$/.test(idempotencyKey))return json(400,{error:"invalid_refund_request"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:member,error:memberError}=await admin.from("restaurant_memberships").select("id,role").eq("restaurant_id",restaurantId).eq("user_id",session.user.id).eq("status","active").maybeSingle();
 if(memberError||!member||!["owner","manager"].includes(member.role))return json(403,{error:"owner_or_manager_required"});
 const {data:intent,error:intentError}=await admin.from("razorpay_payment_intents").select("id,device_id,amount_paise,status,razorpay_payment_id").eq("id",intentId).eq("restaurant_id",restaurantId).maybeSingle();
 if(intentError||!intent)return json(404,{error:"payment_intent_not_found"});
 const {data:reservation,error:reserveError}=await admin.rpc("reserve_razorpay_refund",{p_intent_id:intentId,p_restaurant_id:restaurantId,p_device_id:intent.device_id,p_amount_paise:amount,p_idempotency_key:idempotencyKey,p_reason:reason.trim()});
 if(reserveError||!reservation?.id){
  const m=reserveError?.message??"";
  if(m.includes("refund_exceeds_remaining_balance"))return json(409,{error:"refund_exceeds_remaining_balance"});
  if(m.includes("payment_not_captured"))return json(409,{error:"payment_not_captured"});
  if(m.includes("idempotency_conflict"))return json(409,{error:"refund_idempotency_conflict"});
  return json(400,{error:"refund_reservation_failed"});
 }
 if(reservation.status==="processed"&&reservation.razorpay_refund_id)return json(200,{status:"processed",refund_id:reservation.razorpay_refund_id,refund_record_id:reservation.id,amount_paise:reservation.amount_paise});
 const response=await fetch("https://api.razorpay.com/v1/payments/"+encodeURIComponent(reservation.razorpay_payment_id)+"/refund",{method:"POST",headers:{"Authorization":"Basic "+btoa(keyId+":"+keySecret),"Content-Type":"application/json","X-Refund-Idempotency":idempotencyKey},body:JSON.stringify({amount:reservation.amount_paise,receipt:reservation.id,notes:{restaurant_id:restaurantId,payment_intent_id:intentId,reason:reason.trim()}})});
 const provider=await response.json().catch(()=>({}));
 if(!response.ok||typeof provider.id!=="string"||provider.payment_id!==reservation.razorpay_payment_id||provider.amount!==reservation.amount_paise||!["pending","processed","failed"].includes(provider.status)){
  const ambiguous=response.status===409||response.status>=500;
  await admin.from("razorpay_refunds").update({status:ambiguous?"pending":"failed",failure_code:ambiguous?"provider_response_ambiguous":"provider_refund_rejected",updated_at:new Date().toISOString()}).eq("id",reservation.id).in("status",["creating","pending"]);
  return json(ambiguous?202:502,{error:ambiguous?"refund_pending_reconciliation":"razorpay_refund_failed",refund_record_id:reservation.id});
 }
 const {error:persistError}=await admin.from("razorpay_refunds").update({razorpay_refund_id:provider.id,status:provider.status,failure_code:provider.status==="failed"?"razorpay_refund_failed":null,updated_at:new Date().toISOString()}).eq("id",reservation.id).in("status",["creating","pending"]);
 if(persistError)return json(202,{error:"refund_persistence_pending_reconciliation",refund_record_id:reservation.id});
 return json(provider.status==="processed"?200:202,{status:provider.status,refund_id:provider.id,refund_record_id:reservation.id,amount_paise:provider.amount});
});