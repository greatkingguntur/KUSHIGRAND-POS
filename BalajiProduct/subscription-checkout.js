(function(){
 const section=document.querySelector("[data-subscription-checkout]");
 if(!section)return;
 const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
 if(!config.url||!config.anonKey||!window.supabase?.createClient)return;
 const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
 const form=section.querySelector("[data-subscription-form]");
 const restaurant=form.elements.restaurant_id,plan=form.elements.plan_id,period=form.elements.billing_period;
 const price=section.querySelector("[data-plan-price]"),message=section.querySelector("[data-payment-message]");
 const button=form.querySelector('button[type="submit"]');
 let plans=[];
 let checkoutOpen=false;
 let paymentVerifying=false;
 let retryButton=null;
 const say=(value,kind="error")=>{message.textContent=value;message.dataset.kind=kind;message.hidden=!value;};
 const selectedPlan=()=>plans.find(p=>p.id===plan.value);
 const money=paise=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(paise/100);
 const option=(value,label)=>{const node=document.createElement("option");node.value=value;node.textContent=label;return node;};
 const updatePrice=()=>{
  const p=selectedPlan();
  if(!p){price.textContent="";return;}
  if(period.value==="trial"){price.textContent=money(p.trial_price_paise)+" for "+p.trial_days+" days (paid trial)";return;}
  const amount=period.value==="monthly"?p.monthly_price_paise:p.annual_price_paise;
  price.textContent=money(amount)+" / "+(period.value==="annual"?"year (2 months free)":"month");
 };
 async function invoke(body){
  const {data,error}=await client.functions.invoke("razorpay-subscriptions",{body});
  if(error){
   let detail=error.message||"Subscription service request failed.";
   // Supabase FunctionsHttpError carries the Edge Function Response in error.context.
   // Surface only the function's safe error code, never response headers or credentials.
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
  if(data?.error)throw new Error("Subscription service error: "+String(data.error).slice(0,80));
  return data;
 }
 async function init(createdRestaurant){
  section.hidden=false;
  say("");
  button.disabled=true;
  plan.disabled=true;
  try{
   const {data:sessionData,error:sessionError}=await client.auth.getSession();
   if(sessionError)throw sessionError;
   if(!sessionData.session)throw new Error("Your session has expired. Please log in again.");
   if(createdRestaurant?.restaurantId){
    restaurant.replaceChildren(option(createdRestaurant.restaurantId,createdRestaurant.name||"Your restaurant"));
    restaurant.disabled=true;
   }
   const data=await invoke({action:"plans"});
   const restaurants=(data.restaurants||[]).filter(x=>x.restaurants?.status==="active");
   plans=data.plans||[];
   if(!createdRestaurant?.restaurantId){
    if(!restaurants.length){section.hidden=true;return;}
    restaurant.replaceChildren(...restaurants.map(x=>option(x.restaurant_id,x.restaurants?.name||"Restaurant")));
    restaurant.disabled=false;
   }
   if(!plans.length)throw new Error("No subscription plans are currently available. Please contact support at support@funtastikpos.co.in.");
   plan.replaceChildren(...plans.map(x=>option(x.id,x.name)));
   const requestedCode = new URLSearchParams(window.location.search).get("plan");
   let savedCode = "";
   try { savedCode = window.localStorage.getItem("funtastik.pendingPlanCode") || ""; } catch (_) {}
   const preferredCode = /^[a-z0-9_]{2,40}$/.test(requestedCode || "") ? requestedCode : savedCode;
   const preferredPlan = plans.find(x => x.code === preferredCode);
   if (preferredPlan) plan.value = preferredPlan.id;
   plan.disabled=false;
   period.disabled=false;
   updatePrice();
   button.disabled=false;
   section.scrollIntoView({behavior:"smooth",block:"start"});
  }catch(error){
   console.error("Subscription checkout initialization failed",error);
   say(error?.message||"Unable to load subscription plans. Please refresh this page or contact support.");
   section.hidden=false;
  }
 }
 plan.addEventListener("change",updatePrice);period.addEventListener("change",updatePrice);
 form.addEventListener("submit",async e=>{
  e.preventDefault();
  if(button.disabled||checkoutOpen||paymentVerifying||!selectedPlan()){say("Subscription plans are still loading. Please refresh and try again.");return;}
  button.disabled=true;button.textContent="Preparing secure checkout…";say("");
  const selectedPeriod=period.value;
  let opened=false;
  try{
   if(!window.Razorpay)throw new Error("Razorpay Checkout could not load. Please refresh and try again.");
   const order=await invoke({action:"create_order",restaurant_id:restaurant.value,plan_id:plan.value,billing_period:period.value});
   const checkout=new Razorpay({
    key:order.key_id,amount:order.amount,currency:"INR",name:"Funtastik POS",
    description:selectedPeriod==="trial"?"Funtastik POS · 7-day paid trial":"Restaurant subscription · "+selectedPeriod,
    order_id:order.order_id,
    handler:async response=>{
     paymentVerifying=true;
     try{
      const verified=await invoke({action:"verify_payment",order_id:response.razorpay_order_id,payment_id:response.razorpay_payment_id,signature:response.razorpay_signature});
      if(!verified||!["active","trialing"].includes(verified.status))throw new Error("Payment verification is still pending.");
      say(selectedPeriod==="trial"?"₹39 payment verified. Your 7-day paid trial is active.":"Payment verified. Your subscription is active and POS access is enabled.","success");
      button.textContent="Subscription activated";
      try { window.localStorage.removeItem("funtastik.pendingPlanCode"); } catch (_) {}
     }catch(err){
      say("Payment was submitted but verification is not confirmed yet. Do not pay again. Contact support if access does not activate.","notice");
      button.disabled=true;button.textContent="Payment verification pending";
      if(!retryButton){
       retryButton=document.createElement("button");
       retryButton.type="button";
       retryButton.textContent="Check payment status";
       retryButton.addEventListener("click",async()=>{
        retryButton.disabled=true;paymentVerifying=true;
        try{
         const confirmed=await invoke({action:"verify_payment",order_id:response.razorpay_order_id,payment_id:response.razorpay_payment_id,signature:response.razorpay_signature});
         if(!confirmed||!["active","trialing"].includes(confirmed.status))throw new Error("Payment verification is still pending.");
         say(selectedPeriod==="trial"?"₹39 payment verified. Your 7-day paid trial is active.":"Payment verified. Your subscription is active and POS access is enabled.","success");
         button.textContent="Subscription activated";retryButton.remove();retryButton=null;
         try{window.localStorage.removeItem("funtastik.pendingPlanCode");}catch(_){}
        }catch(retryError){
         say("Payment verification is still pending. Do not pay again. Check again shortly or contact support.","notice");
         retryButton.disabled=false;
        }finally{paymentVerifying=false;}
       });
       form.append(retryButton);
      }else retryButton.disabled=false;
     } finally { paymentVerifying=false;checkoutOpen=false; }
    },
    modal:{ondismiss:()=>{checkoutOpen=false;if(!paymentVerifying){button.disabled=false;button.textContent="Continue to secure payment";}}},
    theme:{color:"#d4a84f"}
   });
   checkout.on("payment.failed",()=>{checkoutOpen=false;button.disabled=false;button.textContent="Continue to secure payment";say("Payment was not completed. You can retry safely.");});
   checkoutOpen=true;opened=true;
   checkout.open();
  }catch(err){say(err?.message||"Unable to start payment. Please try again.");}
  finally{if(!opened){checkoutOpen=false;button.disabled=!selectedPlan();button.textContent="Continue to secure payment";}}
 });
 window.addEventListener("funtastik:restaurant-created",event=>init(event.detail));
 init();
})();
