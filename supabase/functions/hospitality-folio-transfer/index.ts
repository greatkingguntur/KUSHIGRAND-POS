import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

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
  let body:Record<string,unknown>;
  try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
  const restaurantId=String(body?.restaurant_id||""),orderId=String(body?.order_id||""),stayId=String(body?.stay_id||"");
  const idempotencyKey=String(body?.idempotency_key||"");
  if(!uuid.test(restaurantId)||!uuid.test(orderId)||!uuid.test(stayId)||!uuid.test(idempotencyKey))return json(400,{error:"invalid_transfer_request"});
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
  if(membershipError)return json(500,{error:"membership_lookup_failed"});
  if(!membership||!["owner","manager","server"].includes(membership.role))return json(403,{error:"guest_folio_transfer_access_required"});
  const {data,error}=await user.rpc("post_restaurant_order_to_hospitality_folio",{
    p_restaurant_id:restaurantId,p_order_id:orderId,p_stay_id:stayId,p_idempotency_key:idempotencyKey
  });
  if(error){
    const message=error.message||"";
    if(message.includes("not found"))return json(404,{error:"order_or_active_stay_not_found"});
    if(message.includes("closed"))return json(409,{error:"folio_closed"});
    if(message.includes("already")||message.includes("Only restaurant POS"))return json(409,{error:"order_already_linked_or_not_eligible"});
    if(message.includes("access"))return json(403,{error:"guest_folio_transfer_access_required"});
    return json(400,{error:"guest_folio_transfer_failed"});
  }
  return json(200,{charge_id:data});
});
