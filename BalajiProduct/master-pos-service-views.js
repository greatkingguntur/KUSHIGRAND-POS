(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=v=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((Number(v)||0)/100);
function init(){
 const host=root.querySelector(".master-operations-grid");if(!host||host.querySelector("[data-service-views]"))return;
 const panel=document.createElement("article");panel.className="card service-views";panel.dataset.serviceViews="";
 panel.innerHTML='<h2>Table management & order history</h2><div class="service-tabs"><button data-tab="tables" class="active">Table management</button><button data-tab="orders">Order history</button></div><section data-tables><div class="service-stats" data-table-stats></div><label>Floor / section<select data-section><option value="">All floors</option></select></label><div class="service-table-grid" data-table-grid></div></section><section data-orders hidden><div class="service-stats" data-order-stats></div><div class="service-tabs"><button data-filter="all" class="active">All Orders</button><button data-filter="running">Running</button><button data-filter="tables">Tables</button></div><div class="service-filters"><label>Show orders<select data-status><option value="all">All orders</option><option value="submitted">Submitted</option><option value="preparing">Preparing</option><option value="ready">Ready</option><option value="served">Served</option><option value="completed">Completed</option><option value="cancelled">Cancelled</option></select></label><label>Dates<input type="date" data-date></label></div><div data-order-list></div></section><button type="button" data-refresh>Refresh</button><p data-message role="status" aria-live="polite"></p>';
 host.after(panel);
 const layoutStyle=document.createElement("style");layoutStyle.dataset.masterServiceLayout="";layoutStyle.textContent=".service-payment-dialog{width:min(440px,calc(100vw - 28px));border:1px solid #cbd8e8!important;border-radius:14px!important;background:#ffffff!important;color:#26364c!important;padding:20px!important;box-shadow:0 20px 60px #0005!important;max-height:calc(100dvh - 32px);overflow:auto}.service-payment-dialog::backdrop{background:rgba(15,23,42,.58)!important}.service-payment-dialog form{display:grid;gap:12px;color:#26364c!important}.service-payment-dialog h3,.service-payment-dialog p,.service-payment-dialog strong{color:#26364c!important}.service-payment-dialog label{display:grid;gap:6px;color:#42536b!important;font-weight:700}.service-payment-dialog input,.service-payment-dialog select{width:100%;padding:10px;border:1px solid #cbd5e1!important;border-radius:8px;background:#ffffff!important;color:#1e293b!important;color-scheme:light}.service-payment-dialog input::placeholder{color:#64748b!important}.service-payment-actions{display:flex;justify-content:flex-end;gap:8px}.service-payment-actions button{background:#edf3fc!important;color:#26364c!important;border:1px solid #cbd8e8!important}.service-payment-actions button[type=submit]{background:#3977d5!important;color:#ffffff!important;border-color:#3977d5!important}.service-payment-dialog [data-payment-error]{color:#b42318!important}.balance-due{color:#b42318!important}.service-order button{margin-top:8px;padding:8px 12px;border-radius:8px;background:#f4bd55;color:#172033;font-weight:700}.android-catalog-card{padding:14px!important;min-height:0!important}.android-catalog-card h2{font-size:1.05rem;margin:0 0 6px}.android-catalog-card p{font-size:.84rem;line-height:1.35;margin:5px 0}.android-catalog-card button{padding:8px 12px!important;font-size:.85rem}.master-menu-items-scroll{max-height:430px;overflow-y:auto;overscroll-behavior:contain;padding-right:5px;scrollbar-gutter:stable}.master-menu-items-scroll .master-row{min-height:42px}.service-views{width:100%;margin-top:18px}.service-views [data-order-list]{max-height:520px;overflow-y:auto;overscroll-behavior:contain;padding-right:5px}";document.head.append(layoutStyle);
 const $=s=>panel.querySelector(s),say=(s,bad=false)=>{const e=$("[data-message]");e.textContent=s;e.dataset.error=bad?"true":"false";};
 let tables=[],orders=[],filter="all";
 async function load(){
  const rid=root.dataset.restaurantId;if(!db||!rid){say("An active restaurant membership is required to view operational records.");return;}
  say("Loading operational records…");
  const [t,o]=await Promise.all([
   db.from("dining_tables").select("id,name,section,capacity,status,sort_order").eq("restaurant_id",rid).neq("status","inactive").order("section").order("sort_order"),
   db.from("restaurant_orders").select("id,order_number,status,table_id,total_paise,paid_paise,payment_status,created_at,source,customer_name,dining_tables(name)").eq("restaurant_id",rid).order("created_at",{ascending:false}).limit(250)
  ]);
  if(t.error)throw t.error;if(o.error)throw o.error;tables=t.data||[];orders=o.data||[];
  const sections=[...new Set(tables.map(x=>x.section||"Main"))];$("[data-section]").innerHTML='<option value="">All floors</option>'+sections.map(x=>'<option>'+esc(x)+'</option>').join("");
  renderTables();renderOrders();say("Tables and order history are up to date.");
 }
 function renderTables(){
  const counts=[["Available",tables.filter(x=>x.status==="available").length],["Occupied",tables.filter(x=>x.status==="occupied").length],["Reserved",tables.filter(x=>x.status==="reserved").length],["Total",tables.length]];
  $("[data-table-stats]").innerHTML=counts.map(x=>'<div class="service-stat"><b>'+x[1]+'</b><span>'+x[0]+'</span></div>').join("");
  const section=$("[data-section]").value,rows=tables.filter(x=>!section||x.section===section);
  $("[data-table-grid]").innerHTML=rows.map(t=>'<article class="service-table '+esc(t.status)+'"><span>'+esc(t.status)+'</span><h3>'+esc(t.name)+'</h3><p>'+t.capacity+' seats · '+esc(t.section||"Main")+'</p><button data-open-table="'+t.id+'">'+(t.status==="available"?"Take order":"Open table")+'</button></article>').join("")||'<p>No tables configured.</p>';
  $("[data-table-grid]").querySelectorAll("[data-open-table]").forEach(b=>b.onclick=()=>location.href="waiter-pos.html?table_id="+encodeURIComponent(b.dataset.openTable));
 }
 async function collectBalance(order){
  if(!order)return;
  const paid=Number(order.paid_paise||0),balance=Math.max(0,Number(order.total_paise||0)-paid);if(!balance)return;
  const dialog=document.createElement("dialog");dialog.className="service-payment-dialog";
  dialog.innerHTML='<form method="dialog" data-payment-form><h3>Collect payment · Order #'+esc(order.order_number)+'</h3><p>Outstanding balance: <strong>'+money(balance)+'</strong></p><label>Payment method<select name="method" required><option value="cash">Cash</option><option value="upi">UPI</option><option value="card">Card</option><option value="other">Other</option></select></label><label>Amount received (₹)<input name="amount" type="number" min="0.01" max="'+(balance/100).toFixed(2)+'" step="0.01" value="'+(balance/100).toFixed(2)+'" required></label><label>Reference (optional)<input name="reference" maxlength="120"></label><div class="service-payment-actions"><button type="button" data-cancel>Cancel</button><button type="submit">Record payment</button></div><p data-payment-error role="alert"></p></form>';
  document.body.append(dialog);dialog.showModal();
  dialog.querySelector("[data-cancel]").onclick=()=>dialog.close();
  dialog.querySelector("form").onsubmit=async event=>{event.preventDefault();const form=new FormData(event.currentTarget),raw=String(form.get("amount")||"").trim();if(!/^\d+(?:\.\d{1,2})?$/.test(raw)){dialog.querySelector("[data-payment-error]").textContent="Enter a valid amount.";return;}const amount=Math.round(Number(raw)*100);if(!Number.isSafeInteger(amount)||amount<=0||amount>balance){dialog.querySelector("[data-payment-error]").textContent="Amount must be within the outstanding balance.";return;}const submit=dialog.querySelector('[type="submit"]');submit.disabled=true;try{const rid=root.dataset.restaurantId;const {error}=await db.rpc("record_order_payment",{p_restaurant_id:rid,p_order_id:order.id,p_amount_paise:amount,p_method:form.get("method"),p_reference:String(form.get("reference")||""),p_idempotency_key:"web-order-payment-"+crypto.randomUUID()});if(error)throw error;dialog.close();await load();say("Payment recorded successfully.");}catch(error){dialog.querySelector("[data-payment-error]").textContent=error.message||"Could not record payment.";submit.disabled=false;}};
  dialog.addEventListener("close",()=>dialog.remove(),{once:true});
 }
 function renderOrders(){
  const active=["submitted","accepted","preparing","ready","served"],date=$("[data-date]").value,status=$("[data-status]").value;
  const counts=[["All orders",orders.length],["Running",orders.filter(x=>active.includes(x.status)).length],["Pending",orders.filter(x=>["submitted","accepted","preparing"].includes(x.status)).length]];
  $("[data-order-stats]").innerHTML=counts.map(x=>'<div class="service-stat"><b>'+x[1]+'</b><span>'+x[0]+'</span></div>').join("");
  const rows=orders.filter(x=>(filter!=="running"||active.includes(x.status))&&(filter!=="tables"||x.table_id)&&(status==="all"||x.status===status)&&(!date||x.created_at.slice(0,10)===date));
  $("[data-order-list]").innerHTML=rows.map(x=>{const paid=Number(x.paid_paise||0),balance=Math.max(0,Number(x.total_paise||0)-paid);return '<article class="service-order"><div><b>Order #'+x.order_number+'</b><p>'+esc(x.dining_tables?.name||(x.source==="room_service"?(String(x.customer_name||"").match(/Room\\s+([^·]+)/i)?.[1]?.trim()?"Room "+String(x.customer_name||"").match(/Room\\s+([^·]+)/i)[1].trim():"Room Service"):"Takeaway"))+' · '+new Date(x.created_at).toLocaleString("en-IN")+'</p><p>Total '+money(x.total_paise)+' · Paid '+money(paid)+' · <strong '+(balance?'class="balance-due"':'')+'>Balance '+money(balance)+'</strong></p><p>Payment: '+esc(x.payment_status||"unpaid").replaceAll("_"," ").toUpperCase()+'</p></div><div><b>'+money(x.total_paise)+'</b><p>'+esc(x.status)+'</p>'+(balance>0&&!["cancelled","voided"].includes(x.status)?'<button type="button" data-collect-order="'+x.id+'">Collect balance</button>':'')+'</div></article>';}).join("")||'<p class="service-empty">No orders found for this filter.</p>';
  $("[data-order-list]").querySelectorAll("[data-collect-order]").forEach(button=>button.onclick=()=>collectBalance(rows.find(x=>x.id===button.dataset.collectOrder)));
  panel.querySelectorAll("[data-filter]").forEach(b=>b.classList.toggle("active",b.dataset.filter===filter));
 }
 panel.querySelectorAll("[data-tab]").forEach(b=>b.onclick=()=>{const isOrders=b.dataset.tab==="orders";$("[data-tables]").hidden=isOrders;$("[data-orders]").hidden=!isOrders;panel.querySelectorAll("[data-tab]").forEach(x=>x.classList.toggle("active",x===b));});
 panel.querySelectorAll("[data-filter]").forEach(b=>b.onclick=()=>{filter=b.dataset.filter;renderOrders();});
 $("[data-section]").onchange=renderTables;$("[data-status]").onchange=renderOrders;$("[data-date]").onchange=renderOrders;
 $("[data-refresh]").onclick=()=>load().catch(e=>say(e.message,true));
 window.addEventListener("funtastik:workspace-refresh",()=>load().catch(e=>say(e.message,true)));
 load().catch(e=>say(e.message||"Could not load operational records.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();