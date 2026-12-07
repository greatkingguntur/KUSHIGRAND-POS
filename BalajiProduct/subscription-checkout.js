(function(){
 const section=document.querySelector("[data-subscription-checkout]");
 if(!section)return;
 const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
 if(!config.url||!config.anonKey||!window.supabase?.createClient)return;
 const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
 const form=section.querySelector("[data-subscription-form]");
 const plan=form.elements.plan_id,period=form.elements.billing_period;
 const price=section.querySelector("[data-plan-price]"),message=section.querySelector("[data-payment-message]");
 const button=form.querySelector('button[type="submit"]');
 const setupForm=document.querySelector('form[data-auth="restaurant"]');
 const checkoutKey="funtastik.paidOwnerCheckoutId";
 let plans=[],busy=false,pendingPayment=null;
 const say=(value,kind="error")=>{message.textContent=value;message.dataset.kind=kind;message.hidden=!value;};
 const money=paise=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(paise/100);
 const option=(value,label)=>{const node=document.createElement("option");node.value=value;node.textContent=label;return node;};
 const selectedPlan=()=>plans.find(p=>p.id===plan.value);
 const updatePrice=()=>{
  const p=selectedPlan();if(!p){price.textContent="";return;}
  const amount=period.value==="trial"?p.trial_price_paise:(period.value==="monthly"?p.monthly_price_paise:p.annual_price_paise);
  price.textContent=money(amount)+(period.value==="trial"?" for "+p.trial_days+" days (paid trial)":period.value==="annual"?" / year":" / month");
 };
 async function invoke(body){
  const {data,error}=await client.functions.invoke("razorpay-subscriptions",{body});
  if(error){
   let detail=error.message||"Subscription service request failed.";
   try{const response=error.context;if(response&&typeof response.clone==="function"){const payload=await response.clone().json();if(typeof payload?.error==="string"&&/^[a-z0-9_]{1,80}$/i.test(payload.error))detail="Subscription service error: "+payload.error;}}catch(_){}
   throw new Error(detail);
  }
  if(data?.error)throw new Error("Subscription service error: "+String(data.error).slice(0,80));
  return data;
 }
 function showProfile(){
  section.hidden=true;
  if(setupForm)setupForm.hidden=false;
  const intro=document.querySelector("[data-requires-session] .intro");
  if(intro)intro.textContent="Your payment is verified. Now create your restaurant profile to activate your Funtastik POS workspace.";
  setupForm?.scrollIntoView({behavior:"smooth",block:"start"});
 }
 async function init(){
  try{
   const {data,error}=await client.auth.getSession();if(error)throw error;
   if(!data.session){window.location.replace("login.html");return;}
   const saved=localStorage.getItem(checkoutKey);
   if(saved){showProfile();return;}
   const payload=await invoke({action:"plans"});
   plans=payload.plans||[];
   if(!plans.length)throw new Error("No subscription plans are currently available. Please contact support.");
   plan.replaceChildren(...plans.map(p=>option(p.id,p.name)));
   const requested=new URLSearchParams(location.search).get("plan");
   let remembered="";try{remembered=localStorage.getItem("funtastik.pendingPlanCode")||"";}catch(_){}
   const preferred=plans.find(p=>p.code===(/^[a-z0-9_]{2,40}$/.test(requested||"")?requested:remembered));
   if(preferred)plan.value=preferred.id;
   plan.disabled=false;period.disabled=false;button.disabled=false;updatePrice();
  }catch(error){console.error("Owner subscription checkout initialization failed",error);say(error.message||"Unable to load subscription plans.");}
 }
 plan.addEventListener("change",updatePrice);period.addEventListener("change",updatePrice);
 form.addEventListener("submit",async event=>{
  event.preventDefault();if(busy||!selectedPlan())return;
  if(!window.Razorpay){say("Razorpay Checkout could not load. Please refresh and try again.");return;}
  busy=true;button.disabled=true;button.textContent="Preparing secure payment…";say("");
  const verifyPayment=async payment=>{
   button.textContent="Verifying payment…";
   try{
    const verified=await invoke({action:"verify_owner_payment",checkout_id:payment.checkout_id,order_id:payment.order_id,payment_id:payment.payment_id,signature:payment.signature});
    if(verified.status!=="paid"&&verified.status!=="completed")throw new Error("Payment verification is pending.");
    localStorage.setItem(checkoutKey,payment.checkout_id);pendingPayment=null;
    try{localStorage.removeItem("funtastik.pendingPlanCode");}catch(_){}
    say("Payment verified successfully. Create your restaurant profile to activate your subscription.","success");
    showProfile();
   }catch(error){
    pendingPayment=payment;
    say("Payment was submitted but verification is not confirmed. Do not pay again. Retry verification here.","notice");
    button.disabled=false;button.textContent="Retry payment verification";
   }finally{busy=false;}
  };
  if(pendingPayment){await verifyPayment(pendingPayment);return;}
  try{
   const order=await invoke({action:"create_owner_order",plan_id:plan.value,billing_period:period.value});
   const checkout=new Razorpay({
    key:order.key_id,amount:order.amount,currency:"INR",name:"Funtastik POS",
    description:period.value==="trial"?"Funtastik POS · 7-day paid trial":"Funtastik POS · "+period.value+" subscription",
    order_id:order.order_id,
    handler:response=>verifyPayment({checkout_id:order.checkout_id,order_id:response.razorpay_order_id,payment_id:response.razorpay_payment_id,signature:response.razorpay_signature}),
    modal:{ondismiss:()=>{busy=false;button.disabled=false;button.textContent="Continue to secure payment";}},
    theme:{color:"#d4a84f"}
   });
   checkout.on("payment.failed",()=>{busy=false;button.disabled=false;button.textContent="Continue to secure payment";say("Payment was not completed. You can retry safely.");});
   checkout.open();
  }catch(error){say(error.message||"Unable to start payment. Please try again.");busy=false;button.disabled=false;button.textContent="Continue to secure payment";}
 });
 init();
})();