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
 let body:Record<string,unknown>;try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 if(!body||typeof body!=="object"||Array.isArray(body))return json(400,{error:"invalid_request"});
 const restaurantId=String(body.restaurant_id||""),action=String(body.action||"");
 if(!uuid.test(restaurantId))return json(400,{error:"invalid_restaurant_id"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:membership,error:membershipError}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",restaurantId).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(membershipError)return json(500,{error:"membership_lookup_failed"});
 if(!membership||!["owner","manager","server"].includes(membership.role))return json(403,{error:"room_service_access_required"});
 try{
  if(action==="rooms"){
   const {data,error}=await admin.from("hospitality_guest_stays").select("id,room_id,primary_guest_id,actual_check_in_at,expected_check_out_at,hospitality_rooms!inner(id,room_number,room_name),hospitality_guests!inner(id,full_name,mobile_number)").eq("restaurant_id",restaurantId).eq("status","active").order("actual_check_in_at",{ascending:true}).limit(300);
   if(error)throw error;
   return json(200,{stays:(data||[]).map((s:any)=>({...s,room:Array.isArray(s.hospitality_rooms)?s.hospitality_rooms[0]:s.hospitality_rooms,guest:Array.isArray(s.hospitality_guests)?s.hospitality_guests[0]:s.hospitality_guests}))});
  }
  if(action==="menu"){
   const {data:items,error}=await admin.from("menu_items").select("id,name,price_paise,category_id,is_available,sort_order").eq("restaurant_id",restaurantId).eq("is_available",true).order("sort_order").limit(1000);
   if(error)throw error;
   const ids=(items||[]).map((x:any)=>x.id);
   const {data:options,error:optionError}=ids.length?await admin.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise,sort_order").eq("restaurant_id",restaurantId).eq("is_active",true).in("menu_item_id",ids).order("sort_order"):{data:[],error:null};
   if(optionError)throw optionError;
   return json(200,{items:(items||[]).map((item:any)=>({...item,options:(options||[]).filter((o:any)=>o.menu_item_id===item.id)}))});
  }
  if(action==="create"){
   const stayId=String(body.stay_id||"");
   if(!uuid.test(stayId)||!Array.isArray(body.items)||body.items.length<1||body.items.length>100)return json(400,{error:"invalid_room_service_order"});
   const clean=body.items.map((item:any)=>({menu_item_id:String(item?.menu_item_id||""),quantity:Number(item?.quantity),option_ids:Array.isArray(item?.option_ids)?item.option_ids.map(String):[],special_instructions:typeof item?.special_instructions==="string"?item.special_instructions.slice(0,500):""}));
   if(clean.some((x:any)=>!uuid.test(x.menu_item_id)||!Number.isInteger(x.quantity)||x.quantity<1||x.quantity>100||x.option_ids.some((id:string)=>!uuid.test(id))))return json(400,{error:"invalid_room_service_items"});
   const {data,error}=await admin.rpc("place_hospitality_room_service_order",{p_restaurant_id:restaurantId,p_stay_id:stayId,p_items:clean,p_notes:typeof body.notes==="string"?body.notes.slice(0,500):null});
   if(error){
    const m=error.message||"";
    if(m.includes("No active guest stay"))return json(409,{error:"active_stay_required"});
    if(m.includes("Menu item unavailable")||m.includes("Menu option is no longer available"))return json(409,{error:"menu_item_unavailable"});
    if(m.includes("folio is closed"))return json(409,{error:"folio_closed"});
    if(m.includes("Room service access"))return json(403,{error:"room_service_access_required"});
    if(m.includes("invalid")||m.includes("quantity")||m.includes("Add at least"))return json(400,{error:"invalid_room_service_order"});
    throw error;
   }
   return json(201,{order_id:data});
  }
  if(action==="history"){
   const {data:orders,error}=await admin.from("restaurant_orders")
    .select("id,order_number,status,created_at,total_paise,notes,hospitality_stay_id,restaurant_order_items(id,item_name,quantity,status,special_instructions),kitchen_tickets(id,ticket_number,status,received_at,ready_at)")
    .eq("restaurant_id",restaurantId).eq("source","room_service")
    .order("created_at",{ascending:false}).limit(100);
   if(error)throw error;
   const stays=[...new Set((orders||[]).map((o:any)=>o.hospitality_stay_id).filter(Boolean))];
   const {data:stayRows,error:stayError}=stays.length?await admin.from("hospitality_guest_stays")
    .select("id,room_id,hospitality_rooms!inner(room_number)").eq("restaurant_id",restaurantId).in("id",stays):{data:[],error:null};
   if(stayError)throw stayError;
   const roomMap=new Map((stayRows||[]).map((s:any)=>[s.id,Array.isArray(s.hospitality_rooms)?s.hospitality_rooms[0]?.room_number:s.hospitality_rooms?.room_number]));
   return json(200,{orders:(orders||[]).map((o:any)=>({...o,room_number:roomMap.get(o.hospitality_stay_id)||null}))});
  }
  if(action==="folio"){
   const stayId=String(body.stay_id||"");if(!uuid.test(stayId))return json(400,{error:"invalid_stay_id"});
   const {data:folio,error}=await admin.from("hospitality_guest_folios").select("id,status,subtotal_paise,discount_paise,tax_paise,total_paise,paid_paise,updated_at").eq("restaurant_id",restaurantId).eq("stay_id",stayId).maybeSingle();
   if(error)throw error;
   if(!folio)return json(200,{folio:null,charges:[]});
   const {data:charges,error:chargeError}=await admin.from("hospitality_folio_charges").select("id,charge_type,description,quantity,unit_amount_paise,amount_paise,order_id,created_at").eq("restaurant_id",restaurantId).eq("folio_id",folio.id).order("created_at",{ascending:true}).limit(500);
   if(chargeError)throw chargeError;
   return json(200,{folio,charges:charges||[]});
  }
  return json(400,{error:"unsupported_action"});
 }catch(error){console.error("hospitality-room-service",error);return json(500,{error:"room_service_request_failed"});}
});
