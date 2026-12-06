(function(){
 const section=document.querySelector("[data-subscription-checkout]");
 if(!section)return;
 const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
 if(!config.url||!config.anonKey||!window.supabase?.createClient)return;
 const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
 const form=section.querySelector("[data-subscription-form]");
 const restaurant= form.elements.restaurant_id,plan=form.elements.plan_id,period=form.elements.billing_period;
 const price=section.querySelector("[data-plan-price]"),message=section.querySelector("[data-payment-message]");
 let plans=[];
 const say=(value,kind="error")=>{message.textContent=value;message.dataset.kind=kind;message.hidden=!value;};
 const selectedPlan=()=>plans.find(p=>p.id===plan.value);
 const money=paise=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(paise/100);
 const updatePrice=()=>{const p=selectedPlan();if(!p){price.textContent="";return;}if(period.value==="trial"){price.textContent=money(p.trial_price_paise)+" for "+p.trial_days+" days (paid trial)";return;}const amount=period.value==="monthly"?p.monthly_price_paise:p.annual_price_paise;price.textContent=money(amount)+" / "+(period.value==="annual"?"year (2 months free)":"month");};
 async function invoke(body){const {data,error}=await client.functions.invoke("razorpay-subscriptions",{body});if(error)throw error;return data;}
 async function init(){
  try{
   const {data:session,error:sessionError}=await client.auth.getSession();
   if(sessionError||!session.session){section.hidden=true;return;}
   const data=await invoke({action:"plans"});
   const restaurants=(data.restaurants||[]).filter(x=>x.restaurants?.status==="active");
   if(data.subscription_exempt){section.hidden=true;const note=document.querySelector("[data-founder-exemption]");if(note)note.hidden=false;return;}
   plans=data.plans||[];
   if(!restaurants.length||!plans.length){section.hidden=true;return;}
   restaurant.innerHTML=restaurants.map(x=>'<option value="'+x.restaurant_id+'">'+String(x.restaurants.name).replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]))+'</option>').join("");
   plan.innerHTML=plans.map(x=>'<option value="'+x.id+'">'+String(x.name).replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]))+'</option>').join("");
   section.hidden=false;updatePrice();
  }catch(e){section.hidden=true;console.error("Subscription checkout initialization failed",e);}
 }
 plan.addEventListener("change",updatePrice);period.addEventListener("change",updatePrice);
 form.addEventListener("submit",async e=>{
  e.preventDefault();const button=form.querySelector('button[type="submit"]');
  button.disabled=true;button.textContent="Preparing secure checkout…";say("");
  try{
   if(!window.Razorpay)throw new Error("Razorpay Checkout could not load. Please refresh and try again.");
   const order=await invoke({action:"create_order",restaurant_id:restaurant.value,plan_id:plan.value,billing_period:period.value});
   const checkout=new Razorpay({
    key:order.key_id,amount:order.amount,currency:"INR",name:"Funtastik POS",
    description:period.value==="trial"?"Funtastik POS · 7-day paid trial":"Restaurant subscription · "+period.value,
    order_id:order.order_id,
    handler:async response=>{
     try{
      const verified=await invoke({action:"verify_payment",order_id:response.razorpay_order_id,payment_id:response.razorpay_payment_id,signature:response.razorpay_signature});
      say(period.value==="trial"?"₹99 payment verified. Your 7-day paid trial is active.":"Payment verified. Your subscription is active and POS access is enabled.","success");
      button.textContent="Subscription activated";
     }catch(err){say("Payment submitted. We are confirming it securely; access will activate automatically after Razorpay verification. Please do not pay again. Refresh this page shortly to check status.","success");}
    },
    modal:{ondismiss:()=>{button.disabled=false;button.textContent="Continue to secure payment";}},
    theme:{color:"#d4a84f"}
   });
   checkout.on("payment.failed",()=>say("Payment was not completed. You can retry safely."));
   checkout.open();
  }catch(err){say(err?.message||"Unable to start payment. Please try again.");}
  finally{button.disabled=false;button.textContent="Continue to secure payment";}
 });
 window.addEventListener("funtastik:restaurant-created",init);
 init();
})();