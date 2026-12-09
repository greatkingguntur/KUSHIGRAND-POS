import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const taskTypes=["cleaning","inspection","maintenance","linen","minibar","turndown"];
const transitions:Record<string,string[]>={pending:["in_progress","completed","cancelled"],in_progress:["pending","completed","cancelled"],completed:[],cancelled:[]};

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
 if(!body||typeof body!=="object"||Array.isArray(body))return json(400,{error:"invalid_request"});
 const restaurantId=String(body.restaurant_id||""),action=String(body.action||"");
 if(!uuid.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(membershipError)return json(500,{error:"membership_lookup_failed"});
 if(!membership||!["owner","manager"].includes(membership.role))return json(403,{error:"owner_or_manager_required"});
 try{
  if(action==="list"){
   const allowed=["pending","in_progress","completed","cancelled"];
   let query=admin.from("hospitality_housekeeping_tasks").select("id,room_id,task_type,status,assigned_to,due_at,notes,completed_at,created_at,updated_at,room:hospitality_rooms(room_number,room_name,floor_number)").eq("restaurant_id",restaurantId).order("due_at",{ascending:true,nullsFirst:false}).order("created_at",{ascending:false});
   if(typeof body.status==="string"&&allowed.includes(body.status))query=query.eq("status",body.status);
   const {data,error}=await query.limit(500);if(error)throw error;
   return json(200,{tasks:data||[]});
  }
  if(action==="create"){
   const roomId=String(body.room_id||""),taskType=String(body.task_type||"");
   const assigned=typeof body.assigned_to==="string"?body.assigned_to.trim().slice(0,120):"";
   const notes=typeof body.notes==="string"?body.notes.trim().slice(0,2000):"";
   const dueAt=body.due_at==null||body.due_at===""?null:String(body.due_at);
   if(!uuid.test(roomId)||!taskTypes.includes(taskType))return json(400,{error:"invalid_task_fields"});
   if(dueAt!==null&&!Number.isFinite(Date.parse(dueAt)))return json(400,{error:"invalid_due_date"});
   const {data:room,error:roomError}=await admin.from("hospitality_rooms").select("id").eq("restaurant_id",restaurantId).eq("id",roomId).eq("is_active",true).maybeSingle();
   if(roomError)throw roomError;if(!room)return json(404,{error:"active_room_not_found"});
   const {data,error}=await admin.from("hospitality_housekeeping_tasks").insert({restaurant_id:restaurantId,room_id:roomId,task_type:taskType,assigned_to:assigned||null,notes:notes||null,due_at:dueAt,created_by:identity.user.id,updated_by:identity.user.id}).select("id,room_id,task_type,status,assigned_to,due_at,notes,created_at").single();
   if(error)throw error;
   return json(201,{task:data});
  }
  if(action==="set_status"){
   const taskId=String(body.task_id||""),next=String(body.status||"");
   if(!uuid.test(taskId)||!["pending","in_progress","completed","cancelled"].includes(next))return json(400,{error:"invalid_task_status"});
   const {data:current,error:readError}=await admin.from("hospitality_housekeeping_tasks").select("status").eq("restaurant_id",restaurantId).eq("id",taskId).maybeSingle();
   if(readError)throw readError;if(!current)return json(404,{error:"task_not_found"});
   if(current.status===next)return json(200,{unchanged:true,status:next});
   if(!transitions[current.status]?.includes(next))return json(409,{error:"invalid_task_status_transition",from:current.status,to:next});
   const completedAt=next==="completed"?new Date().toISOString():null;
   const {data,error}=await admin.from("hospitality_housekeeping_tasks").update({status:next,completed_at:completedAt,updated_by:identity.user.id,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",taskId).eq("status",current.status).select("id,status,completed_at,updated_at").maybeSingle();
   if(error)throw error;if(!data)return json(409,{error:"task_status_changed_concurrently"});
   return json(200,{task:data});
  }
  if(action==="update"){
   const taskId=String(body.task_id||"");
   if(!uuid.test(taskId))return json(400,{error:"invalid_task_id"});
   const assigned=typeof body.assigned_to==="string"?body.assigned_to.trim().slice(0,120):"";
   const notes=typeof body.notes==="string"?body.notes.trim().slice(0,2000):"";
   const dueAt=body.due_at==null||body.due_at===""?null:String(body.due_at);
   if(dueAt!==null&&!Number.isFinite(Date.parse(dueAt)))return json(400,{error:"invalid_due_date"});
   const {data,error}=await admin.from("hospitality_housekeeping_tasks").update({assigned_to:assigned||null,notes:notes||null,due_at:dueAt,updated_by:identity.user.id,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",taskId).in("status",["pending","in_progress"]).select("id,assigned_to,notes,due_at,status,updated_at").maybeSingle();
   if(error)throw error;if(!data)return json(404,{error:"editable_task_not_found"});
   return json(200,{task:data});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){
  console.error("hospitality-housekeeping",error);
  return json(500,{error:"housekeeping_request_failed"});
 }
});