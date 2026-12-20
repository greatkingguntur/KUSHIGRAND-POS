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
  const sessions=await user.rpc("my_pos_sessions");
  if(sessions.error) return json(503,{error:"session_verification_unavailable"});
  if(!sessions.data?.some((s:{current_device:boolean})=>s.current_device))
    return json(401,{error:"session_expired"});
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:members,error:memberError}=await admin.from("restaurant_memberships")
    .select("restaurant_id,role,permissions").eq("user_id",userData.user.id).eq("status","active");
  if(memberError){console.error("Dashboard membership lookup failed",memberError);return json(500,{error:"restaurant_lookup_failed"});}
  // A Google-authenticated account starts with its own account dashboard.
  // The owner explicitly creates a restaurant profile; never silently create
  // a placeholder restaurant during login or dashboard loading.
  const memberships=members??[];
  const ids=memberships.map((m:any)=>m.restaurant_id);
  // Keep the dashboard's restaurant lookup compatible with production schemas
  // that may not yet expose optional profile columns in PostgREST's schema cache.
  // Core identity/status fields are sufficient to render the workspace; timezone
  // and currency safely default in the browser when absent.
  const [restaurantResult,deviceResult]=await Promise.all([
    admin.from("restaurants").select("id,name,status,timezone,currency_code,created_at").eq("status","active").in("id",ids),
    admin.from("pos_devices").select("id,restaurant_id,display_name,app_role,platform,status,last_seen_at,created_at").in("restaurant_id",ids).order("created_at",{ascending:false})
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
  const restaurantsById=new Map((restaurantResult.data??[]).map((r:any)=>[r.id,r]));
  const restaurants=memberships.map((m:any)=>({...m,restaurants:restaurantsById.get(m.restaurant_id)})).filter((m:any)=>m.restaurants);
  return json(200,{restaurants,devices:deviceResult.data??[]});
});
