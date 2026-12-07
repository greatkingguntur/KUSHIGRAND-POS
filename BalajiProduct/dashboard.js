(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s),money=p=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:0}).format((p||0)/100);
const date=v=>v?new Intl.DateTimeFormat("en-IN",{dateStyle:"medium"}).format(new Date(v)):"—";
const safe=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let data=null,current=null,selectedPlan=null;
function notice(text,kind="error"){const el=$("[data-dashboard-message]");el.textContent=text;el.dataset.kind=kind;el.hidden=!text;}
async function invokeDashboard(){
 const {data:result,error}=await client.functions.invoke("restaurant-dashboard",{body:{}});
 if(error){
  let detail=error.message||"Dashboard service request failed.";
  try{
   const response=error.context;
   if(response&&typeof response.clone==="function"){
    const payload=await response.clone().json();
    if(typeof payload?.error==="string"&&/^[a-z0-9_]{1,80}$/i.test(payload.error))
     detail="Dashboard service error: "+payload.error+(payload.error_code?" (database code: "+String(payload.error_code).slice(0,20)+")":"");
   }
  }catch(_){}
  throw new Error(detail);
 }
 if(result?.error)throw new Error("Dashboard service error: "+String(result.error).slice(0,80));
 return result;
}
async function invoke(body){
 const {data:result,error}=await client.functions.invoke("razorpay-subscriptions",{body});
 if(error){
  let detail=error.message||"Subscription service request failed.";
  try{
   const response=error.context;
   if(response&&typeof response.clone==="function"){
    const payload=await response.clone().json();
    if(typeof payload?.error==="string"&&/^[a-z0-9_]{1,80}$/i.test(payload.error))
     detail="Subscription service error: "+payload.error;
   }
  }catch(_){}
  throw new Error(detail);
 }
 if(result?.error)throw new Error("Subscription service error: "+String(result.error).slice(0,80));
 return result;
}
function showEmpty(){
 $("[data-create-state]").hidden=false;$("[data-workspace]").hidden=true;
 const form=$("[data-create-restaurant-form]");
 if(form&&!form.dataset.bound){
  form.dataset.bound="true";
  form.addEventListener("submit",async event=>{
   event.preventDefault();const button=form.querySelector("button[type=submit]"),status=form.querySelector("[data-create-message]");
   button.disabled=true;button.textContent="Creating restaurant…";status.hidden=true;
   try{
    const values=new FormData(form);
    const {data:restaurantId,error}=await client.rpc("create_restaurant",{p_name:String(values.get("name")||"").trim(),p_timezone:String(values.get("timezone")||"Asia/Kolkata"),p_currency_code:String(values.get("currency_code")||"INR")});
    if(error)throw error;
    if(!restaurantId)throw new Error("Restaurant profile was not created. Please retry.");
    notice("Restaurant created. Your free trial is being activated…","success");
    await load();
    notice("Your restaurant is ready. Your free 3-day trial is active.","success");
   }catch(error){status.textContent=error.message||"Unable to create restaurant. Please try again.";status.dataset.kind="error";status.hidden=false;}
   finally{button.disabled=false;button.textContent="Create restaurant and start free trial";}
  });
 }
}
function showWorkspace(){ $("[data-create-state]").hidden=true;$("[data-workspace]").hidden=false; }
function roleApps(role){
 if(role==="owner"||role==="manager")return [["Master POS","master-pos.html","Manage restaurant, menu, tables and staff"],["Billing POS","billing-pos.html","Orders, checkout, payments and receipts"],["Waiter POS","waiter-pos.html","Tables, service and order progress"],["Kitchen POS","kitchen-pos.html","KOT tickets and preparation status"]];
 if(role==="cashier")return [["Billing POS","billing-pos.html","Orders, checkout, payments and receipts"]];
 if(role==="server")return [["Waiter POS","waiter-pos.html","Tables, service and order progress"]];
 if(role==="kitchen")return [["Kitchen POS","kitchen-pos.html","KOT tickets and preparation status"]];
 return [];
}
function renderRestaurant(id){
 current=data.restaurants.find(x=>x.restaurant_id===id)||data.restaurants[0];if(!current)return;
 const restaurant=current.restaurants,role=current.role,sub=data.subscriptions.find(x=>x.restaurant_id===current.restaurant_id),plan=sub?.subscription_plans;
 const devices=data.devices.filter(x=>x.restaurant_id===current.restaurant_id);
 $("[data-stat-name]").textContent=restaurant.name;$("[data-stat-status]").textContent=restaurant.status;
 $("[data-stat-plan]").textContent=plan?.name||"No active plan";$("[data-stat-period]").textContent=sub?((sub.status==="trialing"?"Trial ends ":"Renews / ends ")+date(sub.trial_ends_at||sub.current_period_ends_at)):"Choose a plan to activate POS";
 $("[data-stat-devices]").textContent=String(devices.length);$("[data-stat-role]").textContent=role[0].toUpperCase()+role.slice(1);
 $("[data-detail-name]").textContent=restaurant.name;$("[data-detail-status]").innerHTML='<span class="status">'+safe(restaurant.status)+'</span>';
 $("[data-detail-currency]").textContent=restaurant.currency_code||"INR";$("[data-detail-timezone]").textContent=restaurant.timezone||"Asia/Kolkata";
 $("[data-detail-id]").textContent=restaurant.id;$("[data-detail-created]").textContent=date(restaurant.created_at);
 $("[data-sub-plan]").textContent=plan?.name||"Not subscribed";$("[data-sub-status]").textContent=sub?.status||"Payment required";
 $("[data-sub-until]").textContent=date(sub?.trial_ends_at||sub?.current_period_ends_at);
 $("[data-sub-limits]").textContent=plan?plan.max_devices+" devices · "+plan.max_staff+" staff":"Select a plan";
 $("[data-sub-description]").textContent=plan?.description||"Choose a subscription below. POS access activates after payment verification.";
 const apps=roleApps(role);$("[data-pos-grid]").innerHTML=apps.map(a=>'<article class="pos-card"><h3>'+a[0]+'</h3><p>'+a[2]+'</p><a href="'+a[1]+'">Open workspace →</a></article>').join("")||'<p class="muted">No POS workspace is assigned to this role.</p>';
 const canManage=role==="owner"||role==="manager";
 $("[data-plan-grid]").innerHTML=data.plans.map(p=>'<article class="plan-card"><h3>'+safe(p.name)+'</h3><p>'+safe(p.description)+'</p><div class="plan-price">'+money(p.monthly_price_paise)+'</div><p>per outlet / month</p><p>'+money(p.annual_price_paise)+' per year · 2 months free</p><ul><li>Up to '+p.max_devices+' devices</li><li>Up to '+p.max_staff+' staff</li><li>'+safe((p.features?.enabled_apps||[]).join(", ").toUpperCase())+'</li></ul>'+(canManage?'<button type="button" data-select-plan="'+p.id+'">'+(plan?.id===p.id?"Current plan":"Choose "+safe(p.name))+'</button>':'')+'</article>').join("");
 const requestedCode=new URLSearchParams(window.location.search).get("plan");
 let savedCode="";try{savedCode=window.localStorage.getItem("funtastik.pendingPlanCode")||"";}catch(_){}
 const preferredCode=/^[a-z0-9_]{2,40}$/.test(requestedCode||"")?requestedCode:savedCode;
 selectedPlan=data.plans.find(p=>p.code===preferredCode)||null;
 root.querySelectorAll("[data-select-plan]").forEach(btn=>btn.addEventListener("click",()=>{selectedPlan=data.plans.find(p=>p.id===btn.dataset.selectPlan);$("[data-checkout-form]").hidden=false;$("[data-checkout-form] [name=plan_id]").value=selectedPlan.id;updateCheckoutPrice();$("[data-checkout-form]").scrollIntoView({behavior:"smooth",block:"center"});}));
 $("[data-checkout-form]").hidden=!canManage||!selectedPlan;
 if(selectedPlan){$("[data-checkout-form] [name=plan_id]").value=selectedPlan.id;updateCheckoutPrice();}
 $("[data-device-list]").innerHTML=devices.length?devices.map(d=>'<div class="device-row"><span><strong>'+safe(d.display_name)+'</strong><br><small class="muted">'+safe(d.app_role)+' · '+safe(d.platform)+'</small></span><span class="status">'+safe(d.status)+'</span></div>').join(""):'<p class="muted">No POS devices registered yet. Register terminals from Master POS.</p>';
 const settingsForm=$("[data-restaurant-settings-form]");
 if(settingsForm){
  settingsForm.elements.name.value=restaurant.name||"";
  settingsForm.elements.timezone.value=restaurant.timezone||"Asia/Kolkata";
  settingsForm.elements.currency_code.value=restaurant.currency_code||"INR";
  const editable=role==="owner"||role==="manager";
  for(const control of settingsForm.elements)control.disabled=!editable;
  if(!settingsForm.dataset.bound){
   settingsForm.dataset.bound="true";
   settingsForm.addEventListener("submit",async event=>{
    event.preventDefault();const button=settingsForm.querySelector("button"),message=settingsForm.querySelector("[data-settings-message]");
    button.disabled=true;message.hidden=true;
    try{
     const values=new FormData(settingsForm);
     const {error}=await client.rpc("update_restaurant_profile",{p_restaurant_id:current.restaurant_id,p_name:String(values.get("name")||"").trim(),p_timezone:String(values.get("timezone")||"Asia/Kolkata"),p_currency_code:String(values.get("currency_code")||"INR")});
     if(error)throw error;
     notice("Restaurant settings saved.","success");await load();
    }catch(error){message.textContent=error.message||"Unable to save restaurant settings.";message.dataset.kind="error";message.hidden=false;}
    finally{button.disabled=!editable;button.textContent="Save restaurant settings";}
   });
  }
 }
}
function updateCheckoutPrice(){if(!selectedPlan)return;const period=$("[name=billing_period]").value;const amount=period==="trial"?selectedPlan.trial_price_paise:period==="annual"?selectedPlan.annual_price_paise:selectedPlan.monthly_price_paise;$("[data-checkout-price]").textContent=money(amount)+(period==="trial"?" for "+selectedPlan.trial_days+" days":" / "+(period==="annual"?"year":"month"));}
async function load(){
 if(!client){notice("Account services are not configured. Please contact support.");return;}
 const {data:s,error}=await client.auth.getSession();if(error||!s.session){window.location.replace("login.html");return;}
 const result=await invokeDashboard();data=result;
 if(!data.restaurants?.length){showEmpty();return;}
 const select=$("[data-restaurant-select]");select.innerHTML=data.restaurants.map(m=>'<option value="'+m.restaurant_id+'">'+safe(m.restaurants.name)+' · '+safe(m.role)+'</option>').join("");select.hidden=data.restaurants.length<2;
 select.addEventListener("change",()=>renderRestaurant(select.value));
 showWorkspace();renderRestaurant(select.value||data.restaurants[0].restaurant_id);
}
$("[name=billing_period]").addEventListener("change",updateCheckoutPrice);
 let checkoutInProgress=false;
 let verificationPending=false;
 let paymentRetryButton=null;
function resetCheckoutButton(button){
 checkoutInProgress=false;
 verificationPending=false;
 button.disabled=false;
 button.textContent="Continue to secure payment";
 if(paymentRetryButton){paymentRetryButton.remove();paymentRetryButton=null;}
}
async function verifyCheckoutPayment(response,button){
 verificationPending=true;
 button.disabled=true;
 button.textContent="Verifying payment…";
 try{
  const verified=await invoke({action:"verify_payment",order_id:response.razorpay_order_id,payment_id:response.razorpay_payment_id,signature:response.razorpay_signature});
  if(!verified||!["active","trialing"].includes(verified.status))throw new Error("Payment verification is still pending.");
  notice("Payment verified. Refreshing your subscription details…","success");
  try{window.localStorage.removeItem("funtastik.pendingPlanCode");}catch(_){}
  const cleanUrl=new URL(window.location.href);cleanUrl.searchParams.delete("plan");window.history.replaceState({}, "", cleanUrl.href);
  await load();
  resetCheckoutButton(button);
 }catch(err){
  console.error("Subscription payment verification pending",err);
  notice("Payment submitted, but confirmation is still pending. Do not pay again. Use Check payment status to retry verification safely.");
  button.disabled=true;
  button.textContent="Payment confirmation pending";
  if(!paymentRetryButton){
   paymentRetryButton=document.createElement("button");
   paymentRetryButton.type="button";
   paymentRetryButton.className="secondary";
   paymentRetryButton.textContent="Check payment status";
   paymentRetryButton.addEventListener("click",()=>verifyCheckoutPayment(response,button));
   formRetryHost(button).append(paymentRetryButton);
  }
  paymentRetryButton.disabled=false;
 }
}
function formRetryHost(button){return button.parentElement;}
$("[data-checkout-form]").addEventListener("submit",async e=>{
 e.preventDefault();
 const form=e.currentTarget,button=form.querySelector("button");
 if(checkoutInProgress)return;
 if(!current||!selectedPlan){notice("Choose a subscription plan before continuing.");return;}
 if(!client){notice("Account services are not configured. Please contact support.");return;}
 checkoutInProgress=true;
 button.disabled=true;
 button.textContent="Preparing secure checkout…";
 notice("");
 try{
  if(!window.Razorpay)throw new Error("Secure checkout could not load. Refresh and try again.");
  const order=await invoke({action:"create_order",restaurant_id:current.restaurant_id,plan_id:selectedPlan.id,billing_period:form.elements.billing_period.value});
  const checkout=new Razorpay({
   key:order.key_id,amount:order.amount,currency:"INR",name:"Funtastik POS",
   description:"Restaurant subscription · "+order.billing_period,order_id:order.order_id,
   handler:response=>verifyCheckoutPayment(response,button),
   modal:{ondismiss:()=>{if(!verificationPending)resetCheckoutButton(button);}},
   theme:{color:"#f7b84b"}
  });
  checkout.on("payment.failed",response=>{
   const description=response?.error?.description;
   notice(description?"Payment was not completed: "+description:"Payment was not completed. You can retry safely.");
   resetCheckoutButton(button);
  });
  checkout.open();
  button.textContent="Complete payment in Razorpay…";
 }catch(err){
  notice(err.message||"Unable to start payment.");
  resetCheckoutButton(button);
 }
});
 load().catch(err=>{console.error(err);notice(err.message||"Unable to load your restaurant dashboard.");});
})();