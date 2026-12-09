import {createClient} from "https://esm.sh/@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(s:number,b:Record<string,unknown>)=>new Response(JSON.stringify(b),{status:s,headers:{...cors,"Content-Type":"application/json"}});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");if(!url||!anon||!key)return json(503,{error:"server_not_configured"});
 const auth=req.headers.get("Authorization");if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}}),{data:identity,error:ie}=await user.auth.getUser();if(ie||!identity.user)return json(401,{error:"invalid_session"});
 let b:Record<string,unknown>;try{b=await req.json();}catch{return json(400,{error:"invalid_json"});}
 const restaurant=String(b?.restaurant_id||""),ids=Array.isArray(b?.order_ids)?b.order_ids:[];if(!uuid.test(restaurant)||ids.length<1||ids.length>100||ids.some(x=>!uuid.test(String(x))))return json(400,{error:"invalid_request"});
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}}),{data:member,error:me}=await db.from("restaurant_memberships").select("role").eq("restaurant_id",restaurant).eq("user_id",identity.user.id).eq("status","active").maybeSingle();
 if(me)return json(500,{error:"membership_lookup_failed"});if(!member||!["owner","manager","kitchen","server"].includes(member.role))return json(403,{error:"kitchen_access_required"});
 try{
  const {data:orders,error}=await db.from("restaurant_orders").select("id,source,table_id,hospitality_room_id,hospitality_stay_id,web_pos_hall_booking_id").eq("restaurant_id",restaurant).in("id",ids);
  if(error)throw error;const rows=orders||[];
  const roomIds=[...new Set(rows.map(x=>x.hospitality_room_id).filter(Boolean))],stayIds=[...new Set(rows.map(x=>x.hospitality_stay_id).filter(Boolean))],bookingIds=[...new Set(rows.map(x=>x.web_pos_hall_booking_id).filter(Boolean))];
  const [rooms,stays,bookings]=await Promise.all([
   roomIds.length?db.from("hospitality_rooms").select("id,room_number").eq("restaurant_id",restaurant).in("id",roomIds):Promise.resolve({data:[],error:null}),
   stayIds.length?db.from("hospitality_guest_stays").select("id,primary_guest_id").eq("restaurant_id",restaurant).in("id",stayIds):Promise.resolve({data:[],error:null}),
   bookingIds.length?db.from("web_pos_hall_bookings").select("id,event_name,booking_reference").eq("restaurant_id",restaurant).in("id",bookingIds):Promise.resolve({data:[],error:null})
  ]);
  if(rooms.error)throw rooms.error;if(stays.error)throw stays.error;if(bookings.error)throw bookings.error;
  const guestIds=[...new Set((stays.data||[]).map(x=>x.primary_guest_id).filter(Boolean))];
  const guests=guestIds.length?await db.from("hospitality_guests").select("id,full_name").eq("restaurant_id",restaurant).in("id",guestIds):{data:[],error:null};if(guests.error)throw guests.error;
  const rm=new Map((rooms.data||[]).map(x=>[x.id,x.room_number])),sm=new Map((stays.data||[]).map(x=>[x.id,x.primary_guest_id])),gm=new Map((guests.data||[]).map(x=>[x.id,x.full_name])),bm=new Map((bookings.data||[]).map(x=>[x.id,x]));
  return json(200,{contexts:rows.map(o=>{const room=rm.get(o.hospitality_room_id),guest=gm.get(sm.get(o.hospitality_stay_id)),booking=bm.get(o.web_pos_hall_booking_id);return {order_id:o.id,source:o.source||"table",table_id:o.table_id,room_number:room||null,guest_name:guest||null,event_name:booking?.event_name||null,booking_reference:booking?.booking_reference||null};})});
 }catch(e){console.error("hospitality-kitchen-context",e);return json(500,{error:"kitchen_context_failed"});}
});