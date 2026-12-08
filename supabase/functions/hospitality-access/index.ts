import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (status:number, body:Record<string,unknown>) => new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
type Context={admin:ReturnType<typeof createClient>; actorId:string};
async function authorize(request:Request):Promise<Context|Response>{
  const token=request.headers.get("Authorization");
  if(!token?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
  const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if(!url||!anon||!service)return json(500,{error:"server_configuration_error"});
  const user=createClient(url,anon,{global:{headers:{Authorization:token}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data,error}=await user.auth.getUser();
  if(error||!data.user)return json(401,{error:"invalid_session"});
  return {admin:createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}}),actorId:data.user.id};
}
async function isPlatformAdmin(admin:Context["admin"],actorId:string){
  const {data,error}=await admin.from("platform_admins").select("user_id").eq("user_id",actorId).eq("status","active").maybeSingle();
  if(error)throw error;
  return !!data;
}
async function memberRestaurant(admin:Context["admin"],actorId:string,restaurantId:string,ownerOnly=false){
  const q=admin.from("restaurant_memberships").select("restaurant_id,role").eq("restaurant_id",restaurantId).eq("user_id",actorId).eq("status","active");
  const {data,error}=await q.maybeSingle();if(error)throw error;
  if(!data || (ownerOnly && data.role!=="owner"))return false;
  return true;
}
Deno.serve(async(request:Request)=>{
  if(request.method==="OPTIONS")return new Response("ok",{headers:cors});
  if(request.method!=="POST")return json(405,{error:"method_not_allowed"});
  const auth=await authorize(request);if(auth instanceof Response)return auth;
  const parsed=await readBoundedJson(request,24*1024);
  if(!parsed.ok)return json(parsed.error==="request_too_large"?413:400,{error:parsed.error});
  if(!parsed.value||typeof parsed.value!=="object"||Array.isArray(parsed.value))return json(400,{error:"invalid_request"});
  const body=parsed.value as Record<string,unknown>,action=String(body.action||"");
  try{
    if(action==="status"||action==="request"){
      const restaurantId=String(body.restaurant_id||"");
      if(!/^[0-9a-f-]{36}$/i.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
      if(!await memberRestaurant(auth.admin,auth.actorId,restaurantId,action==="request"))return json(403,{error:"active_owner_membership_required"});
      if(action==="request"){
        const {data:existing,error:existingError}=await auth.admin.from("hospitality_entitlements").select("status,starts_at,expires_at").eq("restaurant_id",restaurantId).maybeSingle();
        if(existingError)throw existingError;
        if(existing?.status==="active"&&existing.starts_at&&new Date(existing.starts_at)<=new Date()&&(!existing.expires_at||new Date(existing.expires_at)>new Date()))return json(409,{error:"hospitality_already_active"});
        const {data:pending,error:pendingError}=await auth.admin.from("hospitality_access_requests").select("id,status,created_at").eq("restaurant_id",restaurantId).eq("status","pending").maybeSingle();
        if(pendingError)throw pendingError;
        if(pending)return json(200,{request:pending,already_pending:true});
        const note=typeof body.customer_note==="string"?body.customer_note.trim().slice(0,1000):null;
        const {data:created,error}=await auth.admin.from("hospitality_access_requests").insert({restaurant_id:restaurantId,requested_by:auth.actorId,customer_note:note}).select("id,status,created_at").single();
        if(error)throw error;
        await auth.admin.from("hospitality_entitlement_events").insert({restaurant_id:restaurantId,request_id:created.id,actor_user_id:auth.actorId,action:"requested",details:{customer_note:note}});
        return json(201,{request:created});
      }
      const [entitlement,requestRow]=await Promise.all([
        auth.admin.from("hospitality_entitlements").select("status,starts_at,expires_at").eq("restaurant_id",restaurantId).maybeSingle(),
        auth.admin.from("hospitality_access_requests").select("id,status,created_at,reviewed_at,review_note").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(1).maybeSingle()
      ]);
      if(entitlement.error)throw entitlement.error;if(requestRow.error)throw requestRow.error;
      const h=entitlement.data,active=!!h&&h.status==="active"&&!!h.starts_at&&new Date(h.starts_at)<=new Date()&&(!h.expires_at||new Date(h.expires_at)>new Date());
      return json(200,{entitlement:active?{...h,status:"active"}:h?{...h,status:h.status==="active"?"expired":h.status}:null,latest_request:requestRow.data});
    }
    if(!await isPlatformAdmin(auth.admin,auth.actorId))return json(403,{error:"platform_admin_required"});
    if(action==="admin_list"){
      const {data,error}=await auth.admin.from("hospitality_access_requests").select("id,restaurant_id,requested_by,status,customer_note,created_at,restaurants(name),hospitality_entitlements(status,starts_at,expires_at,payment_reference,amount_paise,payment_method)").order("created_at",{ascending:false}).limit(200);
      if(error)throw error;return json(200,{requests:data||[]});
    }
    const restaurantId=String(body.restaurant_id||"");
    if(!/^[0-9a-f-]{36}$/i.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
    if(action==="admin_activate"||action==="admin_renew"){
      const paymentReference=String(body.payment_reference||"").trim().slice(0,120);
      const amount=Number(body.amount_paise),duration=Number(body.duration_days);
      const method=String(body.payment_method||"other");
      if(paymentReference.length<3||!Number.isSafeInteger(amount)||amount<=0||!Number.isInteger(duration)||duration<1||duration>3650||!["cash","upi","bank_transfer","card_terminal","other"].includes(method))return json(400,{error:"valid_payment_reference_amount_method_and_duration_required"});
      const requestId=typeof body.request_id==="string"?body.request_id:null;
      const {data:entitlement,error}=await auth.admin.from("hospitality_entitlements").upsert({
        restaurant_id:restaurantId,status:"active",starts_at:new Date().toISOString(),expires_at:new Date(Date.now()+duration*86400000).toISOString(),
        payment_reference:paymentReference,payment_method:method,amount_paise:amount,verified_by:auth.actorId,verified_at:new Date().toISOString(),
        source_request_id:requestId,admin_note:typeof body.admin_note==="string"?body.admin_note.trim().slice(0,1000):null,updated_at:new Date().toISOString()
      },{onConflict:"restaurant_id"}).select("*").single();
      if(error)throw error;
      if(requestId){const {error:requestError}=await auth.admin.from("hospitality_access_requests").update({status:"approved",reviewed_at:new Date().toISOString(),reviewed_by:auth.actorId,review_note:"Payment verified and Hospitality activated."}).eq("id",requestId).eq("restaurant_id",restaurantId);if(requestError)throw requestError;}
      await auth.admin.from("hospitality_entitlement_events").insert({restaurant_id:restaurantId,entitlement_id:entitlement.id,request_id:requestId,actor_user_id:auth.actorId,action:action==="admin_renew"?"renewed":"activated",details:{payment_reference:paymentReference,amount_paise:amount,payment_method:method,duration_days:duration}});
      return json(200,{entitlement});
    }
    if(["admin_suspend","admin_revoke","admin_expire","admin_reject"].includes(action)){
      const requestId=typeof body.request_id==="string"?body.request_id:null;
      const note=typeof body.admin_note==="string"?body.admin_note.trim().slice(0,1000):null;
      if(action==="admin_reject"&&requestId){
        const {error}=await auth.admin.from("hospitality_access_requests").update({status:"rejected",reviewed_at:new Date().toISOString(),reviewed_by:auth.actorId,review_note:note}).eq("id",requestId).eq("restaurant_id",restaurantId).eq("status","pending");
        if(error)throw error;
      }else{
        const status=action==="admin_suspend"?"suspended":action==="admin_revoke"?"revoked":"expired";
        const {data:entitlement,error}=await auth.admin.from("hospitality_entitlements").update({status,admin_note:note,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).select("id").maybeSingle();
        if(error)throw error;if(!entitlement)return json(404,{error:"hospitality_entitlement_not_found"});
        await auth.admin.from("hospitality_entitlement_events").insert({restaurant_id:restaurantId,entitlement_id:entitlement.id,request_id:requestId,actor_user_id:auth.actorId,action:status,details:{note}});
      }
      return json(200,{ok:true});
    }
    return json(400,{error:"unsupported_action"});
  }catch(error){
    console.error("hospitality-access failed",error);
    return json(500,{error:"hospitality_access_operation_failed"});
  }
});
