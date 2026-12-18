(()=>{"use strict";
const root=document.querySelector("[data-pr5-crm]"),workspace=document.querySelector('[data-pos-workspace="master"]');
if(!root||!workspace)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let restaurantId="",role="",customers=[];
const money=v=>"₹"+(Number(v||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});
function say(msg,bad=false){const n=$("[data-crm-message]");if(!n)return;n.textContent=msg;n.hidden=!msg;n.dataset.error=bad?"true":"false";}
function manager(){return ["owner","manager"].includes(role);}
function staff(){return ["owner","manager","cashier"].includes(role);}
function customerOptions(selected=""){return '<option value="">Select customer</option>'+customers.map(c=>'<option value="'+c.id+'" '+(c.id===selected?"selected":"")+'>'+esc(c.full_name)+" · "+esc(c.phone)+'</option>').join("");}
function tabs(){
 root.querySelectorAll("[data-crm-tab]").forEach(b=>b.addEventListener("click",()=>{root.querySelectorAll("[data-crm-tab]").forEach(x=>x.setAttribute("aria-pressed",String(x===b)));root.querySelectorAll("[data-crm-panel]").forEach(p=>p.hidden=p.dataset.crmPanel!==b.dataset.crmTab);}));
}
async function loadCustomers(){
 const {data,error}=await client.from("billing_customers").select("id,full_name,phone,email,birthday,anniversary,notes,preferences,marketing_consent,loyalty_points,wallet_balance_paise,lifetime_value_paise,last_visit_at,loyalty_tier_id,is_active,data_access_restricted").eq("restaurant_id",restaurantId).eq("is_active",true).order("full_name").limit(1000);
 if(error)throw error;customers=data||[];
 const rows=customers.map(c=>'<tr><td><button type="button" class="crm-link" data-customer="'+c.id+'">'+esc(c.full_name)+'</button></td><td>'+esc(c.phone)+'</td><td>'+esc(c.email||"—")+'</td><td>'+Number(c.loyalty_points||0).toLocaleString("en-IN")+'</td><td>'+money(c.wallet_balance_paise)+'</td><td>'+money(c.lifetime_value_paise)+'</td><td>'+ (c.marketing_consent?"Opted in":"Not opted in")+'</td></tr>').join("");
 $("[data-crm-customer-list]").innerHTML=rows||'<tr><td colspan="7">No customer profiles yet.</td></tr>';
 ["[name=customer_id]","[name=history_customer]","[name=wallet_customer]","[name=points_customer]","[name=consent_customer]","[name=feedback_customer]","[name=note_customer]"].forEach(s=>{const el=$(s);if(el)el.innerHTML=customerOptions(el.value);});
 $("[data-crm-total]").textContent=String(customers.length);
 $("[data-crm-loyalty]").textContent=String(customers.reduce((n,c)=>n+Number(c.loyalty_points||0),0));
 $("[data-crm-wallet]").textContent=money(customers.reduce((n,c)=>n+Number(c.wallet_balance_paise||0),0));
 $("[data-crm-clv]").textContent=money(customers.reduce((n,c)=>n+Number(c.lifetime_value_paise||0),0));
}
async function loadCustomerDetails(id){
 const c=customers.find(x=>x.id===id);if(!c)return;
 $("[data-crm-selected]").textContent=c.full_name+" · "+c.phone;
 $("[name=history_customer]").value=id;
 const [history,ledger,wallet,loyalty,notes,consents]=await Promise.all([
  client.from("billing_customer_purchase_history_v").select("*").eq("restaurant_id",restaurantId).eq("customer_id",id).order("created_at",{ascending:false}).limit(100),
  client.from("billing_customer_ledger").select("entry_type,amount_paise,reference,description,created_at").eq("restaurant_id",restaurantId).eq("customer_id",id).order("created_at",{ascending:false}).limit(50),
  client.from("billing_customer_wallet_transactions").select("transaction_type,amount_paise,reference,created_at").eq("restaurant_id",restaurantId).eq("customer_id",id).order("created_at",{ascending:false}).limit(50),
  client.from("billing_loyalty_transactions").select("transaction_type,points,reference,created_at").eq("restaurant_id",restaurantId).eq("customer_id",id).order("created_at",{ascending:false}).limit(50),
  client.from("billing_customer_notes").select("note,visibility,created_at").eq("restaurant_id",restaurantId).eq("customer_id",id).order("created_at",{ascending:false}).limit(50),
  client.from("billing_customer_consent_audit").select("consent_type,granted,source,recorded_at").eq("restaurant_id",restaurantId).eq("customer_id",id).order("recorded_at",{ascending:false}).limit(30)
 ]);
 for(const r of [history,ledger,wallet,loyalty,notes,consents])if(r.error)throw r.error;
 const table=(headers,rows)=>'<div class="table-scroll"><table><thead><tr>'+headers.map(h=>"<th>"+h+"</th>").join("")+'</tr></thead><tbody>'+ (rows||[]).join("")+'</tbody></table></div>';
 $("[data-crm-history]").innerHTML=table(["Date","Order","Status","Total","Captured"],(history.data||[]).map(x=>'<tr><td>'+new Date(x.created_at).toLocaleString("en-IN")+'</td><td>'+esc(x.order_id.slice(0,8))+'</td><td>'+esc(x.status)+'</td><td>'+money(x.total_paise)+'</td><td>'+money(x.captured_paise)+'</td></tr>'));
 $("[data-crm-ledger]").innerHTML=table(["Date","Type","Amount","Reference","Description"],(ledger.data||[]).map(x=>'<tr><td>'+new Date(x.created_at).toLocaleString("en-IN")+'</td><td>'+esc(x.entry_type)+'</td><td>'+money(x.amount_paise)+'</td><td>'+esc(x.reference)+'</td><td>'+esc(x.description)+'</td></tr>'));
 $("[data-crm-wallet-ledger]").innerHTML=table(["Date","Type","Amount","Reference"],(wallet.data||[]).map(x=>'<tr><td>'+new Date(x.created_at).toLocaleString("en-IN")+'</td><td>'+esc(x.transaction_type)+'</td><td>'+money(x.amount_paise)+'</td><td>'+esc(x.reference)+'</td></tr>'));
 $("[data-crm-points-ledger]").innerHTML=table(["Date","Type","Points","Reference"],(loyalty.data||[]).map(x=>'<tr><td>'+new Date(x.created_at).toLocaleString("en-IN")+'</td><td>'+esc(x.transaction_type)+'</td><td>'+Number(x.points).toLocaleString("en-IN")+'</td><td>'+esc(x.reference)+'</td></tr>'));
 $("[data-crm-notes]").innerHTML=(notes.data||[]).map(x=>'<p class="notice">'+esc(x.note)+' <small>· '+esc(x.visibility)+' · '+new Date(x.created_at).toLocaleDateString("en-IN")+'</small></p>').join("")||"No staff notes.";
 $("[data-crm-consent-log]").innerHTML=(consents.data||[]).map(x=>'<p class="notice">'+esc(x.consent_type)+": "+(x.granted?"Granted":"Withdrawn")+" · "+esc(x.source)+" · "+new Date(x.recorded_at).toLocaleString("en-IN")+'</p>').join("")||"No consent history.";
}
async function createCustomer(e){
 e.preventDefault();const f=new FormData(e.currentTarget),name=String(f.get("full_name")||"").trim(),phone=String(f.get("phone")||"").replace(/[\s()-]/g,"");
 if(!name||!/^\+?[0-9]{8,15}$/.test(phone))throw Error("Enter a customer name and a valid 8–15 digit phone number.");
 const user=(await client.auth.getUser()).data.user;
 const row={restaurant_id:restaurantId,full_name:name,phone,email:String(f.get("email")||"").trim()||null,birthday:f.get("birthday")||null,anniversary:f.get("anniversary")||null,notes:String(f.get("notes")||"").trim(),preferences:{dietary:String(f.get("dietary")||"").trim(),favourite_items:String(f.get("favourite_items")||"").trim(),communication:String(f.get("communication")||"").trim()},created_by:user.id};
 const {error}=await client.from("billing_customers").insert(row);if(error)throw error;
 e.currentTarget.reset();say("Customer profile created.");await loadCustomers();
}
async function saveNote(e){
 e.preventDefault();const f=new FormData(e.currentTarget),note=String(f.get("note")||"").trim(),id=f.get("customer_id");if(!id||!note)throw Error("Select a customer and enter a note.");
 const user=(await client.auth.getUser()).data.user;
 const {error}=await client.from("billing_customer_notes").insert({restaurant_id:restaurantId,customer_id:id,note,visibility:f.get("visibility"),created_by:user.id});if(error)throw error;
 e.currentTarget.reset();say("Customer note saved.");await loadCustomerDetails(id);
}
async function wallet(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id"),rupees=Number(f.get("amount")),type=f.get("type"),reference=String(f.get("reference")||"").trim();
 if(!id||!Number.isFinite(rupees)||rupees<=0||!reference)throw Error("Select a customer and enter a positive amount and reference.");
 const {data,error}=await client.rpc("adjust_billing_customer_wallet",{p_restaurant_id:restaurantId,p_customer_id:id,p_amount_paise:Math.round(rupees*100),p_type:type,p_reference:reference});if(error)throw error;
 e.currentTarget.reset();say("Wallet updated. New balance: "+money(data));await loadCustomers();await loadCustomerDetails(id);
}
async function points(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id"),n=Number(f.get("points")),type=f.get("type"),ref=String(f.get("reference")||"").trim();if(!id||!Number.isSafeInteger(n)||n<=0||!ref)throw Error("Select a customer and enter positive points and a reference.");
 const {data,error}=await client.rpc("adjust_billing_customer_loyalty",{p_restaurant_id:restaurantId,p_customer_id:id,p_points:n,p_type:type,p_reference:ref});if(error)throw error;
 e.currentTarget.reset();say("Loyalty balance updated: "+data+" points.");await loadCustomers();await loadCustomerDetails(id);
}
async function consent(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id"),type=f.get("consent_type"),granted=f.get("granted")==="yes",source=String(f.get("source")||"").trim();if(!id||!source)throw Error("Select a customer and record the consent source.");
 const {error}=await client.rpc("record_billing_customer_consent",{p_restaurant_id:restaurantId,p_customer_id:id,p_consent_type:type,p_granted:granted,p_source:source});if(error)throw error;
 say("Consent preference recorded with audit history.");await loadCustomers();await loadCustomerDetails(id);
}
async function coupon(e){
 e.preventDefault();if(!manager())throw Error("Only owners and managers can create coupons.");
 const f=new FormData(e.currentTarget),rupees=v=>Math.round(Number(v||0)*100);
 const {data,error}=await client.rpc("create_billing_coupon",{p_restaurant_id:restaurantId,p_code:String(f.get("code")).trim().toUpperCase(),p_description:String(f.get("description")||""),p_discount_type:f.get("discount_type"),p_discount_value:Number(f.get("discount_value")),p_min_order_paise:rupees(f.get("minimum")),p_max_discount_paise:f.get("maximum")?rupees(f.get("maximum")):null,p_starts_at:new Date(f.get("starts_at")||Date.now()).toISOString(),p_ends_at:f.get("ends_at")?new Date(f.get("ends_at")).toISOString():null,p_usage_limit:f.get("usage_limit")?Number(f.get("usage_limit")):null});if(error)throw error;
 e.currentTarget.reset();say("Coupon created: "+data);await loadCoupons();
}
async function loadTiers(){
 const {data,error}=await client.from("billing_loyalty_tiers").select("id,name,min_lifetime_spend_paise,points_multiplier").eq("restaurant_id",restaurantId).eq("is_active",true).order("min_lifetime_spend_paise");if(error)throw error;
 const opts='<option value="">No tier</option>'+(data||[]).map(t=>'<option value="'+t.id+'">'+esc(t.name)+' · '+money(t.min_lifetime_spend_paise)+' · '+t.points_multiplier+'×</option>').join("");
 root.querySelectorAll("[name=tier_id]").forEach(x=>x.innerHTML=opts);
}
async function updatePreferences(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id"),c=customers.find(x=>x.id===id);if(!id||!c)throw Error("Select a customer.");
 const preferences={...(c.preferences||{}),dietary:String(f.get("dietary")||"").trim(),favourite_items:String(f.get("favourite_items")||"").trim(),communication:String(f.get("communication")||"").trim()};
 const {error}=await client.from("billing_customers").update({preferences,birthday:f.get("birthday")||null,anniversary:f.get("anniversary")||null}).eq("restaurant_id",restaurantId).eq("id",id);if(error)throw error;
 say("Customer preferences updated.");await loadCustomers();await loadCustomerDetails(id);
}
async function assignTier(e){
 e.preventDefault();if(!manager())throw Error("Only owners and managers can assign tiers.");
 const f=new FormData(e.currentTarget),id=f.get("customer_id"),tier=f.get("tier_id")||null;if(!id)throw Error("Select a customer.");
 const {error}=await client.rpc("assign_billing_customer_tier",{p_restaurant_id:restaurantId,p_customer_id:id,p_tier_id:tier});if(error)throw error;
 say("Customer loyalty tier updated.");await loadCustomers();await loadTiers();await loadCustomerDetails(id);
}
async function restrictCustomer(e){
 e.preventDefault();if(!manager())throw Error("Only owners and managers can restrict customer records.");
 const f=new FormData(e.currentTarget),id=f.get("customer_id"),reason=String(f.get("reason")||"").trim();if(!id)throw Error("Select a customer.");
 const {error}=await client.rpc("set_billing_customer_access_restriction",{p_restaurant_id:restaurantId,p_customer_id:id,p_restricted:f.get("restricted")==="yes",p_reason:reason});if(error)throw error;
 say("Customer data access setting updated and audited.");await loadCustomers();await loadCustomerDetails(id);
}
async function redeemCoupon(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id"),code=String(f.get("code")||"").trim(),order=String(f.get("order_id")||"").trim(),subtotal=Number(f.get("subtotal"));
 if(!id||!code||!order||!Number.isFinite(subtotal)||subtotal<=0)throw Error("Enter customer, coupon, order UUID and order subtotal.");
 const {data,error}=await client.rpc("redeem_billing_coupon",{p_restaurant_id:restaurantId,p_coupon_code:code,p_customer_id:id,p_order_id:order,p_order_subtotal_paise:Math.round(subtotal*100)});if(error)throw error;
 e.currentTarget.reset();say("Coupon redemption recorded. Discount: "+money(data));
}
async function loadCoupons(){
 const {data,error}=await client.from("billing_coupons").select("id,code,description,discount_type,discount_value,usage_count,usage_limit,is_active,starts_at,ends_at").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(100);if(error)throw error;
 $("[data-crm-coupons]").innerHTML=(data||[]).map(x=>'<tr><td>'+esc(x.code)+'</td><td>'+esc(x.description)+'</td><td>'+esc(x.discount_type==="percent"?x.discount_value+"%":money(x.discount_value))+'</td><td>'+x.usage_count+'/'+(x.usage_limit??"∞")+'</td><td>'+ (x.is_active?"Active":"Disabled")+'</td><td>'+new Date(x.starts_at).toLocaleDateString("en-IN")+'</td></tr>').join("")||'<tr><td colspan="6">No coupons created.</td></tr>';
}
async function campaign(e){
 e.preventDefault();if(!manager())throw Error("Only owners and managers can manage campaigns.");
 const f=new FormData(e.currentTarget),name=String(f.get("name")||"").trim();if(!name)throw Error("Campaign name is required.");
 const user=(await client.auth.getUser()).data.user;
 const {data,error}=await client.from("billing_crm_campaigns").insert({restaurant_id:restaurantId,name,campaign_type:f.get("campaign_type"),message:String(f.get("message")||"").trim(),audience_rule:{segment:f.get("segment"),requires_marketing_consent:true},scheduled_at:f.get("scheduled_at")?new Date(f.get("scheduled_at")).toISOString():null,status:f.get("scheduled_at")?"scheduled":"draft",created_by:user.id}).select("id").single();if(error)throw error;
 const segment=f.get("segment");let targets=customers.filter(c=>c.marketing_consent&&!c.data_access_restricted);
 if(segment==="birthday")targets=targets.filter(c=>c.birthday&&c.birthday.slice(5)===new Date().toISOString().slice(5));
 else if(segment==="anniversary")targets=targets.filter(c=>c.anniversary&&c.anniversary.slice(5)===new Date().toISOString().slice(5));
 else if(segment==="loyalty")targets=targets.filter(c=>Number(c.loyalty_points)>0);
 else if(segment==="winback")targets=targets.filter(c=>!c.last_visit_at||Date.now()-new Date(c.last_visit_at).getTime()>30*86400000);
 if(targets.length){const rows=targets.map(c=>({restaurant_id:restaurantId,campaign_id:data.id,customer_id:c.id}));const {error:re}=await client.from("billing_crm_campaign_recipients").insert(rows);if(re)throw re;}
 e.currentTarget.reset();say("Campaign draft saved with "+targets.length+" consented, eligible recipients. Sending requires a configured messaging provider.");await loadCampaigns();
}
async function loadCampaigns(){
 const {data,error}=await client.from("billing_crm_campaigns").select("id,name,campaign_type,status,scheduled_at,created_at").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(100);if(error)throw error;
 $("[data-crm-campaigns]").innerHTML=(data||[]).map(x=>'<tr><td>'+esc(x.name)+'</td><td>'+esc(x.campaign_type)+'</td><td>'+esc(x.status)+'</td><td>'+(x.scheduled_at?new Date(x.scheduled_at).toLocaleString("en-IN"):"Not scheduled")+'</td></tr>').join("")||'<tr><td colspan="4">No campaigns yet.</td></tr>';
}
async function feedback(e){
 e.preventDefault();const f=new FormData(e.currentTarget),id=f.get("customer_id")||null,rating=Number(f.get("rating")),comment=String(f.get("feedback")||"");
 const {error}=await client.rpc("create_billing_customer_feedback",{p_restaurant_id:restaurantId,p_customer_id:id,p_order_id:null,p_rating:rating,p_feedback:comment,p_source:"pos"});if(error)throw error;
 e.currentTarget.reset();say("Customer feedback saved.");await loadFeedback();
}
async function loadFeedback(){
 const {data,error}=await client.from("billing_customer_feedback").select("rating,feedback,source,created_at,customer_id").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(100);if(error)throw error;
 const avg=data.length?data.reduce((n,x)=>n+x.rating,0)/data.length:0;$("[data-crm-rating]").textContent=avg?avg.toFixed(1)+" / 5":"No ratings";
 $("[data-crm-feedback]").innerHTML=data.map(x=>'<tr><td>'+new Date(x.created_at).toLocaleDateString("en-IN")+'</td><td>'+esc(customers.find(c=>c.id===x.customer_id)?.full_name||"Guest")+'</td><td>'+x.rating+'/5</td><td>'+esc(x.feedback)+'</td><td>'+esc(x.source)+'</td></tr>').join("")||'<tr><td colspan="5">No feedback recorded.</td></tr>';
}
async function segment(){
 const kind=$("[name=segment_filter]").value;let rows=customers;
 if(kind==="loyalty")rows=rows.filter(c=>Number(c.loyalty_points)>0);
 if(kind==="high_value")rows=rows.filter(c=>Number(c.lifetime_value_paise)>=500000);
 if(kind==="inactive")rows=rows.filter(c=>!c.last_visit_at||Date.now()-new Date(c.last_visit_at).getTime()>30*86400000);
 if(kind==="birthday")rows=rows.filter(c=>c.birthday&&c.birthday.slice(5)===new Date().toISOString().slice(5));
 if(kind==="anniversary")rows=rows.filter(c=>c.anniversary&&c.anniversary.slice(5)===new Date().toISOString().slice(5));
 $("[data-crm-segment-count]").textContent=rows.length+" customers";
 $("[data-crm-segment-list]").innerHTML=rows.map(c=>'<tr><td>'+esc(c.full_name)+'</td><td>'+esc(c.phone)+'</td><td>'+money(c.lifetime_value_paise)+'</td><td>'+Number(c.loyalty_points||0)+'</td><td>'+(c.last_visit_at?new Date(c.last_visit_at).toLocaleDateString("en-IN"):"Never")+'</td></tr>').join("")||'<tr><td colspan="5">No customers match this segment.</td></tr>';
}
function bind(form,fn){$(form)?.addEventListener("submit",async e=>{try{await fn(e);}catch(err){say(err.message||"CRM operation failed.",true);}});}
async function ready(){
 if(!client){say("Supabase client is unavailable.",true);return;}
 restaurantId=workspace.dataset.restaurantId||"";role=workspace.dataset.membershipRole||"";
 if(!restaurantId||!staff()){say("An active restaurant membership with CRM access is required.",true);return;}
 if(!manager())root.querySelectorAll("[data-crm-manager]").forEach(x=>x.hidden=true);
 try{await loadCustomers();await Promise.all([loadCoupons(),loadCampaigns(),loadFeedback(),loadTiers()]);await segment();say("");}
 catch(e){say(e.message||"Could not load customer CRM.",true);}
}
root.innerHTML=`<style>
#pr5-customer-crm .crm-tabs{display:flex;gap:7px;flex-wrap:wrap;margin:12px 0}
#pr5-customer-crm .crm-tabs button{background:#e9e2ff;color:#292044;border:1px solid #c9b9f4}
#pr5-customer-crm .crm-tabs button[aria-pressed=true]{background:#cdbcf8}
#pr5-customer-crm .crm-panel{background:#f7f4ff;color:#28213a;border:1px solid #ded4f6;border-radius:12px;padding:14px;margin:12px 0}
#pr5-customer-crm .crm-panel .muted,#pr5-customer-crm .crm-panel small{color:#655b78}
#pr5-customer-crm input,#pr5-customer-crm select,#pr5-customer-crm textarea{background:#fff;color:#27213a;border:1px solid #d7cdec}
#pr5-customer-crm table{width:100%;border-collapse:collapse}#pr5-customer-crm th,#pr5-customer-crm td{padding:8px;border-bottom:1px solid #ded4f6;text-align:left;font-size:13px}
#pr5-customer-crm .table-scroll{overflow:auto;max-height:360px}
#pr5-customer-crm .crm-link{background:transparent;color:#5136a5;padding:2px;text-decoration:underline}
#pr5-customer-crm .crm-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px}
#pr5-customer-crm .crm-stat{background:#eee8ff;border:1px solid #d9cef7;border-radius:10px;padding:12px;color:#342950}
#pr5-customer-crm .crm-stat strong{display:block;font-size:21px}
#pr5-customer-crm [data-crm-panel][hidden]{display:none}
</style>
<p class="notice" data-crm-message role="status" aria-live="polite">Connecting to customer records…</p>
<div class="crm-grid"><div class="crm-stat">Customers<strong data-crm-total>—</strong></div><div class="crm-stat">Outstanding loyalty points<strong data-crm-loyalty>—</strong></div><div class="crm-stat">Wallet balances<strong data-crm-wallet>—</strong></div><div class="crm-stat">Recorded lifetime value<strong data-crm-clv>—</strong></div></div>
<div class="crm-tabs"><button type="button" data-crm-tab="profiles" aria-pressed="true">Profiles &amp; history</button><button type="button" data-crm-tab="loyalty" aria-pressed="false">Wallet &amp; loyalty</button><button type="button" data-crm-tab="coupons" aria-pressed="false">Coupons &amp; rewards</button><button type="button" data-crm-tab="campaigns" aria-pressed="false">Campaigns</button><button type="button" data-crm-tab="insights" aria-pressed="false">Segments &amp; feedback</button></div>
<section class="crm-panel" data-crm-panel="profiles"><h3>Customer profiles</h3><div class="crm-grid"><form data-crm-create><h4>New customer</h4><label>Full name *<input name="full_name" maxlength="120" required></label><label>Phone *<input name="phone" type="tel" maxlength="20" required></label><label>Email<input name="email" type="email" maxlength="254"></label><label>Birthday<input name="birthday" type="date"></label><label>Anniversary<input name="anniversary" type="date"></label><label>Dietary preferences<input name="dietary" maxlength="300"></label><label>Favourite items<input name="favourite_items" maxlength="300"></label><label>Communication preference<input name="communication" maxlength="100" placeholder="SMS / WhatsApp / email"></label><label>Staff notes<textarea name="notes" maxlength="1000"></textarea></label><button type="submit">Create customer</button></form><div><h4>Customer directory</h4><p class="muted">Select a name to load their purchase, wallet, loyalty, notes and consent history.</p><div class="table-scroll"><table><thead><tr><th>Name</th><th>Phone</th><th>Email</th><th>Points</th><th>Wallet</th><th>Lifetime value</th><th>Marketing</th></tr></thead><tbody data-crm-customer-list></tbody></table></div></div></div><h4 data-crm-selected>Select a customer</h4><div class="crm-grid"><form data-crm-note><h4>Add staff note</h4><label>Customer<select name="customer_id" required></select></label><label>Note<textarea name="note" maxlength="2000" required></textarea></label><label>Visibility<select name="visibility"><option value="staff">Staff</option><option value="manager">Manager only</option></select></label><button type="submit">Save note</button></form><form data-crm-consent><h4>Consent management</h4><label>Customer<select name="customer_id" required></select></label><label>Consent type<select name="consent_type"><option value="marketing">Marketing</option><option value="profiling">Profiling</option><option value="data_processing">Data processing</option></select></label><label>Decision<select name="granted"><option value="yes">Granted</option><option value="no">Withdrawn</option></select></label><label>Source / evidence reference<input name="source" maxlength="80" required placeholder="In-store verbal / web form / reference"></label><button type="submit">Record consent</button></form></div><h4>Purchase history</h4><label>Customer<select name="history_customer"><option value="">Select customer</option></select></label><div class="table-scroll" data-crm-history>No customer selected.</div><form data-crm-preferences><h4>Edit customer preferences</h4><label>Customer<select name="customer_id" required></select></label><div class="crm-grid"><label>Dietary preferences<input name="dietary" maxlength="300"></label><label>Favourite items<input name="favourite_items" maxlength="300"></label><label>Communication preference<input name="communication" maxlength="100"></label><label>Birthday<input name="birthday" type="date"></label><label>Anniversary<input name="anniversary" type="date"></label></div><button type="submit">Save preferences</button></form><h4>Customer notes</h4><div data-crm-notes>No customer selected.</div><form data-crm-restrict data-crm-manager><h4>Customer data access restriction</h4><label>Customer<select name="customer_id" required></select></label><label>Access<select name="restricted"><option value="yes">Restrict cashier access</option><option value="no">Allow cashier access</option></select></label><label>Reason<input name="reason" maxlength="500"></label><button type="submit">Save access control</button></form><h4>Consent audit</h4><div data-crm-consent-log>No customer selected.</div><h4>Customer credit ledger</h4><div class="table-scroll" data-crm-ledger>No customer selected.</div></section>
<section class="crm-panel" data-crm-panel="loyalty" hidden><h3>Customer wallet &amp; loyalty</h3><div class="crm-grid"><form data-crm-wallet><h4>Wallet transaction</h4><label>Customer<select name="customer_id" required></select></label><label>Action<select name="type"><option value="top_up">Top up</option><option value="payment">Use wallet</option><option value="refund">Refund credit</option><option value="adjustment">Adjustment (debit)</option></select></label><label>Amount (₹)<input name="amount" type="number" min=".01" step=".01" required></label><label>Reference<input name="reference" maxlength="160" required></label><button type="submit">Post wallet transaction</button></form><form data-crm-points><h4>Manual points adjustment</h4><label>Customer<select name="customer_id" required></select></label><label>Action<select name="type"><option value="earn">Earn / credit points</option><option value="redeem">Redeem points</option><option value="adjustment">Adjustment / debit</option><option value="expire">Expire points</option></select></label><label>Points<input name="points" type="number" min="1" step="1" required></label><label>Reference<input name="reference" maxlength="160" required></label><button type="submit">Post points transaction</button></form></div><p class="notice">Automatic earning: one point per ₹100 of a completed, customer-linked order. Tier multipliers apply when a customer has an active tier assigned. Order earnings are idempotent.</p><h4>Wallet ledger</h4><div class="table-scroll" data-crm-wallet-ledger>Select a customer from Profiles &amp; history.</div><h4>Loyalty ledger</h4><div class="table-scroll" data-crm-points-ledger>Select a customer from Profiles &amp; history.</div><div data-crm-manager><form data-crm-tier-assign><h4>Assign customer reward tier</h4><div class="crm-grid"><label>Customer<select name="customer_id" required></select></label><label>Tier<select name="tier_id"></select></label></div><button type="submit">Assign tier</button></form><form data-crm-tier><h4>Create reward tier</h4><div class="crm-grid"><label>Tier name<input name="name" maxlength="60" required></label><label>Minimum lifetime spend (₹)<input name="minimum" type="number" min="0" step=".01" value="0"></label><label>Points multiplier<input name="multiplier" type="number" min="1" max="10" step=".1" value="1"></label></div><button type="submit">Create tier</button></form></div></section>
<section class="crm-panel" data-crm-panel="coupons" hidden><h3>Coupon &amp; reward management</h3><form data-crm-coupon data-crm-manager><div class="crm-grid"><label>Coupon code<input name="code" maxlength="32" required></label><label>Description<input name="description" maxlength="500"></label><label>Discount type<select name="discount_type"><option value="percent">Percentage</option><option value="fixed">Fixed ₹</option></select></label><label>Discount value<input name="discount_value" type="number" min="1" required></label><label>Minimum order (₹)<input name="minimum" type="number" min="0" step=".01" value="0"></label><label>Maximum discount (₹)<input name="maximum" type="number" min=".01" step=".01"></label><label>Starts at<input name="starts_at" type="datetime-local"></label><label>Ends at<input name="ends_at" type="datetime-local"></label><label>Usage limit<input name="usage_limit" type="number" min="1"></label></div><button type="submit">Create coupon</button></form><form data-crm-redeem-coupon><h4>Redeem coupon against an order</h4><div class="crm-grid"><label>Customer<select name="customer_id" required></select></label><label>Coupon code<input name="code" maxlength="32" required></label><label>Order UUID<input name="order_id" required></label><label>Order subtotal (₹)<input name="subtotal" type="number" min=".01" step=".01" required></label></div><button type="submit">Validate &amp; redeem</button></form><h4>Active and historical coupons</h4><div class="table-scroll"><table><thead><tr><th>Code</th><th>Description</th><th>Discount</th><th>Usage</th><th>Status</th><th>Starts</th></tr></thead><tbody data-crm-coupons></tbody></table></div></section>
<section class="crm-panel" data-crm-panel="campaigns" hidden><h3>Campaign management</h3><p class="muted">Create consent-aware birthday, anniversary, win-back and loyalty campaign drafts. This records audiences and schedules; message delivery requires a connected, approved messaging provider.</p><form data-crm-campaign data-crm-manager><div class="crm-grid"><label>Campaign name<input name="name" maxlength="120" required></label><label>Type<select name="campaign_type"><option value="birthday">Birthday offer</option><option value="anniversary">Anniversary offer</option><option value="winback">Win-back</option><option value="loyalty">Loyalty</option><option value="custom">Custom</option></select></label><label>Audience segment<select name="segment"><option value="all">All opted-in customers</option><option value="birthday">Birthday today</option><option value="anniversary">Anniversary today</option><option value="winback">No visit in 30 days</option><option value="loyalty">Has loyalty points</option></select></label><label>Schedule<input name="scheduled_at" type="datetime-local"></label><label style="grid-column:1/-1">Message<textarea name="message" maxlength="2000"></textarea></label></div><button type="submit">Save campaign draft</button></form><h4>Campaign history</h4><div class="table-scroll"><table><thead><tr><th>Name</th><th>Type</th><th>Status</th><th>Schedule</th></tr></thead><tbody data-crm-campaigns></tbody></table></div></section>
<section class="crm-panel" data-crm-panel="insights" hidden><h3>Customer segmentation &amp; lifetime value</h3><label>Segment<select name="segment_filter"><option value="all">All customers</option><option value="loyalty">Loyalty members</option><option value="high_value">High value (₹5,000+)</option><option value="inactive">No visit in 30 days</option><option value="birthday">Birthday today</option><option value="anniversary">Anniversary today</option></select></label><p data-crm-segment-count></p><div class="table-scroll"><table><thead><tr><th>Customer</th><th>Phone</th><th>Lifetime spend</th><th>Points</th><th>Last visit</th></tr></thead><tbody data-crm-segment-list></tbody></table></div><h3>Customer feedback &amp; ratings</h3><p>Average rating: <strong data-crm-rating>—</strong></p><form data-crm-feedback><div class="crm-grid"><label>Customer<select name="customer_id"><option value="">Walk-in / guest</option></select></label><label>Rating<select name="rating"><option value="5">5 — Excellent</option><option value="4">4 — Good</option><option value="3">3 — Average</option><option value="2">2 — Poor</option><option value="1">1 — Very poor</option></select></label><label style="grid-column:1/-1">Feedback<textarea name="feedback" maxlength="3000"></textarea></label></div><button type="submit">Save feedback</button></form><div class="table-scroll"><table><thead><tr><th>Date</th><th>Customer</th><th>Rating</th><th>Feedback</th><th>Source</th></tr></thead><tbody data-crm-feedback></tbody></table></div></section>`;
tabs();
bind("[data-crm-create]",createCustomer);bind("[data-crm-note]",saveNote);bind("[data-crm-wallet]",wallet);bind("[data-crm-points]",points);bind("[data-crm-consent]",consent);bind("[data-crm-coupon]",coupon);bind("[data-crm-campaign]",campaign);bind("[data-crm-feedback]",feedback);bind("[data-crm-preferences]",updatePreferences);bind("[data-crm-tier-assign]",assignTier);bind("[data-crm-restrict]",restrictCustomer);bind("[data-crm-redeem-coupon]",redeemCoupon);
root.addEventListener("click",e=>{const b=e.target.closest("[data-customer]");if(b)loadCustomerDetails(b.dataset.customer).catch(err=>say(err.message,true));});
$("[name=history_customer]")?.addEventListener("change",e=>{if(e.target.value)loadCustomerDetails(e.target.value).catch(err=>say(err.message,true));});
$("[name=segment_filter]")?.addEventListener("change",()=>segment().catch(err=>say(err.message,true)));
$("[data-crm-tier]")?.addEventListener("submit",async e=>{e.preventDefault();try{if(!manager())throw Error("Manager access required.");const f=new FormData(e.currentTarget),user=(await client.auth.getUser()).data.user;const {error}=await client.from("billing_loyalty_tiers").insert({restaurant_id:restaurantId,name:String(f.get("name")).trim(),min_lifetime_spend_paise:Math.round(Number(f.get("minimum")||0)*100),points_multiplier:Number(f.get("multiplier")),created_by:user.id});if(error)throw error;e.currentTarget.reset();say("Loyalty tier created.");await loadTiers();}catch(err){say(err.message,true);}});
document.addEventListener("funtastik:workspace-ready",ready,{once:true});
if(workspace.dataset.restaurantId)ready();
})();