import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors={"Access-Control-Allow-Origin":"https://funtastikpos.co.in","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json(405,{error:"method_not_allowed"});
 const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),openai=Deno.env.get("OPENAI_API_KEY");
 if(!url||!anon||!service)return json(503,{error:"server_not_configured"});
 if(!openai)return json(503,{error:"ai_provider_not_configured",message:"Configure OPENAI_API_KEY for the Supabase Edge Function to enable AI-generated insights."});
 const auth=req.headers.get("Authorization");if(!auth?.startsWith("Bearer "))return json(401,{error:"authentication_required"});
 const user=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
 const {data:u,error:ue}=await user.auth.getUser();if(ue||!u.user)return json(401,{error:"invalid_session"});
 let body:{restaurant_id?:string;period_start?:string;period_end?:string};
 try{body=await req.json();}catch{return json(400,{error:"invalid_json"});}
 const rid=body.restaurant_id||"",start=body.period_start||"",end=body.period_end||"";
 if(!/^[0-9a-f-]{36}$/i.test(rid)||!/^\d{4}-\d{2}-\d{2}$/.test(start)||!/^\d{4}-\d{2}-\d{2}$/.test(end)||start>end)return json(400,{error:"invalid_period"});
 if((Date.parse(end+"T00:00:00Z")-Date.parse(start+"T00:00:00Z"))/86400000>90)return json(400,{error:"period_too_large"});
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:member,error:me}=await admin.from("restaurant_memberships").select("role").eq("restaurant_id",rid).eq("user_id",u.user.id).eq("status","active").maybeSingle();
 if(me||!member||!["owner","manager"].includes(member.role))return json(403,{error:"owner_or_manager_required"});
 const [payments,items,ingredients,recipes]=await Promise.all([
  admin.from("payment_transactions").select("order_id,amount_paise,paid_at,method").eq("restaurant_id",rid).eq("status","paid").gte("paid_at",start+"T00:00:00Z").lte("paid_at",end+"T23:59:59Z"),
  admin.from("restaurant_order_items").select("order_id,item_name,quantity,unit_price_paise,status").eq("restaurant_id",rid).neq("status","cancelled"),
  admin.from("web_pos_ingredients").select("id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli,unit_cost_paise_per_unit").eq("restaurant_id",rid).eq("is_active",true),
  admin.from("web_pos_recipe_components").select("menu_item_id,quantity_per_menu_unit_milli,ingredient_id").eq("restaurant_id",rid)
 ]);
 for(const r of [payments,items,ingredients,recipes])if(r.error){console.error("Analytics query failed",r.error);return json(500,{error:"analytics_data_unavailable"});}
 const paidIds=new Set((payments.data||[]).map((p:any)=>p.order_id));
 const orderIds=[...new Set((payments.data||[]).map((p:any)=>p.order_id))];
 const {data:orders,error:orderError}=await admin.from("restaurant_orders").select("id,total_paise").eq("restaurant_id",rid).in("id",orderIds.length?orderIds:["00000000-0000-0000-0000-000000000000"]);
 if(orderError)return json(500,{error:"order_totals_unavailable"});
 const paidByOrder=new Map<string,number>();for(const p of payments.data||[])paidByOrder.set(p.order_id,(paidByOrder.get(p.order_id)||0)+Number(p.amount_paise||0));
 const paidIds=new Set((orders||[]).filter((o:any)=> (paidByOrder.get(o.id)||0)>=Number(o.total_paise)).map((o:any)=>o.id));
 const sales=(payments.data||[]).filter((p:any)=>paidIds.has(p.order_id)).reduce((s:number,p:any)=>s+Number(p.amount_paise||0),0);
 const itemTotals=new Map<string,{quantity:number;revenue:number}>();
 for(const i of items.data||[]){if(!paidIds.has(i.order_id))continue;const key=i.item_name;const v=itemTotals.get(key)||{quantity:0,revenue:0};v.quantity+=Number(i.quantity);v.revenue+=Number(i.quantity)*Number(i.unit_price_paise);itemTotals.set(key,v);}
 const top=[...itemTotals.entries()].map(([name,v])=>({name,...v})).sort((a,b)=>b.revenue-a.revenue).slice(0,10);
 const low=(ingredients.data||[]).filter((i:any)=>Number(i.stock_quantity_milli)<=Number(i.low_stock_threshold_milli)).map((i:any)=>({name:i.name,stock:i.stock_quantity_milli,unit:i.unit_code}));
 const recipeCost=(recipes.data||[]).reduce((s:number,r:any)=>{const i=(ingredients.data||[]).find((x:any)=>x.id===r.ingredient_id);return s+(i?Number(r.quantity_per_menu_unit_milli)/1000*Number(i.unit_cost_paise_per_unit):0);},0);
 const facts={period:{start,end},collected_sales_inr:(sales/100).toFixed(2),paid_order_count:paidIds.size,top_items:top,low_stock_ingredients:low,recipe_component_cost_paise_total:Math.round(recipeCost)};
 const prompt="You are an operations analyst for an Indian restaurant. Use only these verified facts; do not invent missing data or claim true profit when rent, wages, utilities and complete ingredient costs are unavailable. Give 3-6 prioritized, practical recommendations, quantify only from supplied data, distinguish observations from hypotheses, and flag missing data. Return concise plain text with headings. Data: "+JSON.stringify(facts);
 const response=await fetch("https://api.openai.com/v1/chat/completions",{method:"POST",headers:{"Authorization":"Bearer "+openai,"Content-Type":"application/json"},body:JSON.stringify({model:"gpt-4o-mini",temperature:0.2,messages:[{role:"system",content:"You produce careful, evidence-grounded restaurant operating insights."},{role:"user",content:prompt}]})});
 if(!response.ok){console.error("AI provider error",response.status,await response.text());return json(502,{error:"ai_provider_error"});}
 const result=await response.json();const insight=String(result.choices?.[0]?.message?.content||"").trim();if(!insight)return json(502,{error:"empty_ai_response"});
 const {data:saved,error:saveError}=await admin.from("web_pos_ai_insights").insert({restaurant_id:rid,period_start:start,period_end:end,insight_text:insight,model:"gpt-4o-mini",generated_by:u.user.id}).select("id,created_at").single();
 if(saveError){console.error("AI insight save failed",saveError);return json(500,{error:"insight_save_failed"});}
 return json(200,{id:saved.id,created_at:saved.created_at,insight_text:insight,facts});
});