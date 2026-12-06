const $ = (id) => document.getElementById(id);
const money = (paise) => "₹" + (Number(paise || 0) / 100).toFixed(2);
const terminal = (tag, text, className) => { const node=document.createElement(tag); if(text!==undefined) node.textContent=text; if(className) node.className=className; return node; };

export async function mountBillingWorkspace({ client, restaurant }) {
  if (!client || !restaurant?.id) throw new Error("Billing POS requires an authenticated restaurant context.");
  if (!["owner","manager","cashier"].includes(restaurant.role)) throw new Error("Your restaurant role cannot access Billing POS.");
  const root=$("billingWorkspace");
  if(!root) throw new Error("Billing workspace container is missing.");
  root.classList.remove("hidden");
  $("billingTitle").textContent=restaurant.name+" · Billing POS";
  const state={orders:[],selected:null,items:[],payments:[{method:"cash",amount:""}],busy:false,disposed:false};
  const note=(value,type="notice")=>{const el=$("billingMessage");el.className=type;el.textContent=value;};
  const button=(label,handler,secondary=false)=>{const b=terminal("button",label,secondary?"secondary":"");b.type="button";b.addEventListener("click",handler);return b;};
  const renderOrders=()=>{
    const host=$("billingOrderList");host.replaceChildren();
    if(!state.orders.length) host.append(terminal("p","No open orders waiting for checkout.","muted"));
    for(const order of state.orders){
      const row=terminal("div",undefined,"restaurant");
      const details=terminal("div");details.append(terminal("strong","Order #"+order.order_number));
      details.append(terminal("div",(order.customer_name||"Walk-in")+" · "+(order.status||"").replaceAll("_"," "), "muted"));
      details.append(terminal("div",money(order.subtotal_paise||0),"muted"));
      row.append(details,button(state.selected?.id===order.id?"Selected":"Open",()=>selectOrder(order),true));
      host.append(row);
    }
  };
  const renderPayments=()=>{
    const host=$("billingPayments");host.replaceChildren();
    state.payments.forEach((payment,index)=>{
      const row=terminal("div",undefined,"row");
      const method=document.createElement("select");method.setAttribute("aria-label","Payment method");
      for(const value of ["cash","upi","card","other"]){const option=new Option(value.toUpperCase(),value);method.append(option);}
      method.value=payment.method;method.addEventListener("change",()=>payment.method=method.value);
      const amount=document.createElement("input");amount.type="number";amount.min="0.01";amount.step="0.01";amount.placeholder="Amount ₹";amount.setAttribute("aria-label","Payment amount in rupees");amount.value=payment.amount;
      amount.addEventListener("input",()=>payment.amount=amount.value);
      row.append(method,amount);
      if(state.payments.length>1) row.append(button("Remove",()=>{state.payments.splice(index,1);renderPayments();},true));
      host.append(row);
    });
    $("addPaymentLine").disabled=state.payments.length>=10;
  };
  const renderSelected=()=>{
    const host=$("billingOrderItems");host.replaceChildren();
    if(!state.selected){$("billingCheckout").classList.add("hidden");$("billingSubtotal").textContent="—";return;}
    $("billingCheckout").classList.remove("hidden");
    let subtotal=0;
    for(const item of state.items){const line=Math.round(Number(item.quantity)*Number(item.unit_price_paise));subtotal+=line;
      const row=terminal("div",undefined,"restaurant");
      const details=terminal("div");details.append(terminal("strong",item.item_name+" × "+item.quantity));details.append(terminal("div",money(line),"muted"));row.append(details);host.append(row);
    }
    $("billingSubtotal").textContent=money(subtotal);
    $("billingDiscount").max=(subtotal/100).toFixed(2);
    $("billingDiscount").value="0";
    $("billingTaxMode").value="none";$("billingTaxRate").value="0";
    const discount=Math.min(subtotal,Math.max(0,Math.round(Number($("billingDiscount").value||0)*100)));
    const tax=Math.round((subtotal-discount)*Number($("billingTaxRate").value||0)/100);
    $("billingTotal").textContent=money(subtotal-discount+tax);
    renderPayments();
  };
  const load=async()=>{
    note("Loading open orders…");
    const {data,error}=await client.from("restaurant_orders").select("id,order_number,status,customer_name,subtotal_paise,created_at")
      .eq("restaurant_id",restaurant.id).not("status","in",'("completed","cancelled","voided")').order("created_at",{ascending:true}).limit(100);
    if(error) throw error;
    state.orders=data||[];
    if(state.selected&&!state.orders.some(o=>o.id===state.selected.id)){state.selected=null;state.items=[];}
    renderOrders();renderSelected();note("Open orders refreshed.","success");
  };
  const selectOrder=async(order)=>{
    state.selected=order;state.items=[];
    const {data,error}=await client.from("restaurant_order_items").select("id,item_name,quantity,unit_price_paise,status")
      .eq("restaurant_id",restaurant.id).eq("order_id",order.id).neq("status","cancelled").order("created_at");
    if(error){note(error.message,"error");return;}
    state.items=data||[];renderOrders();renderSelected();
  };
  $("billingDiscount").addEventListener("input",()=>{
    if(!state.selected)return;
    const subtotal=state.items.reduce((sum,item)=>sum+Math.round(Number(item.quantity)*Number(item.unit_price_paise)),0);
    const discount=Math.min(subtotal,Math.max(0,Math.round(Number($("billingDiscount").value||0)*100)));
    const rate=Number($("billingTaxRate").value||0);
    $("billingTotal").textContent=money(subtotal-discount+Math.round((subtotal-discount)*rate/100));
  });
  $("billingTaxRate").addEventListener("input",()=>$("billingDiscount").dispatchEvent(new Event("input")));
  $("billingTaxMode").addEventListener("change",()=>{if($("billingTaxMode").value==="none")$("billingTaxRate").value="0";});
  $("addPaymentLine").addEventListener("click",()=>{if(state.payments.length<10){state.payments.push({method:"upi",amount:""});renderPayments();}});
  $("refreshBilling").addEventListener("click",()=>load().catch(e=>note(e.message,"error")));
  $("completeCheckout").addEventListener("click",async()=>{
    if(state.busy||!state.selected)return;
    const subtotal=state.items.reduce((sum,item)=>sum+Math.round(Number(item.quantity)*Number(item.unit_price_paise)),0);
    const discount=Math.round(Number($("billingDiscount").value||0)*100);
    const taxMode=$("billingTaxMode").value,rate=Number($("billingTaxRate").value||0);
    const payments=state.payments.map(p=>({method:p.method,amount_paise:Math.round(Number(p.amount)*100)}));
    if(!Number.isSafeInteger(discount)||discount<0||discount>subtotal){note("Discount must be between zero and the bill subtotal.","error");return;}
    if(taxMode==="none"&&rate!==0){note("Choose a tax mode before adding tax.","error");return;}
    if(payments.some(p=>!Number.isSafeInteger(p.amount_paise)||p.amount_paise<=0)){note("Enter a valid amount for every payment line.","error");return;}
    state.busy=true;$("completeCheckout").disabled=true;note("Processing secure checkout…");
    try{
      const {data:{user},error:userError}=await client.auth.getUser();if(userError||!user)throw new Error("Your session expired. Sign in again.");
      const {data,error}=await client.rpc("complete_billing_checkout",{p_restaurant_id:restaurant.id,p_order_id:state.selected.id,p_discount_paise:discount,p_tax_mode:taxMode,p_tax_rate:rate,p_payments:payments,p_idempotency_key:"webpos-"+crypto.randomUUID()});
      if(error)throw error;
      const receipt={order:state.selected,items:state.items,subtotal_paise:data.subtotal_paise,discount_paise:data.discount_paise,tax_paise:data.tax_paise,total_paise:data.total_paise,payments};
      state.selected=null;state.items=[];state.payments=[{method:"cash",amount:""}];
      renderSelected();await load();
      note("Payment completed. Receipt total: "+money(receipt.total_paise)+". Order #"+receipt.order.order_number+" is complete.","success");
      $("billingReceipt").replaceChildren(terminal("strong","Payment receipt · Order #"+receipt.order.order_number),terminal("div","Subtotal "+money(receipt.subtotal_paise)+" · Discount "+money(receipt.discount_paise)+" · Tax "+money(receipt.tax_paise),"muted"),terminal("h2",money(receipt.total_paise)));
      $("billingReceipt").classList.remove("hidden");
      $("billingReceipt").append(button("Print receipt",()=>window.print(),true));
    }catch(error){note(error.message||"Checkout failed. No success was recorded.","error");}
    finally{state.busy=false;$("completeCheckout").disabled=false;}
  });
  const {data:{user}}=await client.auth.getUser();
  if(!user)throw new Error("Sign in to open Billing POS.");
  await load();
  const channel=client.channel("webpos-billing-"+restaurant.id).on("postgres_changes",{event:"*",schema:"public",table:"restaurant_orders",filter:"restaurant_id=eq."+restaurant.id},()=>{if(!state.disposed)void load().catch(e=>note(e.message,"error"));}).subscribe();
  return ()=>{state.disposed=true;void client.removeChannel(channel);};
}
