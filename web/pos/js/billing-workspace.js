import { analyzePaymentBreakdown } from "./payment-policy.js";
import { subscribeRestaurantChanges } from "./realtime.js";
const money=v=>"₹"+(Number(v||0)/100).toFixed(2);
const node=(t,v,c)=>{const n=document.createElement(t);if(v!==undefined)n.textContent=v;if(c)n.className=c;return n;};
const key=()=> "webpos-"+crypto.randomUUID();
export async function mountBillingWorkspace({client,restaurant,device}){
 if(!client||!restaurant?.id)throw new Error("Billing POS requires a restaurant context.");
 if(!["owner","manager","cashier"].includes(restaurant.role))throw new Error("Your role cannot access Billing POS.");
 if(device&&(!device.deviceId||!device.deviceToken))throw new Error("Billing terminal credentials are incomplete. Reconnect this browser terminal.");
 let root=document.getElementById("billingWorkspace");if(!root){root=document.createElement("section");root.id="billingWorkspace";root.className="card";document.getElementById("terminal").after(root);}root.replaceChildren();
 const header=node("div",undefined,"row between");header.append(node("div","BILLING POS · "+restaurant.name,"eyebrow"));const refresh=node("button","Refresh","secondary");header.append(refresh);root.append(header);
 const status=node("div","Loading bills…","notice");root.append(status);const layout=node("div",undefined,"workspace-grid");root.append(layout);
 const ordersPanel=node("div",undefined,"workspace");ordersPanel.append(node("strong","Open orders"));const ordersList=node("div");ordersPanel.append(ordersList);layout.append(ordersPanel);
 const bill=node("div",undefined,"workspace");bill.append(node("strong","Checkout"));layout.append(bill);
 const detail=node("div",undefined,"workspace");detail.append(node("strong","Payments and refunds"));layout.append(detail);
 let orders=[],selected=null,payments=[];
 const setStatus=(v,c="notice")=>{status.className=c;status.textContent=v;};
 const input=(label,type="number",value="0")=>{const wrap=node("div",undefined,"field");wrap.append(node("label",label));const i=node("input");i.type=type;i.value=value;wrap.append(i);bill.append(wrap);return i;};
 const discount=input("Discount (₹)");const taxMode=node("select");for(const [v,l] of [["none","No tax"],["cgst_sgst","CGST + SGST"],["igst","IGST"]])taxMode.append(new Option(l,v));const taxWrap=node("div",undefined,"field");taxWrap.append(node("label","Tax mode"),taxMode);bill.append(taxWrap);
 const taxRate=input("GST rate (%)");
 const total=node("div","Select an order to calculate the bill","success");bill.append(total);
 const payRows=node("div");bill.append(payRows);const addPayment=node("button","Add payment method","secondary");addPayment.type="button";bill.append(addPayment);
 const checkout=node("button","Complete checkout");checkout.type="button";bill.append(checkout);
 const recovery=node("button","Reconcile pending payment","secondary");recovery.type="button";recovery.hidden=true;bill.append(recovery);
 const pendingKey="funtastik.webpos.pending-checkout."+restaurant.id;
 const renderPayments=()=>{payRows.replaceChildren();payments.forEach((p,i)=>{const row=node("div",undefined,"row");const method=node("select");for(const m of ["cash","upi","card","other"])method.append(new Option(m.toUpperCase(),m));method.value=p.method;method.addEventListener("change",()=>p.method=method.value);const amount=node("input");amount.type="number";amount.min="0";amount.step="0.01";amount.value=(p.amount_paise/100).toFixed(2);amount.setAttribute("aria-label","Payment amount in rupees");amount.addEventListener("input",()=>{p.amount_paise=Math.round(Number(amount.value||0)*100);calculate();});row.append(method,amount);if(payments.length>1){const remove=node("button","Remove","secondary");remove.type="button";remove.addEventListener("click",()=>{payments.splice(i,1);renderPayments();calculate();});row.append(remove);}payRows.append(row);});};
 const calculate=()=>{if(!selected)return;const subtotal=selected.restaurant_order_items.filter(i=>i.status!=="cancelled").reduce((s,i)=>s+Math.round(Number(i.quantity)*i.unit_price_paise),0);const d=Math.round(Number(discount.value||0)*100);const rate=Number(taxRate.value||0);if(d<0||d>subtotal||rate<0||rate>100){total.textContent="Check discount and tax values.";return;}const taxable=subtotal-d;const tax=taxMode.value==="none"?0:Math.round(taxable*rate/100);const grand=taxable+tax;total.textContent="Subtotal "+money(subtotal)+" · Discount "+money(d)+" · Tax "+money(tax)+" · Total "+money(grand);const breakdown=analyzePaymentBreakdown(payments,grand);checkout.disabled=!breakdown.valid||grand<=0;};
 const load=async()=>{try{const {data,error}=await client.from("restaurant_orders").select("id,order_number,status,table_id,created_at,restaurant_order_items(id,item_name,quantity,unit_price_paise,status)").eq("restaurant_id",restaurant.id).not("status","in","(completed,cancelled,voided)").order("created_at",{ascending:true});if(error)throw error;orders=data||[];ordersList.replaceChildren();for(const o of orders){const row=node("div",undefined,"restaurant");const b=node("button","#"+o.order_number+" · "+o.status,"secondary");b.addEventListener("click",()=>selectOrder(o));row.append(b);ordersList.append(row);}if(!orders.length)ordersList.append(node("p","No open bills.","muted"));setStatus("Open orders refreshed.","success");}catch(e){setStatus(e.message||"Unable to load bills.","error");}};
 const selectOrder=o=>{selected=o;detail.replaceChildren(node("strong","Bill details"));for(const item of o.restaurant_order_items){const row=node("div",item.quantity+" × "+item.item_name+" · "+money(item.unit_price_paise*item.quantity),"restaurant");detail.append(row);}discount.value="0";taxRate.value="0";taxMode.value="none";payments=[{method:"cash",amount_paise:0}];renderPayments();calculate();};
 for(const control of [discount,taxRate,taxMode])control.addEventListener("input",calculate);
 taxMode.addEventListener("change",calculate);
 addPayment.addEventListener("click",()=>{if(payments.length>=10)return;const onlineAlready=payments.some(p=>p.method!=="cash");payments.push({method:onlineAlready?"cash":"upi",amount_paise:0});renderPayments();calculate();});
 const completeCheckout=async(onlinePayment)=>{const p=payments.map(x=>({method:x.method,amount_paise:x.amount_paise,...(x.reference?{reference:x.reference}:{})}));const {error}=await client.rpc("complete_billing_checkout",{p_restaurant_id:restaurant.id,p_order_id:selected.id,p_discount_paise:Math.round(Number(discount.value||0)*100),p_tax_mode:taxMode.value,p_tax_rate:Number(taxRate.value||0),p_payments:p,p_idempotency_key:onlinePayment?.checkoutKey||key()});if(error)throw error;if(onlinePayment)sessionStorage.removeItem(pendingKey);selected=null;detail.replaceChildren(node("strong","Payments and refunds"));await load();setStatus(onlinePayment?"Payment captured and bill completed.":"Cash checkout completed.","success");};
 const launchGateway=async()=>{if(!device?.deviceId||!device?.deviceToken)throw new Error("Reconnect the Billing terminal before accepting UPI/card payments.");if(!window.Razorpay)throw new Error("Razorpay Checkout did not load. Refresh the page and try again.");const breakdown=analyzePaymentBreakdown(payments,payments.reduce((sum,p)=>sum+Number(p.amount_paise||0),0));if(!breakdown.valid)throw new Error(breakdown.error);const online=[breakdown.onlinePayment].filter(Boolean);if(online.length!==1)throw new Error("Choose exactly one UPI or card amount for gateway checkout.");const onlineAmount=online[0].amount_paise;if(!Number.isSafeInteger(onlineAmount)||onlineAmount<100)throw new Error("Razorpay online amount must be at least ₹1.00.");const checkoutKey=key();const pending={checkoutKey,orderId:selected.id,onlineAmount,method:online[0].method,payments:payments.map(x=>({method:x.method,amount_paise:x.amount_paise})),discountPaise:Math.round(Number(discount.value||0)*100),taxMode:taxMode.value,taxRate:Number(taxRate.value||0)};sessionStorage.setItem(pendingKey,JSON.stringify(pending));const {data:order,error}=await client.functions.invoke("razorpay-payments",{headers:{"x-pos-device-token":device.deviceToken},body:{action:"create_order",restaurant_id:restaurant.id,device_id:device.deviceId,local_order_id:selected.id,local_bill_id:selected.id,amount_paise:onlineAmount,idempotency_key:checkoutKey}});if(error)throw new Error(order?.error||error.message||"Unable to create Razorpay payment.");if(order?.error)throw new Error(order.error);if(!order?.intent_id||!order?.razorpay_order_id||!order?.key_id)throw new Error("Razorpay returned an incomplete payment order.");const gateway=new window.Razorpay({key:order.key_id,amount:order.amount_paise,currency:"INR",name:"Funtastik POS",description:"Order #"+selected.order_number,order_id:order.razorpay_order_id,method:online[0].method==="upi"?{upi:true,card:false,netbanking:false,wallet:false}:{card:true,upi:false,netbanking:false,wallet:false},handler:async response=>{checkout.disabled=true;try{const {data:verified,error:verifyError}=await client.functions.invoke("razorpay-payments",{headers:{"x-pos-device-token":device.deviceToken},body:{action:"verify_payment",restaurant_id:restaurant.id,device_id:device.deviceId,intent_id:order.intent_id,razorpay_payment_id:response.razorpay_payment_id,razorpay_signature:response.razorpay_signature}});if(verifyError||verified?.error||verified?.status!=="captured")throw new Error(verified?.error||verifyError?.message||"Payment verification is pending. Do not charge again.");online[0].reference=verified.intent_id;await completeCheckout({checkoutKey});}catch(e){setStatus("Gateway payment captured or submitted, but bill reconciliation needs attention: "+(e.message||"unknown error")+". Do not retry payment until status is checked.","error");}finally{checkout.disabled=false;calculate();}},modal:{ondismiss:()=>{checkout.disabled=false;calculate();}}});gateway.on("payment.failed",response=>{setStatus("Razorpay payment failed: "+(response.error?.description||"Please check payment status before retrying."),"error");recovery.hidden=false;checkout.disabled=false;calculate();});gateway.open();};
 checkout.addEventListener("click",async()=>{if(!selected)return;checkout.disabled=true;try{if(payments.some(p=>p.method!=="cash"))await launchGateway();else await completeCheckout(null);}catch(e){setStatus(e.message||"Checkout failed.","error");checkout.disabled=false;calculate();}});
 let pendingCheckout=null;try{pendingCheckout=JSON.parse(sessionStorage.getItem(pendingKey)||"null");}catch{sessionStorage.removeItem(pendingKey);}
 if(pendingCheckout&&pendingCheckout.orderId&&pendingCheckout.checkoutKey){recovery.hidden=false;recovery.addEventListener("click",async()=>{recovery.disabled=true;try{const {data:status,error}=await client.functions.invoke("razorpay-payments",{headers:{"x-pos-device-token":device?.deviceToken||""},body:{action:"create_order",restaurant_id:restaurant.id,device_id:device?.deviceId,local_order_id:pendingCheckout.orderId,local_bill_id:pendingCheckout.orderId,amount_paise:pendingCheckout.onlineAmount,idempotency_key:pendingCheckout.checkoutKey}});if(error||status?.error)throw new Error(status?.error||error?.message||"Payment status lookup failed.");if(status.status!=="captured")throw new Error("Payment is not confirmed as captured yet. Do not charge again; check again shortly.");const {error:checkoutError}=await client.rpc("complete_billing_checkout",{p_restaurant_id:restaurant.id,p_order_id:pendingCheckout.orderId,p_discount_paise:pendingCheckout.discountPaise,p_tax_mode:pendingCheckout.taxMode,p_tax_rate:pendingCheckout.taxRate,p_payments:pendingCheckout.payments.map(p=>({...p,...(p.method!=="cash"?{reference:status.intent_id}:{})})),p_idempotency_key:pendingCheckout.checkoutKey});if(checkoutError)throw checkoutError;sessionStorage.removeItem(pendingKey);pendingCheckout=null;recovery.hidden=true;setStatus("Previously captured payment reconciled and bill completed.","success");await load();}catch(e){setStatus(e.message||"Payment reconciliation is still pending.","error");}finally{recovery.disabled=false;}});}
 refresh.addEventListener("click",load);
 if(["owner","manager"].includes(restaurant.role)){
  const refundTitle=node("strong","Refund a payment");detail.append(refundTitle);
  const paymentList=node("div");detail.append(paymentList);
  const pendingRefundKey=id=>"funtastik.webpos.pending-refund."+restaurant.id+"."+id;
  const loadPayments=async()=>{
   const {data,error}=await client.from("payment_transactions").select("id,order_id,method,amount_paise,refunded_amount_paise,status,reference,created_at").eq("restaurant_id",restaurant.id).order("created_at",{ascending:false}).limit(30);
   if(error){setStatus(error.message,"error");return;}
   paymentList.replaceChildren();
   for(const p of data||[]){
    const row=node("div",p.method.toUpperCase()+" · "+money(p.amount_paise)+" · remaining "+money(p.amount_paise-p.refunded_amount_paise),"restaurant");
    let pending=null;try{pending=JSON.parse(localStorage.getItem(pendingRefundKey(p.id))||"null");}catch{localStorage.removeItem(pendingRefundKey(p.id));}
    const button=node("button",pending?"Retry pending refund":"Refund","secondary");button.type="button";
    button.disabled=![ "paid","partially_refunded" ].includes(p.status);
    button.addEventListener("click",async()=>{
     let paise,reason,idempotencyKey;
     if(pending){paise=pending.amount_paise;reason=pending.reason;idempotencyKey=pending.idempotency_key;}
     else{
      const amount=prompt("Refund amount in rupees (remaining "+((p.amount_paise-p.refunded_amount_paise)/100).toFixed(2)+")");if(amount===null)return;
      paise=Math.round(Number(amount)*100);
      if(!Number.isSafeInteger(paise)||paise<=0){setStatus("Enter a valid refund amount.","error");return;}
      reason=prompt("Refund reason","Customer refund")||"Customer refund";idempotencyKey=key();
      pending={amount_paise:paise,reason,idempotency_key:idempotencyKey};
      localStorage.setItem(pendingRefundKey(p.id),JSON.stringify(pending));
     }
     try{
      if(["upi","card"].includes(p.method)){
       if(!p.reference)throw new Error("This online payment has no linked gateway intent. Contact support for reconciliation.");
       const {data:gateway,error:gatewayError}=await client.functions.invoke("razorpay-browser-refunds",{body:{restaurant_id:restaurant.id,intent_id:p.reference,amount_paise:paise,reason,idempotency_key:idempotencyKey}});
       if(gatewayError||gateway?.error){
        if(gateway?.error==="razorpay_refund_failed")localStorage.removeItem(pendingRefundKey(p.id));
        throw new Error(gateway?.error||gatewayError?.message||"Razorpay refund request failed.");
       }
       if(gateway.status==="processed"){
        const {error:syncError}=await client.rpc("record_razorpay_billing_refund",{p_restaurant_id:restaurant.id,p_payment_transaction_id:p.id,p_refund_record_id:gateway.refund_record_id});
        if(syncError)throw syncError;
        localStorage.removeItem(pendingRefundKey(p.id));
        setStatus("Razorpay refund processed and reconciled to the bill.","success");
       }else if(gateway.status==="failed"){
        localStorage.removeItem(pendingRefundKey(p.id));
        setStatus("Razorpay declined the refund. Review the payment status before submitting a new request.","error");
       }else{
        setStatus("Razorpay refund is "+gateway.status+". The same request is saved; retry to reconcile it without creating a duplicate refund.","notice");
       }
      }else{
       const {error:refundError}=await client.rpc("record_billing_refund",{p_restaurant_id:restaurant.id,p_payment_transaction_id:p.id,p_amount_paise:paise,p_reason:reason,p_idempotency_key:idempotencyKey});
       if(refundError)throw refundError;
       localStorage.removeItem(pendingRefundKey(p.id));
       setStatus("Offline refund recorded.","success");
      }
      await loadPayments();
     }catch(e){setStatus(e.message||"Refund failed. Retry the same saved request before creating another refund.","error");}
    });
    row.append(button);paymentList.append(row);
   }
  };
  await loadPayments();
 }
 const unsubscribe=subscribeRestaurantChanges(client,restaurant.id,c=>{if(["restaurant_orders","restaurant_order_items","payment_transactions"].includes(c.table))void load();},["restaurant_orders","restaurant_order_items","payment_transactions"]);
 await load();return()=>{unsubscribe();root.remove();};
}
