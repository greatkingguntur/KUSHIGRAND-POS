(()=>{"use strict";
const root=document.querySelector("[data-ai-assistant]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let selectedId="",snapshot=null;
const money=n=>"₹"+(Number(n||0)/100).toLocaleString("en-IN",{maximumFractionDigits:0});
function message(s,bad=false){const e=$("[data-ai-message]");e.textContent=s;e.className=bad?"ai-error":"ai-muted";}
function period(){return {p_from:$("[data-ai-from]").value,p_to:$("[data-ai-to]").value};}
async function init(){if(!db){message("Supabase configuration is unavailable.",true);return;}const {data:{user},error}=await db.auth.getUser();if(error||!user){location.href="login.html";return;}
const {data,error:me}=await db.from("restaurant_memberships").select("restaurant_id,role,restaurants(name)").eq("user_id",user.id).eq("status","active").in("role",["owner","manager"]);
if(me)throw me;const rows=data||[];const sel=$("[data-ai-restaurant]");sel.innerHTML=rows.map(x=>'<option value="'+esc(x.restaurant_id)+'">'+esc(x.restaurants?.name||"Restaurant")+' · '+esc(x.role)+'</option>').join("")||'<option value="">No owner or manager account found</option>';
if(!rows.length){message("This workspace is restricted to active restaurant owners and managers.",true);return;}
selectedId=(await FuntastikAccess.enter(db,user,rows)).restaurant_id;sel.value=selectedId;sel.addEventListener("change",()=>{selectedId=sel.value;load().catch(e=>message(e.message,true));});
const today=new Date(),from=new Date();from.setDate(today.getDate()-29);const fmt=d=>{const x=new Date(d.getTime()-d.getTimezoneOffset()*60000);return x.toISOString().slice(0,10);};$("[data-ai-from]").value=fmt(from);$("[data-ai-to]").value=fmt(today);
await load();}
async function load(){if(!selectedId)return;message("Loading verified operational data…");const {p_from,p_to}=period();if(!p_from||!p_to||p_from>p_to)throw Error("Select a valid date range.");
const {data,error}=await db.rpc("funtastik_owner_intelligence_snapshot",{p_restaurant_id:selectedId,p_from,p_to});if(error)throw error;snapshot=data;
const sales=(data.daily_sales||[]).reduce((s,x)=>s+Number(x.collected_paise||0),0),orders=(data.daily_sales||[]).reduce((s,x)=>s+Number(x.paid_orders||0),0);
$("[data-ai-sales]").textContent=money(sales);$("[data-ai-orders]").textContent=String(orders);$("[data-ai-forecast]").textContent=money(data.sales_forecast?.next_7_days_estimated_sales_paise);
$("[data-ai-low]").textContent=String((data.low_stock_ingredients||[]).length);
$("[data-ai-items]").innerHTML=(data.menu_performance||[]).map(x=>'<tr><td>'+esc(x.item)+'</td><td>'+Number(x.quantity||0).toFixed(2)+'</td><td>'+money(x.sales_paise)+'</td><td>'+money(x.estimated_ingredient_cost_paise)+'</td><td>'+money(x.estimated_contribution_paise)+'</td></tr>').join("")||'<tr><td colspan="5">No paid item sales for this period.</td></tr>';
$("[data-ai-stock]").innerHTML=(data.low_stock_ingredients||[]).map(x=>'<tr><td>'+esc(x.ingredient)+'</td><td>'+esc(x.stock_milli)+' '+esc(x.unit)+'</td><td>'+esc(x.threshold_milli)+' '+esc(x.unit)+'</td></tr>').join("")||'<tr><td colspan="3">No ingredients currently below configured thresholds.</td></tr>';
$("[data-ai-result]").textContent="Snapshot refreshed. Ask a question to generate prioritized recommendations.\n\nForecast method: "+data.sales_forecast.method+"\n"+data.data_boundaries.join("\n");
await history();message("Dashboard refreshed from your tenant-scoped data.");}
async function history(){const {data,error}=await db.from("web_pos_ai_insights").select("id,period_start,period_end,insight_text,created_at").eq("restaurant_id",selectedId).order("created_at",{ascending:false}).limit(8);if(error)throw error;
$("[data-ai-history]").innerHTML=(data||[]).map(x=>'<article style="border-bottom:1px solid #eee8f8;padding:10px 0"><small>'+esc(x.period_start)+' – '+esc(x.period_end)+' · '+new Date(x.created_at).toLocaleString()+'</small><p>'+esc(x.insight_text)+'</p></article>').join("")||"No saved summaries yet.";}
async function ask(){if(!selectedId)return;const {p_from,p_to}=period(),question=$("[data-ai-question]").value.trim();message("Analyzing your business data…");const {data,error}=await db.functions.invoke("funtastik-business-assistant",{body:{restaurant_id:selectedId,period_start:p_from,period_end:p_to,question:question||"Give me the most important business insights and actions."}});if(error)throw error;if(data?.error)throw Error(data.message||data.error);$("[data-ai-result]").textContent=data.insight_text||"No recommendations returned.";await history();message("AI recommendations generated and saved.");}
$("[data-ai-ask]").addEventListener("click",()=>ask().catch(e=>message(e.message||"AI request failed.",true)));
$("[data-ai-refresh]").addEventListener("click",()=>load().catch(e=>message(e.message,true)));
$("[data-ai-from]").addEventListener("change",()=>{if(snapshot)load().catch(e=>message(e.message,true));});
$("[data-ai-to]").addEventListener("change",()=>{if(snapshot)load().catch(e=>message(e.message,true));});
init().catch(e=>message(e.message||"Could not load owner intelligence.",true));
})();