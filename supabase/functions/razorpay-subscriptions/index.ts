import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";
import { resolveRazorpayMode } from "../razorpay-payments/config.ts";

const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-supabase-api-version","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
  if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
  if(req.method!=="POST") return json(405,{error:"method_not_allowed"});
  const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const keyId=Deno.env.get("RAZORPAY_KEY_ID"),keySecret=Deno.env.get("RAZORPAY_KEY_SECRET");
  const razorpayMode=resolveRazorpayMode(Deno.env.get("RAZORPAY_MODE"),keyId);
  if(!url||!anon||!service) return json(503,{error:"server_not_configured"});
  const auth=req.headers.get("Authorization");
  if(!auth?.startsWith("Bearer ")) return json(401,{error:"authentication_required"});
  const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data:userData,error:userError}=await user.auth.getUser();
  if(userError||!userData.user?.email_confirmed_at) return json(401,{error:"verified_owner_session_required"});
  const parsed=await readBoundedJson(req,16*1024);
  if(!parsed.ok) return json(parsed.error==="request_too_large"?413:400,{error:parsed.error});
  if(!parsed.value||typeof parsed.value!=="object"||Array.isArray(parsed.value)) return json(400,{error:"invalid_request"});
  const body=parsed.value as Record<string,unknown>,admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  if(body.action==="create_owner_order"){
    if(!keyId||!keySecret||!razorpayMode) return json(503,{error:"payment_service_not_configured"});
    if(typeof body.plan_id!=="string"||!["trial","monthly","annual"].includes(String(body.billing_period)))
      return json(400,{error:"invalid_subscription_order"});
    const period=body.billing_period as "trial"|"monthly"|"annual";
    const {data:plan,error:planError}=await admin.from("subscription_plans")
      .select("id,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,is_active")
      .eq("id",body.plan_id).eq("is_active",true).maybeSingle();
    if(planError||!plan)return json(404,{error:"active_plan_not_found"});
    const amount=period==="trial"?plan.trial_price_paise:(period==="monthly"?plan.monthly_price_paise:plan.annual_price_paise);
    if(!Number.isSafeInteger(amount)||amount<100)return json(400,{error:"plan_price_not_configured"});
    if(period==="trial"&&(!Number.isInteger(plan.trial_days)||plan.trial_days<1))return json(400,{error:"paid_trial_not_available"});
    const {data:existing,error:existingError}=await admin.from("razorpay_owner_checkouts")
      .select("id").eq("owner_user_id",userData.user.id).eq("status","paid").limit(1).maybeSingle();
    if(existingError)return json(500,{error:"pending_checkout_lookup_failed"});
    if(existing)return json(409,{error:"paid_checkout_already_pending_profile"});
    const {data:checkout,error:insertError}=await admin.from("razorpay_owner_checkouts").insert({
      owner_user_id:userData.user.id,plan_id:plan.id,billing_period:period,amount_paise:amount
    }).select("id").single();
    if(insertError||!checkout)return json(500,{error:"payment_order_reservation_failed"});
    const response=await fetch("https://api.razorpay.com/v1/orders",{
      method:"POST",headers:{"Authorization":"Basic "+btoa(keyId+":"+keySecret),"Content-Type":"application/json"},
      body:JSON.stringify({amount,currency:"INR",receipt:checkout.id,notes:{owner_user_id:userData.user.id,plan_id:plan.id,billing_period:period,purpose:"funtastik_owner_onboarding"}})
    });
    const provider=await response.json().catch(()=>({}));
    if(!response.ok||typeof provider.id!=="string"){
      await admin.from("razorpay_owner_checkouts").update({status:"failed",updated_at:new Date().toISOString()}).eq("id",checkout.id);
      return json(502,{error:"razorpay_order_creation_failed"});
    }
    const {error:persistError}=await admin.from("razorpay_owner_checkouts")
      .update({razorpay_order_id:provider.id,status:"created",updated_at:new Date().toISOString()}).eq("id",checkout.id);
    if(persistError)return json(500,{error:"order_persistence_failed"});
    return json(200,{checkout_id:checkout.id,order_id:provider.id,amount,currency:"INR",key_id:keyId,plan_id:plan.id,billing_period:period});
  }
  if(body.action==="verify_owner_payment"){
    if(!keyId||!keySecret||!razorpayMode)return json(503,{error:"payment_service_not_configured"});
    if(typeof body.checkout_id!=="string"||typeof body.order_id!=="string"||typeof body.payment_id!=="string"||
       typeof body.signature!=="string"||!/^[a-f0-9]{64}$/i.test(body.signature))
      return json(400,{error:"invalid_payment_verification"});
    const {data:checkout}=await admin.from("razorpay_owner_checkouts")
      .select("id,owner_user_id,razorpay_order_id,amount_paise,status,billing_period")
      .eq("id",body.checkout_id).eq("owner_user_id",userData.user.id).maybeSingle();
    if(!checkout||checkout.razorpay_order_id!==body.order_id)return json(404,{error:"owner_checkout_not_found"});
    const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(keySecret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
    const bytes=await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(body.order_id+"|"+body.payment_id));
    const expected=Array.from(new Uint8Array(bytes),b=>b.toString(16).padStart(2,"0")).join("");
    let diff=0;for(let i=0;i<expected.length;i++)diff|=expected.charCodeAt(i)^String(body.signature).toLowerCase().charCodeAt(i);
    if(diff!==0)return json(400,{error:"invalid_payment_signature"});
    const remote=await fetch("https://api.razorpay.com/v1/payments/"+encodeURIComponent(body.payment_id),{
      headers:{"Authorization":"Basic "+btoa(keyId+":"+keySecret)}
    });
    const payment=await remote.json().catch(()=>({}));
    if(!remote.ok||payment.status!=="captured"||payment.order_id!==body.order_id||
       payment.amount!==checkout.amount_paise||payment.currency!=="INR")
      return json(409,{error:"payment_not_captured_or_mismatch"});
    if(checkout.status==="completed")return json(200,{status:"completed",checkout_id:checkout.id});
    const {error:updateError}=await admin.from("razorpay_owner_checkouts").update({
      status:"paid",razorpay_payment_id:body.payment_id,paid_at:new Date().toISOString(),updated_at:new Date().toISOString()
    }).eq("id",checkout.id).in("status",["created","paid"]);
    if(updateError)return json(500,{error:"payment_recording_failed"});
    return json(200,{status:"paid",checkout_id:checkout.id,next_step:"create_restaurant_profile"});
  }
  if(body.action==="complete_owner_checkout"){
    if(typeof body.checkout_id!=="string"||typeof body.restaurant_id!=="string")
      return json(400,{error:"invalid_owner_checkout_completion"});
    const {data:subscriptionId,error:completeError}=await admin.rpc("complete_razorpay_owner_checkout",{
      p_checkout_id:body.checkout_id,p_owner_user_id:userData.user.id,p_restaurant_id:body.restaurant_id
    });
    if(completeError){
      console.error("Owner checkout completion failed",completeError);
      return json(409,{error:"owner_checkout_completion_failed"});
    }
    return json(200,{status:"active",subscription_id:subscriptionId});
  }
  if(body.action==="verify_payment"){
    if(!keyId||!keySecret||!razorpayMode) return json(503,{error:"payment_service_not_configured"});
    if(typeof body.order_id!=="string"||typeof body.payment_id!=="string"||typeof body.signature!=="string"||!/^[a-f0-9]{64}$/i.test(body.signature))
      return json(400,{error:"invalid_payment_verification"});
    const {data:order}=await admin.from("razorpay_subscription_orders").select("id,restaurant_id,razorpay_order_id,amount_paise,status,created_by,billing_period")
      .eq("razorpay_order_id",body.order_id).eq("created_by",userData.user.id).maybeSingle();
    if(!order) return json(404,{error:"subscription_order_not_found"});
    const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(keySecret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
    const bytes=await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(body.order_id+"|"+body.payment_id));
    const expected=Array.from(new Uint8Array(bytes),b=>b.toString(16).padStart(2,"0")).join("");
    let diff=0;for(let i=0;i<expected.length;i++)diff|=expected.charCodeAt(i)^String(body.signature).toLowerCase().charCodeAt(i);
    if(diff!==0)return json(400,{error:"invalid_payment_signature"});
    const remote=await fetch("https://api.razorpay.com/v1/payments/"+encodeURIComponent(body.payment_id),{
      headers:{"Authorization":"Basic "+btoa(keyId+":"+keySecret)}
    });
    const payment=await remote.json().catch(()=>({}));
    if(!remote.ok||payment.status!=="captured"||payment.order_id!==body.order_id||
       payment.amount!==order.amount_paise||payment.currency!=="INR")
      return json(409,{error:"payment_not_captured_or_mismatch"});
    const {data:subscriptionId,error:activationError}=await admin.rpc("activate_razorpay_subscription",{
      p_order_id:body.order_id,p_payment_id:body.payment_id,p_amount_paise:payment.amount,p_currency:"INR"
    });
    if(activationError)return json(500,{error:"subscription_activation_failed"});
    return json(200,{status:order.billing_period==="trial"?"trialing":"active",subscription_id:subscriptionId,review_status:"pending"});
  }
  if(body.action==="dashboard"){
    const {data:members,error:memberError}=await admin.from("restaurant_memberships")
      .select("restaurant_id,role,permissions,restaurants(id,name,status,timezone,currency_code,created_at)")
      .eq("user_id",userData.user.id).eq("status","active");
    if(memberError) return json(500,{error:"restaurant_lookup_failed"});
    const memberships=members??[];
    const ids=memberships.map((m:any)=>m.restaurant_id);
    if(!ids.length) return json(200,{restaurants:[],plans:[],subscriptions:[],devices:[]});
    const [subscriptionResult,planResult,deviceResult]=await Promise.all([
      admin.from("restaurant_subscriptions").select("restaurant_id,status,trial_started_at,trial_ends_at,current_period_starts_at,current_period_ends_at,grace_ends_at,updated_at,subscription_plans(id,code,name,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features)").in("restaurant_id",ids),
      admin.from("subscription_plans").select("id,code,name,description,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features").eq("is_active",true).order("monthly_price_paise"),
      admin.from("pos_devices").select("id,restaurant_id,display_name,app_role,platform,status,last_seen_at,created_at").in("restaurant_id",ids).order("created_at",{ascending:false})
    ]);
    if(subscriptionResult.error) {
      console.error("Dashboard subscription query failed",subscriptionResult.error);
      return json(500,{error:"dashboard_subscription_lookup_failed"});
    }
    if(planResult.error) {
      console.error("Dashboard plan query failed",planResult.error);
      return json(500,{error:"dashboard_plan_lookup_failed"});
    }
    if(deviceResult.error) {
      console.error("Dashboard device query failed",deviceResult.error);
      return json(500,{error:"dashboard_device_lookup_failed"});
    }
    return json(200,{restaurants:memberships,subscriptions:subscriptionResult.data??[],plans:planResult.data??[],devices:deviceResult.data??[]});
  }
  if(body.action==="plans"){
    // Plan discovery must not depend on a restaurant membership. Owners may
    // reach checkout before creating their first restaurant profile.
    const {data:plans,error:planError}=await admin.from("subscription_plans")
      .select("id,code,name,description,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features")
      .eq("is_active",true).order("monthly_price_paise");
    if(planError) {
      console.error("Subscription plan query failed",planError);
      return json(500,{error:"plan_lookup_failed"});
    }
    // Membership lookup is supplemental: it must never prevent the plan
    // selector from loading. Use separate queries rather than an embedded
    // relationship, which can fail when PostgREST relationship metadata is
    // stale after schema changes.
    let restaurants:Record<string,unknown>[]=[];
    const {data:members,error:memberError}=await admin.from("restaurant_memberships")
      .select("restaurant_id").eq("user_id",userData.user.id).eq("status","active").eq("role","owner");
    if(memberError) {
      console.error("Optional checkout restaurant lookup failed",memberError);
    } else {
      const ids=(members??[]).map((m:any)=>m.restaurant_id).filter((id:any)=>typeof id==="string");
      if(ids.length) {
        const {data:rows,error:restaurantError}=await admin.from("restaurants")
          .select("id,name,status").in("id",ids);
        if(restaurantError) console.error("Optional checkout restaurant details lookup failed",restaurantError);
        else restaurants=(rows??[]).map((r:any)=>({restaurant_id:r.id,restaurants:r}));
      }
    }
    return json(200,{restaurants,plans:plans??[]});
  }
  if(!keyId||!keySecret||!razorpayMode) return json(503,{error:"payment_service_not_configured"});
  if(body.action!=="create_order"||typeof body.restaurant_id!=="string"||
     typeof body.plan_id!=="string"||!["trial","monthly","annual"].includes(String(body.billing_period)))
    return json(400,{error:"invalid_subscription_order"});
  const restaurantId=body.restaurant_id,period=body.billing_period as "trial"|"monthly"|"annual";
  const {data:membership}=await admin.from("restaurant_memberships").select("id")
    .eq("restaurant_id",restaurantId).eq("user_id",userData.user.id).eq("role","owner").eq("status","active").maybeSingle();
  if(!membership) return json(403,{error:"restaurant_owner_required"});
  const {data:plan}=await admin.from("subscription_plans")
    .select("id,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,is_active")
    .eq("id",body.plan_id).eq("is_active",true).maybeSingle();
  if(!plan) return json(404,{error:"active_plan_not_found"});
  const amount=period==="trial"?plan.trial_price_paise:(period==="monthly"?plan.monthly_price_paise:plan.annual_price_paise);
  if(!Number.isSafeInteger(amount)||amount<100) return json(400,{error:"plan_price_not_configured"});
  if(period==="trial"&&(!Number.isInteger(plan.trial_days)||plan.trial_days<1)) return json(400,{error:"paid_trial_not_available"});
  if(period==="trial"){
    const {data:usedTrial,error:trialError}=await admin.from("subscription_payment_receipts").select("id")
      .eq("restaurant_id",restaurantId).eq("purpose","paid_trial").eq("status","verified").limit(1).maybeSingle();
    if(trialError) return json(500,{error:"trial_eligibility_check_failed"});
    if(usedTrial) return json(409,{error:"paid_trial_already_used"});
  }
  const {data:existing}=await admin.from("restaurant_subscriptions").select("id,status,current_period_ends_at,trial_ends_at")
    .eq("restaurant_id",restaurantId).maybeSingle();
  if((existing?.status==="active"&&existing.current_period_ends_at&&new Date(existing.current_period_ends_at)>new Date())||(existing?.status==="trialing"&&existing.trial_ends_at&&new Date(existing.trial_ends_at)>new Date()))
    return json(409,{error:"subscription_already_active"});
  const {data:order,error:insertError}=await admin.from("razorpay_subscription_orders").insert({
    restaurant_id:restaurantId,plan_id:plan.id,billing_period:period,amount_paise:amount,
    created_by:userData.user.id
  }).select("id").single();
  if(insertError||!order) return json(500,{error:"payment_order_reservation_failed"});
  const response=await fetch("https://api.razorpay.com/v1/orders",{
    method:"POST",headers:{"Authorization":"Basic "+btoa(keyId+":"+keySecret),"Content-Type":"application/json"},
    body:JSON.stringify({amount,currency:"INR",receipt:order.id,notes:{restaurant_id:restaurantId,plan_id:plan.id,billing_period:period,purpose:period==="trial"?"funtastik_paid_trial":"funtastik_subscription"}})
  });
  const provider=await response.json().catch(()=>({}));
  if(!response.ok||typeof provider.id!=="string"){
    await admin.from("razorpay_subscription_orders").update({status:"failed",updated_at:new Date().toISOString()}).eq("id",order.id);
    return json(502,{error:"razorpay_order_creation_failed"});
  }
  const {error:persistError}=await admin.from("razorpay_subscription_orders")
    .update({razorpay_order_id:provider.id,status:"created",updated_at:new Date().toISOString()}).eq("id",order.id);
  if(persistError) return json(500,{error:"order_persistence_failed"});
  return json(200,{order_id:provider.id,amount,currency:"INR",key_id:keyId,plan_id:plan.id,billing_period:period});
});
