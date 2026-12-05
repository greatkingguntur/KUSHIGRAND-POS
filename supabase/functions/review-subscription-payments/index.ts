import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";
const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 const auth=req.headers.get("Authorization");if(!url||!anon||!service)return json(503,{error:"server_configuration_error"});
 if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
 const {data:identity,error:identityError}=await user.auth.getUser();
 if(identityError||!identity.user)return json(401,{error:"invalid_session"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:platformAdmin}=await admin.from("platform_admins").select("user_id")
   .eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(!platformAdmin)return json(403,{error:"platform_admin_required"});
 const parsed=await readBoundedJson(req,16*1024);if(!parsed.ok)return json(400,{error:parsed.error});
 if(!parsed.value||typeof parsed.value!=="object"||Array.isArray(parsed.value))return json(400,{error:"invalid_request"});
 const body=parsed.value as Record<string,unknown>;
 if(body.action==="list"){
   const {data,error}=await admin.from("subscription_payment_receipts")
    .select("id,restaurant_id,plan_id,purpose,amount_paise,currency,provider,provider_payment_reference,status,review_status,verified_at,reviewed_at,review_notes,restaurants(name),subscription_plans(name)")
    .eq("provider","razorpay").order("verified_at",{ascending:false}).limit(200);
   if(error)return json(500,{error:"payment_review_list_failed"});
   return json(200,{payments:data??[]});
 }
 if(body.action!=="review"||typeof body.receipt_id!=="string"||
    !["verified","flagged"].includes(String(body.review_status))||
    (body.notes!==undefined&&(typeof body.notes!=="string"||body.notes.length>1000)))
   return json(400,{error:"invalid_review_request"});
 const {data:receipt,error:receiptError}=await admin.from("subscription_payment_receipts")
  .select("id,restaurant_id,provider,status,review_status").eq("id",body.receipt_id).eq("provider","razorpay").maybeSingle();
 if(receiptError||!receipt)return json(404,{error:"payment_receipt_not_found"});
 if(receipt.status!=="verified")return json(409,{error:"payment_is_not_verified"});
 const {error:updateError}=await admin.from("subscription_payment_receipts").update({
  review_status:body.review_status,reviewed_by:identity.user.id,reviewed_at:new Date().toISOString(),
  review_notes:typeof body.notes==="string"?body.notes.trim():null
 }).eq("id",receipt.id);
 if(updateError)return json(500,{error:"payment_review_update_failed"});
 const {error:auditError}=await admin.from("platform_audit_events").insert({
  actor_user_id:identity.user.id,action:"subscription_payment_reviewed",target_type:"subscription_payment_receipt",
  target_id:receipt.id,details:{restaurant_id:receipt.restaurant_id,review_status:body.review_status}
 });
 if(auditError)return json(500,{error:"payment_review_audit_failed"});
 return json(200,{review_status:body.review_status,receipt_id:receipt.id});
});
