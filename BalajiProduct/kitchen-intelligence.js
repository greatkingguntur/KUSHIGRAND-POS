(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="kitchen"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
let restaurantId="",observer=null;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const panel=document.createElement("section");panel.className="kitchen-intelligence";panel.innerHTML='<div class="ki-head"><div><b>Kitchen Intelligence</b><small>Live workload · rush queue · preparation performance</small></div><button type="button" data-ki-refresh>Refresh insights</button></div><div class="ki-metrics" data-ki-metrics><article><b>—</b><span>Active tickets</span></article><article><b>—</b><span>Rush orders</span></article><article><b>—</b><span>Delayed orders</span></article><article><b>—</b><span>Avg. prep time</span></article></div><div class="ki-warning" data-ki-warnings hidden></div><div class="ki-report" data-ki-report></div>';
const queue=root.querySelector("[data-kitchen-queue]");
if(queue)queue.parentNode.insertBefore(panel,queue);
const style=document.createElement("style");style.textContent=".kitchen-intelligence{margin:10px 0 18px;padding:16px;border:1px solid #d8c9ed;border-radius:15px;background:#f7f2ff;color:#302447}.ki-head{display:flex;justify-content:space-between;gap:12px;align-items:center;flex-wrap:wrap}.ki-head b{display:block;font-size:1.12rem}.ki-head small{display:block;color:#665b78}.ki-head button,.ki-ticket-actions button{border:1px solid #d5c3ee;border-radius:8px;background:#e9ddfb;color:#302447;padding:8px 11px;font-weight:750;cursor:pointer}.ki-metrics{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:9px;margin-top:13px}.ki-metrics article{padding:11px;background:#fff;border:1px solid #e6dcf2;border-radius:10px}.ki-metrics b{display:block;font-size:1.3rem}.ki-metrics span,.ki-warning,.ki-report{font-size:.85rem;color:#665b78}.ki-warning{margin-top:10px;padding:9px;border-radius:8px;background:#fff0e8;color:#8a3c22}.ki-report{margin-top:10px}.ki-ticket-actions{display:flex;gap:7px;align-items:center;flex-wrap:wrap;margin:10px 0}.ki-ticket-actions select{max-width:125px;padding:7px;border:1px solid #d5c3ee;border-radius:8px;background:white;color:#302447}.ki-ticket-actions .ki-rush{background:#ffe4dc;border-color:#f1b9a8;color:#8a301b}.ki-ticket-meta{font-size:.82rem;color:#6c5b80;margin:5px 0}@media(max-width:620px){.ki-metrics{grid-template-columns:repeat(2,minmax(0,1fr))}}";
document.head.appendChild(style);
function message(text){const e=root.querySelector("[data-kitchen-message]");if(e){e.textContent=text;e.hidden=!text;e.dataset.error="false";}}
function addTicketControls(){
 root.querySelectorAll("[data-ticket]").forEach(card=>{
  if(card.querySelector("[data-ki-ticket-actions]"))return;
  const id=card.getAttribute("data-ticket");if(!id)return;
  const actions=document.createElement("div");actions.className="ki-ticket-actions";actions.dataset.kiTicketActions="1";
  actions.innerHTML='<label>Priority <select data-ki-priority><option value="1">1 · Critical</option><option value="2">2 · Rush</option><option value="3" selected>3 · Normal</option><option value="4">4 · Low</option><option value="5">5 · Lowest</option></select></label><button type="button" class="ki-rush" data-ki-rush>Rush order</button><label>ETA <select data-ki-eta><option value="">Set ETA…</option><option value="5">5 min</option><option value="10">10 min</option><option value="15">15 min</option><option value="20">20 min</option><option value="30">30 min</option><option value="45">45 min</option><option value="60">60 min</option></select></label><span class="ki-ticket-meta" data-ki-ticket-meta></span>';
  const header=card.querySelector("header");if(header)header.insertAdjacentElement("afterend",actions);else card.prepend(actions);
  actions.querySelector("[data-ki-rush]").onclick=()=>setPriority(id,2);
  actions.querySelector("[data-ki-priority]").onchange=e=>setPriority(id,Number(e.target.value));
  actions.querySelector("[data-ki-eta]").onchange=e=>{if(e.target.value)setEstimate(id,Number(e.target.value));};
 });
}
async function setPriority(ticket,priority){const {error}=await db.rpc("set_kitchen_ticket_priority",{p_restaurant_id:restaurantId,p_ticket_id:ticket,p_priority:priority});if(error){message(error.message);return;}message(priority<=2?"Rush priority saved.":"Ticket priority updated.");refresh();}
async function setEstimate(ticket,minutes){const {data,error}=await db.rpc("set_kitchen_ticket_estimate",{p_restaurant_id:restaurantId,p_ticket_id:ticket,p_minutes:minutes});if(error){message(error.message);return;}const card=root.querySelector('[data-ticket="'+CSS.escape(ticket)+'"] [data-ki-ticket-meta]');if(card)card.textContent="Estimated ready: "+new Date(data).toLocaleTimeString("en-IN",{hour:"2-digit",minute:"2-digit"});message("Estimated completion time saved; waiter and billing can see the shared order state.");refresh();}
async function refresh(){
 if(!db||!restaurantId)return;
 const now=new Date().toISOString();
 const [tickets,performance,ingredients]=await Promise.all([
  db.from("kitchen_tickets").select("id,status,priority,received_at,estimated_ready_at,restaurant_orders!inner(id,order_number,restaurant_order_items(id,menu_item_id,status))").eq("restaurant_id",restaurantId).in("status",["new","accepted","preparing"]),
  db.from("kitchen_performance_daily").select("avg_prep_seconds,items_completed").eq("restaurant_id",restaurantId).order("report_date",{ascending:false}).limit(7),
  db.from("inventory_ingredient_status").select("name,stock_quantity_milli,low_stock_threshold_milli,is_low_stock").eq("restaurant_id",restaurantId).eq("is_low_stock",true).limit(12)
 ]);
 if(tickets.error){panel.querySelector("[data-ki-report]").textContent=tickets.error.message;return;}
 const rows=tickets.data||[],rush=rows.filter(t=>t.priority<=2),delayed=rows.filter(t=>t.estimated_ready_at&&new Date(t.estimated_ready_at)<new Date(now));
 const p=(performance.data||[]).filter(x=>x.avg_prep_seconds!==null),avg=p.length?Math.round(p.reduce((s,x)=>s+Number(x.avg_prep_seconds),0)/p.length):null;
 panel.querySelector("[data-ki-metrics]").innerHTML=[[rows.length,"Active tickets"],[rush.length,"Rush orders"],[delayed.length,"Delayed orders"],[avg===null?"—":Math.floor(avg/60)+"m "+(avg%60)+"s","Avg. prep time"]].map(x=>'<article><b>'+esc(x[0])+'</b><span>'+esc(x[1])+'</span></article>').join("");
 const warnings=panel.querySelector("[data-ki-warnings]");warnings.hidden=!delayed.length&&!ingredients.data?.length;
 warnings.textContent=[delayed.length?delayed.length+" order(s) are past their estimated completion time.": "",ingredients.data?.length?ingredients.data.length+" ingredient(s) are at or below configured low-stock thresholds.":""].filter(Boolean).join(" ");
 panel.querySelector("[data-ki-report]").textContent=avg===null?"Preparation analytics will appear after kitchen staff start and complete items.":"Recent daily average preparation time: "+Math.floor(avg/60)+"m "+(avg%60)+"s · "+p.reduce((s,x)=>s+Number(x.items_completed||0),0)+" completed item events across the latest 7 reporting days.";
 addTicketControls();
}
function init(){if(!db||!root.dataset.restaurantId)return;restaurantId=root.dataset.restaurantId;panel.querySelector("[data-ki-refresh]").onclick=refresh;refresh();if(queue){observer=new MutationObserver(addTicketControls);observer.observe(queue,{childList:true,subtree:true});}window.addEventListener("funtastik:workspace-refresh",refresh);}
document.addEventListener("funtastik:workspace-ready",init,{once:true});if(root.dataset.restaurantId)init();
})();