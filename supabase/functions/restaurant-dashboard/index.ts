import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-supabase-api-version","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
  if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
  if(req.method!=="POST") return json(405,{error:"method_not_allowed"});
  const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if(!url||!anon||!service) return json(503,{error:"server_not_configured"});
  const auth=req.headers.get("Authorization");
  if(!auth?.startsWith("Bearer ")) return json(401,{error:"authentication_required"});
  const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data:userData,error:userError}=await user.auth.getUser();
  if(userError||!userData.user?.email_confirmed_at) return json(401,{error:"verified_owner_session_required"});
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:members,error:memberError}=await admin.from("restaurant_memberships")
    .select("restaurant_id,role,permissions").eq("user_id",userData.user.id).eq("status","active");
  if(memberError){console.error("Dashboard membership lookup failed",memberError);return json(500,{error:"restaurant_lookup_failed"});}
  let memberships=members??[];
  const {data:availablePlans,error:availablePlansError}=await admin.from("subscription_plans")
    .select("id,code,name,description,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features")
    .eq("is_active",true).order("monthly_price_paise");
  if(availablePlansError){console.error("Dashboard plan lookup failed",availablePlansError);return json(500,{error:"dashboard_plan_lookup_failed"});}
  if(!memberships.length){
    // First successful Google sign-in lands directly in the dashboard. Provision
    // one default restaurant and its account-level 3-day trial exactly once.
    const {error:trialError}=await admin.rpc("provision_first_login_trial",{
      p_user_id:userData.user.id,
      p_restaurant_name:"My Restaurant"
    });
    if(trialError){
      console.error("First-login trial provisioning failed",trialError);
      return json(503,{error:"first_login_trial_unavailable"});
    }
    const {data:createdMemberships,error:createdMembershipError}=await admin.from("restaurant_memberships")
      .select("restaurant_id,role,permissions").eq("user_id",userData.user.id).eq("status","active");
    if(createdMembershipError){
      console.error("First-login membership lookup failed",createdMembershipError);
      return json(500,{error:"restaurant_lookup_failed"});
    }
    memberships=createdMemberships??[];
  }
  const ids=memberships.map((m:any)=>m.restaurant_id);
  // Keep the dashboard's restaurant lookup compatible with production schemas
  // that may not yet expose optional profile columns in PostgREST's schema cache.
  // Core identity/status fields are sufficient to render the workspace; timezone
  // and currency safely default in the browser when absent.
  const [restaurantResult,subscriptionResult,planResult,deviceResult,trialResult]=await Promise.all([
    admin.from("restaurants").select("id,name,status,timezone,currency_code,created_at").in("id",ids),
    admin.from("restaurant_subscriptions").select("restaurant_id,plan_id,status,trial_started_at,trial_ends_at,current_period_starts_at,current_period_ends_at,grace_ends_at,updated_at").in("restaurant_id",ids),
    Promise.resolve({data:availablePlans??[],error:null}),
    admin.from("pos_devices").select("id,restaurant_id,display_name,app_role,platform,status,last_seen_at,created_at").in("restaurant_id",ids).order("created_at",{ascending:false}),
    admin.from("account_trials").select("restaurant_id,started_at,ends_at").eq("user_id",userData.user.id).maybeSingle()
  ]);
  if(restaurantResult.error){
    console.error("Dashboard restaurant details lookup failed",{
      code:restaurantResult.error.code,
      message:restaurantResult.error.message,
      details:restaurantResult.error.details,
      hint:restaurantResult.error.hint
    });
    return json(500,{error:"dashboard_restaurant_lookup_failed",error_code:restaurantResult.error.code??"unknown"});
  }
  if(subscriptionResult.error){console.error("Dashboard subscription lookup failed",subscriptionResult.error);return json(500,{error:"dashboard_subscription_lookup_failed"});}
  if(planResult.error){console.error("Dashboard plan lookup failed",planResult.error);return json(500,{error:"dashboard_plan_lookup_failed"});}
  if(deviceResult.error){console.error("Dashboard device lookup failed",deviceResult.error);return json(500,{error:"dashboard_device_lookup_failed"});}
  if(trialResult.error){console.error("Dashboard trial lookup failed",trialResult.error);return json(500,{error:"dashboard_trial_lookup_failed"});}
  const restaurantsById=new Map((restaurantResult.data??[]).map((r:any)=>[r.id,r]));
  const plansById=new Map((planResult.data??[]).map((p:any)=>[p.id,p]));
  const restaurants=memberships.map((m:any)=>({...m,restaurants:restaurantsById.get(m.restaurant_id)})).filter((m:any)=>m.restaurants);
  const subscriptions=(subscriptionResult.data??[]).map((s:any)=>({...s,subscription_plans:plansById.get(s.plan_id)??null}));
  return json(200,{restaurants,subscriptions,plans:planResult.data??[],devices:deviceResult.data??[],trial:trialResult.data??null});
});
