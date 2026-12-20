(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="billing"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((n||0)/100);
let rid="",orders=[],selected=null,selectedTableOrders=[],selectedTableName="",editingOrderId=null,paymentMethods=[],menuItems=[],menuCategories=[],tables=[],cart=[],activeCategory="all",orderType="dine_in",billingCustomer=null,savedBills=[],printerSettings={receipt_paper_width:"80mm",auto_print_receipt:false,print_receipt_logo:true,printer_name:""};
function esc(s){return String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function msg(s,bad=false){const el=$("[data-billing-message]");el.textContent=s;el.dataset.error=bad?"true":"false";el.hidden=!s;}
function activeItems(o){return (o.restaurant_order_items||[]).filter(x=>x.status!=="cancelled");}
function optionSummary(options){return (Array.isArray(options)?options:[]).map(x=>x.name+(Number(x.price_delta_paise)>0?" (+"+money(x.price_delta_paise)+")":Number(x.price_delta_paise)<0?" ("+money(x.price_delta_paise)+")":"")).join(", ");}
function subtotal(o){return Math.round(activeItems(o).reduce((n,x)=>n+Number(x.quantity)*x.unit_price_paise,0));}
let calculateBillingTotal;
function taxAndTotal(){
 const empty={sub:0,discount:0,tax:0,total:0};
 if(!selected)return empty;
 const mode=$("[name=tax_mode]").value;
 const result=calculateBillingTotal(selected.restaurant_order_items,
  Math.round(Number($("[name=discount]").value||0)*100),mode,
  mode==="none"?0:Number($("[name=tax_rate]").value||0),selected.service_charge_paise??0);
 if(!result.valid)return {...empty,error:result.error};
 return {sub:result.subtotalPaise,discount:result.discountPaise,tax:result.taxPaise,total:result.totalPaise};
}


function billingCartStorageKey(){return "funtastik.draft."+root.dataset.staffId+"."+rid;}
function saveBillingCart(){try{sessionStorage.setItem(billingCartStorageKey(),JSON.stringify({version:2,expires:Date.now()+28800000,items:cart,orderType,tableId:$("[data-billing-table]")?.value||"",taxMode:$("[data-cart-tax-mode]")?.value||"none",taxRate:Number($("[data-cart-tax-rate]")?.value||0)}));}catch(error){console.warn("Could not persist Billing POS cart.",error);}}
function restoreBillingCart(){try{localStorage.removeItem("funtastik_billing_cart_"+rid);const raw=sessionStorage.getItem(billingCartStorageKey());if(!raw)return;const saved=JSON.parse(raw);if(!saved||saved.version!==2||!(saved.expires>Date.now())||!Array.isArray(saved.items)){clearBillingCartStorage();return;}cart=saved.items.filter(x=>x&&typeof x.id==="string"&&typeof x.name==="string"&&Number.isSafeInteger(Number(x.quantity))&&Number(x.quantity)>0&&Number.isFinite(Number(x.price_paise))&&Number(x.price_paise)>=0).map(x=>({id:x.id,name:x.name,price_paise:Number(x.price_paise),quantity:Math.min(999,Number(x.quantity))}));if(["dine_in","delivery","takeaway","counter"].includes(saved.orderType))orderType=saved.orderType;if($("[data-cart-tax-mode]"))$("[data-cart-tax-mode]").value=["none","cgst_sgst","igst"].includes(saved.taxMode)?saved.taxMode:"none";if($("[data-cart-tax-rate]"))$("[data-cart-tax-rate]").value=["0","5","12","18","28"].includes(String(saved.taxRate))?String(saved.taxRate):"0";}catch(error){console.warn("Saved Billing POS cart could not be restored.",error);}}
function clearBillingCartStorage(){try{sessionStorage.removeItem(billingCartStorageKey());}catch(error){console.warn("Could not clear saved Billing POS cart.",error);}}


function customerMessage(text,bad=false){const el=$("[data-customer-message]");if(el){el.textContent=text;el.dataset.error=bad?"true":"false";el.hidden=!text;}}
function renderBillingCustomer(){
 const el=$("[data-selected-customer]");if(!el)return;
 el.innerHTML=billingCustomer?'<strong>'+esc(billingCustomer.full_name)+'</strong><span>'+esc(billingCustomer.phone)+'</span><span>Credit limit: '+money(billingCustomer.credit_limit_paise||0)+'</span><span>Wallet: '+money(billingCustomer.wallet_balance_paise||0)+'</span><span>Loyalty: '+Number(billingCustomer.loyalty_points||0)+' pts</span><span>Customer discount: '+Number(billingCustomer.discount_percent||0)+'%</span><button type="button" class="secondary" data-clear-customer>Remove</button>':'<span class="muted">Guest checkout — no customer selected</span>';
 const clear=el.querySelector("[data-clear-customer]");if(clear)clear.onclick=()=>{billingCustomer=null;renderBillingCustomer();};
 const controls=$("[data-customer-account-actions]");if(controls)controls.hidden=!billingCustomer;
}
async function searchBillingCustomers(){
 const q=String($("[data-customer-search]")?.value||"").trim();const el=$("[data-customer-results]");if(!el)return;
 if(q.length<2){el.innerHTML="";return;}
 const {data,error}=await client.from("billing_customers").select("id,full_name,phone,email,gstin,business_name,credit_limit_paise,discount_percent,wallet_balance_paise,loyalty_points").eq("restaurant_id",rid).eq("is_active",true).or("phone.ilike.%"+q+"%,full_name.ilike.%"+q+"%").order("full_name").limit(12);
 if(error){customerMessage("Customer search failed: "+error.message,true);return;}
 el.innerHTML=(data||[]).map(c=>'<button type="button" class="customer-result" data-customer-id="'+c.id+'"><strong>'+esc(c.full_name)+'</strong><span>'+esc(c.phone)+'</span></button>').join("")||'<p class="muted">No matching customer. Create a profile below.</p>';
 el.querySelectorAll("[data-customer-id]").forEach(b=>b.onclick=()=>{billingCustomer=(data||[]).find(c=>c.id===b.dataset.customerId)||null;renderBillingCustomer();el.innerHTML="";customerMessage("Customer selected.");});
}
async function createBillingCustomer(){
 const name=String($("[name=customer_name]")?.value||"").trim(),phone=String($("[name=customer_phone]")?.value||"").replace(/[\\s()-]/g,""),email=String($("[name=customer_email]")?.value||"").trim(),gstin=String($("[name=customer_gstin]")?.value||"").trim().toUpperCase(),business=String($("[name=customer_business]")?.value||"").trim();
 if(name.length<1||!/^[+]?[0-9]{8,15}$/.test(phone)){customerMessage("Enter a customer name and valid mobile number.",true);return;}
 const {data:user}=await client.auth.getUser();const {data,error}=await client.from("billing_customers").insert({restaurant_id:rid,full_name:name,phone,email:email||null,gstin:gstin||null,business_name:business||null,credit_limit_paise:Math.max(0,Math.round(Number($("[name=customer_credit_limit]")?.value||0)*100)),discount_percent:Math.max(0,Math.min(100,Number($("[name=customer_discount]")?.value||0))),created_by:user.user.id}).select("id,full_name,phone,email,gstin,business_name,credit_limit_paise,discount_percent,wallet_balance_paise,loyalty_points").single();
 if(error){customerMessage(error.message,true);return;}billingCustomer=data;renderBillingCustomer();$("[data-customer-results]").innerHTML="";customerMessage("Customer profile created.");
}
async function loadCustomerHistory(){
 if(!billingCustomer)return;const el=$("[data-customer-history]");if(!el)return;
 const {data,error}=await client.from("restaurant_orders").select("id,order_number,status,total_paise,created_at,payment_status,paid_paise").eq("restaurant_id",rid).eq("customer_id",billingCustomer.id).order("created_at",{ascending:false}).limit(50);
 if(error){el.textContent="Could not load purchase history: "+error.message;return;}
 el.innerHTML=(data||[]).map(o=>'<p>Order #'+esc(o.order_number)+' · '+esc(o.status)+' · '+money(o.total_paise||0)+' · '+new Date(o.created_at).toLocaleDateString("en-IN")+'</p>').join("")||'<p class="muted">No previous purchases.</p>';
}

async function loadCustomerStatement(){
 if(!billingCustomer)return;const el=$("[data-customer-history]");if(!el)return;
 const [ordersResult,ledgerResult]=await Promise.all([
  client.from("restaurant_orders").select("id,order_number,status,total_paise,created_at").eq("restaurant_id",rid).eq("customer_id",billingCustomer.id).order("created_at",{ascending:false}).limit(30),
  client.from("billing_customer_ledger").select("entry_type,amount_paise,reference,description,created_at").eq("restaurant_id",rid).eq("customer_id",billingCustomer.id).order("created_at",{ascending:false}).limit(50)
 ]);
 if(ordersResult.error||ledgerResult.error){el.textContent=(ordersResult.error||ledgerResult.error).message;return;}
 el.innerHTML='<h4>Purchase history</h4>'+(ordersResult.data||[]).map(o=>'<p>Order #'+esc(o.order_number)+' · '+esc(o.status)+' · '+money(o.total_paise||0)+' · '+new Date(o.created_at).toLocaleDateString("en-IN")+'</p>').join("")+'<h4>Account statement</h4>'+(ledgerResult.data||[]).map(x=>'<p>'+esc(x.entry_type)+' · '+money(x.amount_paise)+' · '+esc(x.reference)+' · '+new Date(x.created_at).toLocaleDateString("en-IN")+'</p>').join("")||'<p class="muted">No customer activity yet.</p>';
}
async function customerWalletAction(){
 if(!billingCustomer)return;const amount=Number(window.prompt("Wallet top-up amount (₹):",""));if(!Number.isFinite(amount)||amount<=0)return;
 const {data,error}=await client.rpc("adjust_billing_customer_wallet",{p_restaurant_id:rid,p_customer_id:billingCustomer.id,p_amount_paise:Math.round(amount*100),p_type:"top_up",p_reference:"Billing POS wallet top-up"});
 if(error)throw error;billingCustomer.wallet_balance_paise=data;renderBillingCustomer();customerMessage("Wallet updated.");
}
async function customerLoyaltyAction(){
 if(!billingCustomer)return;const points=Number(window.prompt("Points to earn (positive) or redeem (negative):",""));if(!Number.isSafeInteger(points)||points===0)return;
 const {data,error}=await client.rpc("adjust_billing_customer_loyalty",{p_restaurant_id:rid,p_customer_id:billingCustomer.id,p_points:Math.abs(points),p_type:points>0?"earn":"redeem",p_reference:"Billing POS loyalty adjustment"});
 if(error)throw error;billingCustomer.loyalty_points=data;renderBillingCustomer();customerMessage("Loyalty points updated.");
}
async function customerCreditAction(){
 if(!billingCustomer)return;const amount=Number(window.prompt("Credit charge (positive ₹) or customer payment (negative ₹):",""));if(!Number.isFinite(amount)||amount===0)return;
 const {data,error}=await client.rpc("record_billing_customer_credit",{p_restaurant_id:rid,p_customer_id:billingCustomer.id,p_amount_paise:Math.round(Math.abs(amount)*100),p_entry_type:amount>0?"charge":"payment",p_reference:"Billing POS customer account",p_description:"Customer account transaction"});
 if(error)throw error;customerMessage("Customer outstanding balance: "+money(data.outstanding_paise));await loadCustomerStatement();
}

async function persistSavedBill(state){
 if(!cart.length){msg("Add items before saving a bill.",true);return;}
 const items=cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,price_paise:x.price_paise}));
 const {data,error}=await client.rpc("save_billing_bill",{p_restaurant_id:rid,p_id:null,p_bill_name:window.prompt("Name this bill:",state==="held"?"Held bill":"Draft bill")|| (state==="held"?"Held bill":"Draft bill"),p_order_type:orderType,p_table_id:orderType==="dine_in"?$("[data-billing-table]").value||null:null,p_customer_id:billingCustomer?.id||null,p_customer_name:billingCustomer?.full_name||"",p_customer_phone:billingCustomer?.phone||"",p_notes:$("[name=billing_notes]")?.value||"",p_items:items,p_state:state});
 if(error){msg("Could not save bill: "+error.message,true);return;}await loadSavedBills();msg(state==="held"?"Bill held successfully.":"Draft bill saved.");
}

async function editBillingItem(itemId,quantity,instructions,cancel=false){
 const {error}=await client.rpc("update_billing_order_item",{p_restaurant_id:rid,p_order_item_id:itemId,p_quantity:quantity,p_special_instructions:instructions||"",p_cancel:cancel});
 if(error)throw error;await refresh();if(selected){selected=orders.find(x=>x.id===selected.id)||null;if(selected)renderItems();}
}
async function cancelBillingOrder(orderId){
 const reason=window.prompt("Reason for cancellation:","Customer request");if(reason===null)return;
 const {error}=await client.rpc("cancel_billing_order",{p_restaurant_id:rid,p_order_id:orderId,p_reason:reason});
 if(error)throw error;await refresh();msg("Order cancelled and kitchen notified.");
}
async function transferBillingOrder(orderId){
 const table=window.prompt("Enter target table UUID, or leave blank to unassign the table:","");if(table===null)return;
 const cashier=window.prompt("Enter target cashier user UUID (optional):","");if(cashier===null)return;
 const {error}=await client.rpc("transfer_billing_order",{p_restaurant_id:rid,p_order_id:orderId,p_target_table_id:table.trim()||null,p_target_cashier_id:cashier.trim()||null});
 if(error)throw error;await refresh();msg("Bill transferred.");
}
async function mergeBillingOrder(orderId){
 const candidates=orders.filter(x=>x.id!==orderId&&!["completed","cancelled","voided"].includes(x.status));
 const choice=window.prompt("Enter the order number to merge into this bill:\n"+candidates.map(x=>x.order_number).join(", "));if(!choice)return;
 const target=candidates.find(x=>String(x.order_number)===choice.trim());if(!target)throw new Error("Target open bill not found.");
 const {error}=await client.rpc("merge_billing_orders",{p_restaurant_id:rid,p_target_order_id:target.id,p_source_order_id:orderId});
 if(error)throw error;await refresh();msg("Bills merged into order #"+target.order_number+".");
}
async function splitBillingOrder(orderId){
 const source=orders.find(x=>x.id===orderId);if(!source)return;
 const item=activeItems(source).find(x=>x.status!=="cancelled");if(!item)throw new Error("No active item available to split.");
 const quantity=Number(window.prompt("Quantity to move for "+item.item_name+" (max "+item.quantity+"):",String(item.quantity)));
 if(!Number.isInteger(quantity)||quantity<1||quantity>item.quantity)return;
 const {data,error}=await client.rpc("split_billing_order",{p_restaurant_id:rid,p_source_order_id:orderId,p_item_quantities:[{item_id:item.id,quantity}]});
 if(error)throw error;await refresh();msg("Split bill created: "+data);
}
async function reopenBillingOrder(orderId){
 if(!window.confirm("Reopen this completed bill? Only bills without recorded payments can be reopened."))return;
 const {error}=await client.rpc("reopen_billing_order",{p_restaurant_id:rid,p_order_id:orderId});
 if(error)throw error;await refresh();msg("Bill reopened.");
}

async function loadSavedBills(){
 const el=$("[data-saved-bills]");if(!el)return;
 const {data,error}=await client.from("billing_saved_bills").select("id,bill_name,order_type,customer_id,customer_name,customer_phone,items,state,updated_at").eq("restaurant_id",rid).order("updated_at",{ascending:false}).limit(50);
 if(error){el.innerHTML='<p class="muted">Saved bills unavailable: '+esc(error.message)+'</p>';return;}
 savedBills=data||[];el.innerHTML=savedBills.map(b=>'<article class="saved-bill"><strong>'+esc(b.bill_name)+'</strong><span>'+esc(b.order_type)+' · '+(b.items||[]).length+' lines · '+esc(b.state)+'</span><button type="button" data-resume-bill="'+b.id+'">Resume</button><button type="button" class="secondary" data-delete-bill="'+b.id+'">Delete</button></article>').join("")||'<p class="muted">No held or draft bills.</p>';
 el.querySelectorAll("[data-resume-bill]").forEach(b=>b.onclick=async()=>{const draft=savedBills.find(x=>x.id===b.dataset.resumeBill);if(!draft)return;if(draft.customer_id){const customer=await client.from("billing_customers").select("id,full_name,phone,email,gstin,business_name,credit_limit_paise,wallet_balance_paise,loyalty_points").eq("restaurant_id",rid).eq("id",draft.customer_id).maybeSingle();billingCustomer=customer.data||null;}else billingCustomer=null;cart=(draft.items||[]).map(x=>({id:x.menu_item_id,name:menuItems.find(m=>m.id===x.menu_item_id)?.name||"Unavailable item",price_paise:Number(x.price_paise),quantity:Number(x.quantity)}));orderType=draft.order_type;root.querySelectorAll("[data-order-type]").forEach(x=>x.classList.toggle("active",x.dataset.orderType===orderType));$("[data-table-picker]").hidden=orderType!=="dine_in";renderBillingCustomer();renderCart();$("[data-billing-cart]").hidden=false;$("[data-menu-browser]").hidden=true;msg("Saved bill resumed. Verify item availability and prices before placing.");});
 el.querySelectorAll("[data-delete-bill]").forEach(b=>b.onclick=async()=>{const {error}=await client.from("billing_saved_bills").delete().eq("id",b.dataset.deleteBill).eq("restaurant_id",rid);if(error)msg(error.message,true);else loadSavedBills();});
}

function addMenuItemToCart(itemId){
 const item=menuItems.find(x=>x.id===itemId);if(!item)return;
 const line=cart.find(x=>x.id===item.id);
 if(line)line.quantity++;else cart.push({id:item.id,name:item.name,price_paise:item.price_paise,quantity:1});
 renderCart();
}
function foodBadge(item){const n=String(item.name||"").toLowerCase();if(item.is_vegetarian!==false)return '<span class="food-mark veg" title="Vegetarian" aria-label="Vegetarian">🌿</span>';if(/prawn|shrimp/.test(n))return '<span class="food-mark nonveg" title="Prawns" aria-label="Prawns">🦐</span>';if(/fish|fillet|surmai|rohu|pomfret|tilapia|salmon|tuna/.test(n))return '<span class="food-mark nonveg" title="Fish" aria-label="Fish">🐟</span>';if(/chicken/.test(n))return '<span class="food-mark nonveg" title="Chicken" aria-label="Chicken">🍗</span>';return '<span class="food-mark nonveg" title="Non-vegetarian" aria-label="Non-vegetarian">🍖</span>';}
function renderMenu(){
 const cats=$("[data-menu-categories]"),grid=$("[data-menu-grid]"),query=($("[data-menu-search]").value||"").trim().toLowerCase();
 cats.innerHTML='<button type="button" class="category-chip '+(activeCategory==="all"?"active":"")+'" data-category="all">✓ All</button>'+menuCategories.map(c=>'<button type="button" class="category-chip '+(activeCategory===c.id?"active":"")+'" data-category="'+c.id+'">'+esc(c.name)+'</button>').join("");
 cats.querySelectorAll("[data-category]").forEach(b=>b.onclick=()=>{activeCategory=b.dataset.category;renderMenu();});
 const rows=menuItems.filter(x=>x.is_available!==false&&(activeCategory==="all"||x.category_id===activeCategory)&&(!query||x.name.toLowerCase().includes(query)));
 grid.innerHTML=rows.map(x=>'<article class="menu-product" role="button" tabindex="0" aria-label="Add '+esc(x.name)+' to current order" data-menu-product="'+x.id+'">'+foodBadge(x)+'<div><h3>'+esc(x.name)+'</h3><div class="product-bottom"><span>'+money(x.price_paise)+'</span><button class="add-product" type="button" data-add-item="'+x.id+'" aria-label="Add '+esc(x.name)+'">+</button></div></div></article>').join("")||'<p class="muted">No matching menu items. Add menu items in Master POS first.</p>';
 grid.querySelectorAll("[data-menu-product]").forEach(card=>{
  card.addEventListener("click",()=>addMenuItemToCart(card.dataset.menuProduct));
  card.addEventListener("keydown",event=>{if(event.target!==card)return;if(event.key==="Enter"||event.key===" "){event.preventDefault();addMenuItemToCart(card.dataset.menuProduct);}});
 });
 grid.querySelectorAll("[data-add-item]").forEach(button=>button.addEventListener("click",event=>{event.stopPropagation();addMenuItemToCart(button.dataset.addItem);}));
}
function renderCart(){
 saveBillingCart();
 const placeButton=$("[data-create-billing-order]");if(placeButton)placeButton.textContent=editingOrderId?"Add Items to Existing Bill":"Place Order • Send KOT";
 const el=$("[data-cart-lines]");el.innerHTML=cart.map(x=>'<div class="cart-line"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+'</small></span><span class="qty-controls"><button type="button" data-minus="'+x.id+'">−</button><b>'+x.quantity+'</b><button type="button" data-plus="'+x.id+'">+</button></span><strong>'+money(x.quantity*x.price_paise)+'</strong></div>').join("")||'<p class="cart-empty">Add items to start a bill.</p>';
 el.querySelectorAll("[data-minus]").forEach(b=>b.onclick=()=>{const x=cart.find(x=>x.id===b.dataset.minus);if(x){x.quantity--;if(x.quantity<=0)cart=cart.filter(y=>y.id!==x.id);renderCart();}});
 el.querySelectorAll("[data-plus]").forEach(b=>b.onclick=()=>{const x=cart.find(x=>x.id===b.dataset.plus);if(x)x.quantity++;renderCart();});
 const count=cart.reduce((n,x)=>n+x.quantity,0),total=cart.reduce((n,x)=>n+x.quantity*x.price_paise,0);
 const taxMode=$("[data-cart-tax-mode]")?.value||"none",taxRate=taxMode==="none"?0:Number($("[data-cart-tax-rate]")?.value||0),tax=Math.round(total*taxRate/100),cgst=Math.floor(tax/2),sgst=tax-cgst;
 if($("[data-cart-cgst-row]"))$("[data-cart-cgst-row]").hidden=taxMode!=="cgst_sgst";if($("[data-cart-sgst-row]"))$("[data-cart-sgst-row]").hidden=taxMode!=="cgst_sgst";if($("[data-cart-igst-row]"))$("[data-cart-igst-row]").hidden=taxMode!=="igst";
 if($("[data-cart-cgst]"))$("[data-cart-cgst]").textContent=money(cgst);if($("[data-cart-sgst]"))$("[data-cart-sgst]").textContent=money(sgst);if($("[data-cart-igst]"))$("[data-cart-igst]").textContent=money(tax);
 $("[data-cart-count]").textContent=count;
 if($("[data-cart-count-label]"))$("[data-cart-count-label]").textContent=count+" items";
 $("[data-cart-subtotal]").textContent=money(total);
 if($("[data-cart-total]"))$("[data-cart-total]").textContent=money(total+tax);
 const place=$("[data-create-billing-order]");if(place)place.disabled=count===0||(orderType==="dine_in"&&!$("[data-billing-table]").value);
 const empty=$("[data-table-empty]");if(empty)empty.hidden=tables.length>0;
}
async function loadPrinterSettings(){
 const {data,error}=await client.from("web_pos_settings").select("printer_name,receipt_paper_width,auto_print_receipt,print_receipt_logo").eq("restaurant_id",rid).maybeSingle();
 if(error){console.warn("Printer settings unavailable; using browser defaults.",error);return;}
 printerSettings={...printerSettings,...(data||{})};
}
function applyReceiptPrintSettings(){
 const width=printerSettings.receipt_paper_width||"80mm";
 let style=document.getElementById("funtastik-receipt-print-style");
 if(!style){style=document.createElement("style");style.id="funtastik-receipt-print-style";document.head.appendChild(style);}
 style.textContent=width==="a4"?"@page{size:A4;margin:12mm}#receipt-print-content{width:100%;max-width:100%;margin:0 auto}": "@page{size:"+width+" auto;margin:3mm}#receipt-print-content{width:"+width+";max-width:"+width+";margin:0 auto;padding:3mm;font-size:12px}";
}
let lastReceipt=null,webPrinter={transport:localStorage.getItem("funtastik_web_printer_transport")||"browser",name:localStorage.getItem("funtastik_web_printer_name")||"",device:null,characteristic:null,usbDevice:null,usbEndpoint:null};
const escpos={init:[27,64],alignCenter:[27,97,1],alignLeft:[27,97,0],boldOn:[27,69,1],boldOff:[27,69,0],feed:[10,10,10],cut:[29,86,66,0]};
function receiptBytes(r){
 const out=[...escpos.init],width=(printerSettings.receipt_paper_width||"80mm")==="58mm"?32:48;
 const line=s=>{let v=String(s??"").normalize("NFKD").replace(/[\\u0300-\\u036f]/g,"").replace(/[^\\x20-\\x7E]/g," ");while(v.length>width){out.push(...v.slice(0,width).split("").map(x=>x.charCodeAt(0)),10);v=v.slice(width);}out.push(...v.split("").map(x=>x.charCodeAt(0)),10);};
 const rule=()=>line("-".repeat(width));
 out.push(...escpos.alignCenter,...escpos.boldOn);line(root.dataset.restaurantName||"Restaurant");out.push(...escpos.boldOff,...escpos.alignLeft);rule();
 line("Order #"+(r.order.order_number??""));line(String(r.order.order_type||"takeaway").replace("_"," ").toUpperCase());line(r.order.dining_tables?.name||"Takeaway / Delivery");if(r.order.customer_name)line("Customer: "+r.order.customer_name);line(new Date().toLocaleString("en-IN"));rule();
 for(const item of r.items||[])line(String(item.quantity)+" x "+item.item_name+"  "+money(Number(item.quantity)*Number(item.unit_price_paise)));
 rule();line("Subtotal: "+money(r.totals.sub));line("Discount: -"+money(r.totals.discount));line("Tax: "+money(r.totals.tax));out.push(...escpos.boldOn);line("TOTAL: "+money(r.totals.total));out.push(...escpos.boldOff);rule();
 for(const p of r.paymentMethods||[])line(String(p.method).toUpperCase()+": "+money(p.amount_paise));
 if(r.reference)line("Checkout: "+r.reference);out.push(...escpos.alignCenter);line("Thank you! Visit again.");out.push(...escpos.alignLeft,...escpos.feed,...escpos.cut);return new Uint8Array(out);
}
function printerStatus(s){const el=$("[data-web-printer-status]");if(el){el.textContent=s;el.hidden=false;}}
function saveWebPrinter(){webPrinter.transport=$("[data-web-printer-transport]").value;localStorage.setItem("funtastik_web_printer_transport",webPrinter.transport);localStorage.setItem("funtastik_web_printer_name",webPrinter.name||"");}
async function connectQzPrinter(){
 if(!window.qz)throw new Error("Install QZ Tray on this Windows PC and keep it running. Then reload this page.");
 if(!qz.websocket.isActive())await qz.websocket.connect();
 const printers=await qz.printers.find();
 if(!printers||!printers.length)throw new Error("No printer found. Install the thermal printer in Windows first.");
 let wanted=printers.includes(webPrinter.name)?webPrinter.name:"";
 if(!wanted){const choice=window.prompt("Available Windows printers:\\n"+printers.map((p,i)=>(i+1)+". "+p).join("\\n")+"\\n\\nEnter the exact printer name:",printers[0]);if(choice===null)throw new Error("Printer selection cancelled.");wanted=choice.trim();}
 if(!printers.includes(wanted))throw new Error("Choose an exact printer name from the installed Windows printer list.");
 webPrinter.name=wanted;
 if(!webPrinter.name)throw new Error("Select an installed Windows printer.");
 localStorage.setItem("funtastik_web_printer_name",webPrinter.name);printerStatus("Connected to Windows printer: "+webPrinter.name);
}
async function connectUsbPrinter(){
 if(!navigator.usb)throw new Error("WebUSB is unavailable. Use Chrome/Edge on HTTPS, or QZ Tray on Windows.");
 const device=await navigator.usb.requestDevice({filters:[]});await device.open();
 if(device.configuration===null)await device.selectConfiguration(1);
 const iface=device.configuration.interfaces.find(x=>x.alternate.endpoints.some(e=>e.direction==="out"));
 if(!iface)throw new Error("No USB print output endpoint was found.");
 await device.claimInterface(iface.interfaceNumber);
 const endpoint=iface.alternate.endpoints.find(e=>e.direction==="out");
 webPrinter.usbDevice=device;webPrinter.usbEndpoint=endpoint.endpointNumber;webPrinter.name=device.productName||"USB thermal printer";localStorage.setItem("funtastik_web_printer_name",webPrinter.name);
 printerStatus("USB printer connected: "+webPrinter.name);
}
async function connectBlePrinter(){
 if(!navigator.bluetooth)throw new Error("Web Bluetooth is unavailable in this browser. Use Chrome on Android with a BLE ESC/POS printer.");
 const device=await navigator.bluetooth.requestDevice({acceptAllDevices:true,optionalServices:["6e400001-b5a3-f393-e0a9-e50e24dcca9e"]});
 const server=await device.gatt.connect(),service=await server.getPrimaryService("6e400001-b5a3-f393-e0a9-e50e24dcca9e");
 webPrinter.characteristic=await service.getCharacteristic("6e400002-b5a3-f393-e0a9-e50e24dcca9e");webPrinter.device=device;webPrinter.name=device.name||"BLE printer";localStorage.setItem("funtastik_web_printer_name",webPrinter.name);
 printerStatus("BLE printer connected: "+webPrinter.name+" (Nordic UART compatible)");
}
async function sendThermal(bytes){
 if(webPrinter.transport==="qz"){
  await connectQzPrinter();const config=qz.configs.create(webPrinter.name,{encoding:"ISO-8859-1",copies:1});
  const binary=Array.from(bytes).map(x=>String.fromCharCode(x)).join("");
  await qz.print(config,[{type:"raw",format:"command",data:binary}]);return;
 }
 if(webPrinter.transport==="usb"){
  if(!webPrinter.usbDevice?.opened)await connectUsbPrinter();
  for(let i=0;i<bytes.length;i+=1024)await webPrinter.usbDevice.transferOut(webPrinter.usbEndpoint,bytes.slice(i,i+1024));return;
 }
 if(webPrinter.transport==="ble"){
  if(!webPrinter.characteristic)await connectBlePrinter();
  for(let i=0;i<bytes.length;i+=webPrinter.characteristic.properties.writeWithoutResponse?180:20){
   const chunk=bytes.slice(i,i+(webPrinter.characteristic.properties.writeWithoutResponse?180:20));
   if(webPrinter.characteristic.properties.writeWithoutResponse)await webPrinter.characteristic.writeValueWithoutResponse(chunk);
   else await webPrinter.characteristic.writeValue(chunk);
  }return;
 }
 throw new Error("Choose a direct printer connection first.");
}
async function printReceipt(){
 if(!lastReceipt){applyReceiptPrintSettings();window.print();return;}
 if(webPrinter.transport==="browser"){applyReceiptPrintSettings();window.print();return;}
 try{printerStatus("Sending receipt to printer…");await sendThermal(receiptBytes(lastReceipt));printerStatus("Receipt data sent to "+(webPrinter.name||"printer")+". Check the paper output.");}
 catch(e){printerStatus("Direct print failed: "+(e.message||e));msg("Direct thermal print failed. Use browser print as a fallback.",true);}
}
async function testThermalPrinter(){
 const sample={order:{order_number:"TEST",dining_tables:{name:"Printer test"}},totals:{sub:100,discount:0,tax:5,total:105},paymentMethods:[{method:"cash",amount_paise:105}],reference:"TEST-PRINT"};
 await sendThermal(receiptBytes(sample));printerStatus("Test ticket sent. Verify the physical print.");
}
async function loadMenu(){
 const [m,c,t]=await Promise.all([
 client.from("menu_items").select("id,name,price_paise,category_id,is_available,is_vegetarian").eq("restaurant_id",rid).eq("is_available",true).order("sort_order"),
 client.from("menu_categories").select("id,name,sort_order").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("dining_tables").select("id,name,status,section,capacity,sort_order").eq("restaurant_id",rid).order("sort_order")]);
 if(m.error)throw m.error;if(c.error)throw c.error;if(t.error)throw t.error;
 menuItems=m.data||[];menuCategories=c.data||[];tables=t.data||[];
 $("[data-billing-table]").innerHTML='<option value="">Takeaway / no table</option>'+tables.filter(x=>x.status==="available").map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
 renderMenu();renderCart();renderTableManagement();
}

function renderTableManagement(){
 const el=$("[data-billing-table-grid]");if(!el)return;
 const active=orders.filter(o=>["submitted","accepted","preparing","ready","served"].includes(o.status));
 let selection=el.parentElement.querySelector("[data-billing-table-selection]");
 if(!selection){selection=document.createElement("div");selection.dataset.billingTableSelection="";selection.className="billing-table-selection";selection.style.cssText="margin-top:14px;padding:14px;border:1px solid var(--line);border-radius:12px;background:var(--panel)";el.after(selection);}
 el.innerHTML=tables.map(t=>{
  const related=active.filter(o=>o.table_id===t.id),status=related.length?"occupied":String(t.status||"available").toLowerCase();
  return '<button type="button" class="billing-table-card" style="display:flex;width:100%;min-height:104px;flex-direction:column;align-items:flex-start;justify-content:center;gap:5px;text-align:left;cursor:pointer;touch-action:manipulation;font:inherit" data-table-id="'+t.id+'" data-status="'+esc(status)+'" aria-label="Select '+esc(t.name)+', '+esc(status)+'" aria-pressed="false"><strong>'+esc(t.name)+'</strong><small>'+esc(t.section||"Main")+' · '+Number(t.capacity||0)+' seats</small><small>Status: '+esc(status)+'</small>'+(related.length?'<small>'+related.length+' active order(s)</small>':'<small>Select for dine-in order</small>')+'</button>';
 }).join("")||'<p class="muted">No tables configured yet. Add tables in Master POS.</p>';
 el.querySelectorAll("[data-table-id]").forEach(card=>card.addEventListener("click",()=>{
  const table=tables.find(t=>t.id===card.dataset.tableId);if(!table)return;
  const related=active.filter(o=>o.table_id===table.id);
  el.querySelectorAll("[data-table-id]").forEach(x=>x.setAttribute("aria-pressed",String(x===card)));
  if(!related.length&&String(table.status||"available").toLowerCase()!=="available"){
   selection.hidden=false;selection.textContent=table.name+" is "+String(table.status||"unavailable").toLowerCase()+". This table cannot be selected for a new dine-in order right now.";return;
  }
  if(related.length){
   openTableCheckout(table,related);
   selection.scrollIntoView({behavior:"smooth",block:"nearest"});
   return;
  }
  selectedTableOrders=[];selectedTableName="";selected=null;paymentMethods=[];
  const picker=$("[data-billing-table]");if(picker)picker.value=table.id;
  orderType="dine_in";
  root.querySelectorAll("[data-order-type]").forEach(x=>x.classList.toggle("active",x.dataset.orderType==="dine_in"));
  $("[data-table-picker]").hidden=false;
  const menuTab=$("[data-billing-tab=menu]");if(menuTab)menuTab.click();
  setBillingView("menu");
  msg(table.name+" selected for a new dine-in order. Choose menu items to continue.");
 }));
 selection.hidden=true;
}
async function openTableCheckout(table,related){
 selectedTableOrders=related.slice();selectedTableName=table.name;editingOrderId=null;
 const allItems=related.flatMap(o=>activeItems(o).map(item=>({...item,source_order_number:o.order_number})));
 selected={id:null,order_number:"Table "+table.name,table_id:table.id,order_type:"dine_in",dining_tables:{name:table.name},customer_name:"",customer_id:null,paid_paise:0,discount_paise:0,tax_mode:related[0]?.tax_mode||"none",tax_rate:Number(related[0]?.tax_rate||0),restaurant_order_items:allItems,status:"table_checkout"};
 const actions=$("[data-order-management-actions]");if(actions){actions.hidden=false;actions.querySelectorAll("[data-bill-action]").forEach(b=>b.disabled=true);}
 $("[data-selected-order]").hidden=false;$("[data-selected-title]").textContent=table.name+" · Combined table bill ("+related.length+" active orders)";
 $("[name=discount]").value="0";$("[name=tax_mode]").value=selected.tax_mode;$("[name=tax_rate]").value=selected.tax_rate;
 paymentMethods=[{method:"cash",amount_paise:0}];renderOrders();renderItems();
 const due=taxAndTotal().total;paymentMethods[0].amount_paise=due;renderPayments();
 $("[data-existing-orders]").hidden=false;$("[data-menu-browser]").hidden=true;$("[data-billing-cart]").hidden=true;$("[data-billing-history-panel]").hidden=true;$("[data-billing-tables-panel]").hidden=false;
 $("[data-existing-orders]").scrollIntoView({behavior:"smooth",block:"start"});
 msg(table.name+" · Combined bill ready. Review all items, confirm the total received, then click Complete checkout to close every active order and release the table.");
}
async function reprintBillingOrder(orderId){
 const {data:order,error}=await client.from("restaurant_orders").select("id,order_number,order_type,customer_name,subtotal_paise,discount_paise,tax_paise,total_paise,dining_tables(name),restaurant_order_items(id,item_name,quantity,unit_price_paise,status,options,special_instructions)").eq("restaurant_id",rid).eq("id",orderId).single();
 if(error)throw error;
 const {data:payments}=await client.from("payment_transactions").select("method,amount_paise").eq("restaurant_id",rid).eq("order_id",orderId).in("status",["paid","partially_refunded"]);
 renderReceipt({order,items:activeItems(order),totals:{sub:order.subtotal_paise||0,discount:order.discount_paise||0,tax:order.tax_paise||0,total:order.total_paise||0},paymentMethods:payments||[],reference:""});
}
async function openHistoryCheckout(orderId){
 const {data:order,error}=await client.from("restaurant_orders").select("id,order_number,status,table_id,order_type,customer_id,customer_name,customer_phone,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_at,payment_status,paid_paise,dining_tables(name),restaurant_order_items(id,item_name,quantity,unit_price_paise,status,special_instructions,options)").eq("restaurant_id",rid).eq("id",orderId).single();
 if(error)throw error;
 if(["completed","cancelled","voided"].includes(order.status)&&order.payment_status==="paid")throw new Error("This bill is already settled.");
 const index=orders.findIndex(x=>x.id===order.id);if(index>=0)orders[index]=order;else orders.unshift(order);
 renderOrders();
 $("[data-billing-history-panel]").hidden=true;$("[data-billing-tables-panel]").hidden=true;
 $("[data-existing-orders]").hidden=false;$("[data-menu-browser]").hidden=true;$("[data-billing-cart]").hidden=true;
 await selectOrder(order.id);
 $("[data-existing-orders]").scrollIntoView({behavior:"smooth",block:"start"});
 msg("Review the outstanding amount, select the payment method, then click Complete checkout.");
}
async function loadOrderHistory(){
 const el=$("[data-billing-history-list]");if(!el)return;el.innerHTML='<p class="muted">Loading order history…</p>';
 const {data,error}=await client.from("restaurant_orders").select("id,order_number,status,table_id,order_type,subtotal_paise,discount_paise,tax_paise,total_paise,paid_paise,payment_status,created_at,dining_tables(name)").eq("restaurant_id",rid).order("created_at",{ascending:false}).limit(200);
 if(error){el.innerHTML='<p class="muted">Could not load order history: '+esc(error.message)+'</p>';return;}
 const rows=data||[];
 el.innerHTML='<div class="billing-history-row billing-history-heading"><strong>Order</strong><strong>Amount</strong><strong>Collect &amp; Close</strong><strong>Receipt</strong></div>'+rows.map(o=>{const total=Number(o.total_paise??o.subtotal_paise??0),paid=Number(o.paid_paise||0),unsettled=o.payment_status!=="paid"&&paid<total&&!["cancelled","voided"].includes(o.status);return '<article class="billing-history-row"><span><strong>Order #'+esc(o.order_number)+'</strong><small>'+esc(o.dining_tables?.name||o.order_type||"Takeaway")+' · '+esc(o.status)+' · '+new Date(o.created_at).toLocaleString('en-IN')+'</small></span><span><strong>'+money(total)+'</strong><small>'+ (unsettled?'Due: '+money(Math.max(0,total-paid)):'Paid / Closed')+'</small></span><span>'+(unsettled?'<button type="button" data-collect-close="'+o.id+'">Collect &amp; Close</button>':'<span class="muted">—</span>')+'</span><span><button type="button" class="secondary" data-reprint-order="'+o.id+'">Reprint</button></span></article>';}).join("")||'<p class="muted">No orders found.</p>';
 el.querySelectorAll("[data-collect-close]").forEach(b=>b.onclick=()=>openHistoryCheckout(b.dataset.collectClose).catch(e=>msg("Could not open payment: "+e.message,true)));
 el.querySelectorAll("[data-reprint-order]").forEach(b=>b.onclick=()=>reprintBillingOrder(b.dataset.reprintOrder).catch(e=>msg("Could not reprint bill: "+e.message,true)));
}
function setBillingView(view){
 const tablesView=view==="tables",historyView=view==="history";
 $("[data-billing-tables-panel]").hidden=!tablesView;$("[data-billing-history-panel]").hidden=!historyView;
 root.querySelectorAll("[data-billing-view]").forEach(b=>b.setAttribute("aria-pressed",String(b.dataset.billingView===view)));
 if(tablesView){renderTableManagement();$("[data-billing-tables-panel]").scrollIntoView({behavior:"smooth",block:"start"});}
 if(historyView){loadOrderHistory();$("[data-billing-history-panel]").scrollIntoView({behavior:"smooth",block:"start"});}
}
async function addItemsToExistingOrder(){
 if(!editingOrderId||!cart.length)throw new Error("Select an open bill and add items first.");
 const existing=orders.find(o=>o.id===editingOrderId);if(!existing||["completed","cancelled","voided"].includes(existing.status))throw new Error("This bill is no longer editable.");
 const key=crypto.randomUUID();
 const {error}=await client.rpc("add_items_to_billing_order",{p_restaurant_id:rid,p_order_id:existing.id,p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,special_instructions:""})),p_idempotency_key:key});
 if(error)throw error;
 cart=[];clearBillingCartStorage();editingOrderId=null;renderCart();await refresh();$("[data-billing-cart]").hidden=true;$("[data-menu-browser]").hidden=false;msg("Items added and updated KOT sent to Kitchen POS.");
}
async function createBillingOrder(){
 if(editingOrderId){const button=$("[data-create-billing-order]");button.disabled=true;try{await addItemsToExistingOrder();}catch(e){msg(e.message,true);}finally{button.disabled=false;}return;}
 if(!cart.length){msg("Add at least one menu item first.",true);return;}
 const button=$("[data-create-billing-order]");button.disabled=true;
 try{
  if(orderType==="dine_in"&&!$("[data-billing-table]").value)throw new Error("Select a table for dine-in orders.");
  msg("Step 1/4: Checking your sign-in…");
  const {data:userResult,error:userError}=await client.auth.getUser();if(userError||!userResult?.user)throw userError||new Error("Please sign in again.");
  msg("Step 2/4: Creating the order securely…");
  const keyName="funtastik_billing_order_pending_"+userResult.user.id+"_"+rid;
  let orderKey=localStorage.getItem(keyName);if(!orderKey){orderKey=crypto.randomUUID();localStorage.setItem(keyName,orderKey);}
  const {data:orderId,error}=await client.rpc("create_billing_order",{p_restaurant_id:rid,p_order_type:orderType,p_table_id:orderType==="dine_in"?$("[data-billing-table]").value:null,p_customer_id:billingCustomer?.id||null,p_customer_name:billingCustomer?.full_name||"",p_customer_phone:billingCustomer?.phone||"",p_notes:$("[name=billing_notes]")?.value||"",p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,special_instructions:""})),p_idempotency_key:orderKey});
  if(error)throw new Error("Order creation failed: "+error.message);
  const cartSubtotal=cart.reduce((n,x)=>n+x.quantity*x.price_paise,0),cartTaxMode=$("[data-cart-tax-mode]")?.value||"none",cartTaxRate=cartTaxMode==="none"?0:Number($("[data-cart-tax-rate]")?.value||0);
  const {error:taxError}=await client.rpc("set_billing_order_tax",{p_restaurant_id:rid,p_order_id:orderId,p_tax_mode:cartTaxMode,p_tax_rate:cartTaxRate});
  if(taxError)throw new Error("Order was created, but GST could not be saved: "+taxError.message+". Retry placing the order to apply the selected GST.");
  msg("Step 3/4: Confirming saved items and kitchen ticket…");
  const {data:placedOrder,error:loadError}=await client.from("restaurant_orders").select("id,order_number,status,table_id,order_type,source,customer_id,customer_name,customer_phone,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_at,dining_tables(name),restaurant_order_items(id,item_name,quantity,unit_price_paise,status,special_instructions,options)").eq("restaurant_id",rid).eq("id",orderId).single();
  if(loadError)throw new Error("Order was saved, but its confirmation could not be loaded: "+loadError.message);
  const lines=placedOrder.restaurant_order_items||[];
  const total=Number(placedOrder.total_paise||placedOrder.subtotal_paise||0);
  localStorage.removeItem(keyName);
  selected=null;orders.unshift(placedOrder);
  // Print a customer-facing order ticket for takeaway and delivery immediately after
  // both the order lines and the kitchen ticket have been durably created.
  if(orderType==="takeaway"||orderType==="delivery"||orderType==="counter"){
   const customerTicket={order:placedOrder,items:placedOrder.restaurant_order_items,totals:{sub:Number(placedOrder.subtotal_paise||total),discount:Number(placedOrder.discount_paise||0),tax:Number(placedOrder.tax_paise||0),total},paymentMethods:[],reference:""};
   renderReceipt(customerTicket);
   try{await printReceipt();}catch(printError){printerStatus("Order saved and sent to Kitchen POS, but customer ticket printing failed: "+(printError.message||printError));}
  }
  cart=[];clearBillingCartStorage();renderCart();renderOrders();$("[data-selected-order]").hidden=true;$("[data-existing-orders]").hidden=false;
  $("[data-billing-cart]").hidden=true;$("[data-menu-browser]").hidden=false;
  root.querySelectorAll("[data-billing-tab]").forEach(x=>x.classList.toggle("active",x.dataset.billingTab==="menu"));
  msg("Order placed and sent to kitchen. Payment can be collected after the meal.");
 }catch(error){msg(error.message||"Could not create billing order.",true);}
 finally{button.disabled=false;}
}
function renderOrders(){const el=$("[data-billing-orders]");el.innerHTML=orders.map(o=>'<button type="button" class="order-card '+(selected?.id===o.id?"selected":"")+'" data-order="'+o.id+'"><strong>Order #'+o.order_number+'</strong><span>'+esc(o.dining_tables?.name||({delivery:"Delivery",takeaway:"Takeaway",counter:"Counter"}[o.order_type]||"Dine In"))+' · '+esc(o.status)+'</span><b>'+money(subtotal(o))+'</b></button>').join("")||'<p class="muted">No orders awaiting payment.</p>';el.querySelectorAll("[data-order]").forEach(b=>b.onclick=()=>selectOrder(b.dataset.order));}
function renderItems(){
 const el=$("[data-billing-items]");
 el.innerHTML=activeItems(selected).map(x=>'<div class="line"><span><strong>'+esc(x.item_name)+'</strong><small>'+Number(x.quantity)+' × '+money(x.unit_price_paise)+'</small>'+(optionSummary(x.options)?'<small>Options: '+esc(optionSummary(x.options))+'</small>':'')+(x.special_instructions?'<small>Note: '+esc(x.special_instructions)+'</small>':'')+'</span><span><b>'+money(Math.round(Number(x.quantity)*x.unit_price_paise))+'</b><div class="actions"><button type="button" class="secondary" data-edit-line="'+x.id+'">Edit</button><button type="button" class="secondary" data-void-line="'+x.id+'">Void</button></div></span></div>').join("")||'<p class="muted">No billable items.</p>';
 el.querySelectorAll("[data-edit-line]").forEach(b=>b.onclick=async()=>{const item=activeItems(selected).find(x=>x.id===b.dataset.editLine);if(!item)return;const q=window.prompt("New quantity:",String(item.quantity));if(q===null)return;const qty=Number(q);const note=window.prompt("Special instructions:",item.special_instructions||"");if(note===null)return;try{await editBillingItem(item.id,qty,note);}catch(e){msg(e.message,true);}});
 el.querySelectorAll("[data-void-line]").forEach(b=>b.onclick=async()=>{if(!window.confirm("Void this item?"))return;try{await editBillingItem(b.dataset.voidLine,1,"",true);}catch(e){msg(e.message,true);}});
 updateTotals();
}
function updateTotals(){const t=taxAndTotal();$("[data-subtotal]").textContent=money(t.sub);$("[data-discount-total]").textContent="−"+money(t.discount);$("[data-tax-total]").textContent=money(t.tax);$("[data-grand-total]").textContent=money(t.total);$("[data-cgst-row]").hidden=$("[name=tax_mode]").value!=="cgst_sgst";$("[data-igst-row]").hidden=$("[name=tax_mode]").value!=="igst";if($("[data-cgst]"))$("[data-cgst]").textContent=money(Math.floor(t.tax/2));if($("[data-sgst]"))$("[data-sgst]").textContent=money(t.tax-Math.floor(t.tax/2));if($("[data-igst]"))$("[data-igst]").textContent=money(t.tax);renderPayments();}
function renderPayments(){const el=$("[data-payment-list]");if(!el)return;el.innerHTML=paymentMethods.map((p,i)=>'<div class="payment-row"><select data-method="'+i+'" aria-label="Payment method"><option value="cash" '+(p.method==="cash"?"selected":"")+'>Cash</option><option value="upi" '+(p.method==="upi"?"selected":"")+'>UPI</option><option value="card" '+(p.method==="card"?"selected":"")+'>Card</option><option value="other" '+(p.method==="other"?"selected":"")+'>Other</option></select><input data-amount="'+i+'" type="number" min="0" step="0.01" value="'+(p.amount_paise/100).toFixed(2)+'" aria-label="Payment amount in rupees"><button type="button" data-remove-payment="'+i+'">Remove</button></div>').join("");el.querySelectorAll("[data-method]").forEach(x=>x.onchange=()=>paymentMethods[Number(x.dataset.method)].method=x.value);el.querySelectorAll("[data-amount]").forEach(x=>x.oninput=()=>{paymentMethods[Number(x.dataset.amount)].amount_paise=Math.round(Number(x.value||0)*100);paymentBalance();});el.querySelectorAll("[data-remove-payment]").forEach(x=>x.onclick=()=>{paymentMethods.splice(Number(x.dataset.removePayment),1);renderPayments();});paymentBalance();}
function paymentBalance(){const allocated=paymentMethods.reduce((n,p)=>n+p.amount_paise,0),total=taxAndTotal().total,alreadyPaid=Number(selected?.paid_paise||0),due=Math.max(0,total-alreadyPaid);$("[data-payment-balance]").textContent=(allocated===due?"Exact outstanding balance allocated":allocated<due?"Still due after this payment: "+money(due-allocated):"Payment exceeds outstanding balance by "+money(allocated-due));$("[data-payment-balance]").dataset.error=allocated<=0||allocated>due?"true":"false";}
async function selectOrder(id){
 selected=orders.find(x=>x.id===id)||null;if(!selected)return;
 editingOrderId=null;const actions=$("[data-order-management-actions]");if(actions){actions.hidden=false;actions.querySelectorAll("[data-bill-action]").forEach(b=>b.disabled=["completed","cancelled","voided"].includes(selected.status));const reopen=actions.querySelector("[data-reopen-bill]");if(reopen)reopen.disabled=selected.status!=="completed";}
 $("[data-selected-order]").hidden=false;$("[data-selected-title]").textContent="Order #"+selected.order_number+" · "+(selected.dining_tables?.name||selected.order_type||"Takeaway");
 $("[name=discount]").value=(Number(selected.discount_paise||0)/100).toFixed(2);if(selected.customer_id){const customer=await client.from("billing_customers").select("id,full_name,phone,email,gstin,business_name,credit_limit_paise,discount_percent,wallet_balance_paise,loyalty_points").eq("restaurant_id",rid).eq("id",selected.customer_id).maybeSingle();billingCustomer=customer.data||null;renderBillingCustomer();}
 $("[name=tax_mode]").value=["none","cgst_sgst","igst"].includes(selected.tax_mode)?selected.tax_mode:"none";$("[name=tax_rate]").value=Number(selected.tax_rate||0);paymentMethods=[{method:"cash",amount_paise:Math.max(0,Number(selected.total_paise||subtotal(selected))-Number(selected.paid_paise||0))}];renderOrders();renderItems();renderPayments();msg("");
}
const refresh=window.serializePosRefresh?.(readWorkspace) || readWorkspace;
async function readWorkspace(){
 const {data,error}=await client.from("restaurant_orders").select("id,order_number,status,table_id,order_type,customer_id,customer_name,customer_phone,subtotal_paise,discount_paise,tax_paise,total_paise,service_charge_paise,paid_paise,payment_status,tax_mode,tax_rate,created_at,dining_tables(name),restaurant_order_items(id,item_name,quantity,unit_price_paise,status,special_instructions,options)").eq("restaurant_id",rid).in("status",["submitted","accepted","preparing","ready","served","completed"]).order("created_at",{ascending:true}).limit(100);
 if(error)throw error;orders=data||[];renderOrders();renderTableManagement();if(!selected)return;
 const previous=selectedTableOrders.length?selectedTableOrders:[selected];
 const current=orders.filter(o=>selectedTableOrders.length
   ? o.table_id===selected.table_id&&["submitted","accepted","preparing","ready","served"].includes(o.status)
   : o.id===selected.id);
 if(JSON.stringify(previous)!==JSON.stringify(current)){
  resetWorkspace();
  msg("Bill changed. Select the updated order or table before checkout.",true);
 }
}
function resetWorkspace(){selected=null;selectedTableOrders=[];selectedTableName="";paymentMethods=[];$("[data-selected-order]").hidden=true;renderOrders();}
async function init(){
 ({calculateBillingTotal}=await import("../web/pos/js/billing-calculation.js"));
 if(!client){msg("Account service unavailable.",true);return;}rid=root.dataset.restaurantId||"";if(!rid){msg(root.dataset.membershipSelectionRequired==="true"?"This account has multiple restaurant memberships. Select the restaurant in Master POS before opening Billing POS.":"No active restaurant is linked to this account yet. Billing menu data will appear after an existing restaurant membership is available.",true);return;}
 $("[data-menu-search]").addEventListener("input",renderMenu);$("[data-create-billing-order]").onclick=createBillingOrder;
 root.querySelectorAll("[data-billing-view]").forEach(b=>b.addEventListener("click",()=>setBillingView(b.dataset.billingView)));
 const historyRefresh=$("[data-refresh-history]");if(historyRefresh)historyRefresh.onclick=loadOrderHistory;
 const customerSearch=$("[data-customer-search]");if(customerSearch)customerSearch.addEventListener("input",()=>searchBillingCustomers().catch(e=>customerMessage(e.message,true)));
 const createCustomer=$("[data-create-customer]");if(createCustomer)createCustomer.onclick=()=>createBillingCustomer().catch(e=>customerMessage(e.message,true));
 const customerHistory=$("[data-customer-history-button]");if(customerHistory)customerHistory.onclick=loadCustomerStatement;
 const wallet=$("[data-customer-wallet]");if(wallet)wallet.onclick=()=>customerWalletAction().catch(e=>customerMessage(e.message,true));
 const loyalty=$("[data-customer-loyalty]");if(loyalty)loyalty.onclick=()=>customerLoyaltyAction().catch(e=>customerMessage(e.message,true));
 const credit=$("[data-customer-credit]");if(credit)credit.onclick=()=>customerCreditAction().catch(e=>customerMessage(e.message,true));
 const cancel=$("[data-cancel-bill]");if(cancel)cancel.onclick=()=>cancelBillingOrder(selected.id).catch(e=>msg(e.message,true));
 const transfer=$("[data-transfer-bill]");if(transfer)transfer.onclick=()=>transferBillingOrder(selected.id).catch(e=>msg(e.message,true));
 const merge=$("[data-merge-bill]");if(merge)merge.onclick=()=>mergeBillingOrder(selected.id).catch(e=>msg(e.message,true));
 const split=$("[data-split-bill]");if(split)split.onclick=()=>splitBillingOrder(selected.id).catch(e=>msg(e.message,true));
 const reopen=$("[data-reopen-bill]");if(reopen)reopen.onclick=()=>reopenBillingOrder(selected.id).catch(e=>msg(e.message,true));
 const editOrder=$("[data-edit-order]");if(editOrder)editOrder.onclick=()=>{if(!selected||["completed","cancelled","voided"].includes(selected.status))return;editingOrderId=selected.id;$("[data-billing-cart]").hidden=false;$("[data-menu-browser]").hidden=true;$("[data-existing-orders]").hidden=true;$("[data-create-billing-order]").textContent="Add Items to Existing Bill";msg("Add items to this open bill, then send the updated KOT.");};

 const hold=$("[data-hold-bill]");if(hold)hold.onclick=()=>persistSavedBill("held");
 const draft=$("[data-save-draft]");if(draft)draft.onclick=()=>persistSavedBill("draft");
 const showSaved=$("[data-show-saved-bills]");if(showSaved)showSaved.onclick=loadSavedBills;
 root.querySelectorAll("[data-order-type]").forEach(b=>b.onclick=()=>{orderType=b.dataset.orderType;root.querySelectorAll("[data-order-type]").forEach(x=>x.classList.toggle("active",x===b));$("[data-table-picker]").hidden=orderType!=="dine_in";$("[data-payment-note]").textContent=orderType==="dine_in"?"Payment can be collected after the meal.":"Payment can be recorded at the restaurant.";renderCart();});
 $("[data-billing-table]").addEventListener("change",renderCart);
 for(const selector of ["[data-cart-tax-mode]","[data-cart-tax-rate]"]){const control=$(selector);if(control)control.addEventListener("change",()=>{saveBillingCart();renderCart();});}
 root.querySelectorAll("[data-billing-tab]").forEach(b=>b.onclick=()=>{const cartMode=b.dataset.billingTab==="cart";$("[data-menu-browser]").hidden=cartMode;$("[data-billing-cart]").hidden=!cartMode;$("[data-existing-orders]").hidden=true;root.querySelectorAll("[data-billing-tab]").forEach(x=>x.classList.toggle("active",x===b));});
 restoreBillingCart();await loadPrinterSettings();await loadMenu();await loadSavedBills();renderBillingCustomer();
window.addEventListener("funtastik:workspace-refresh",()=>refresh().catch(e=>msg(e.message||"Realtime refresh failed.",true)));
$("[name=discount]").oninput=updateTotals;$("[name=tax_mode]").onchange=()=>{$("[name=tax_rate]").disabled=$("[name=tax_mode]").value==="none";updateTotals();};$("[name=tax_rate]").oninput=updateTotals;
$("[data-add-payment]").onclick=()=>{paymentMethods.push({method:"upi",amount_paise:0});renderPayments();};
$("[data-refresh-billing]").onclick=()=>refresh().then(()=>msg("Orders refreshed.")).catch(e=>msg(e.message,true));
$("[data-checkout]").onclick=async()=>{if(!selected){msg("Select an order first.",true);return;}const t=taxAndTotal();if(t.error){msg(t.error,true);return;}const due=Math.max(0,t.total-Number(selected.paid_paise||0)),allocated=paymentMethods.reduce((n,p)=>n+p.amount_paise,0);if(due<=0||paymentMethods.length===0||paymentMethods.some(p=>!Number.isSafeInteger(p.amount_paise)||p.amount_paise<=0)||allocated<=0||allocated>due){msg("Enter a payment greater than zero and no more than the outstanding balance.",true);return;}const orderId=selected.id,key=crypto.randomUUID();msg("Recording payment…");const checkoutArgs={p_restaurant_id:rid,p_discount_paise:t.discount,p_tax_mode:$("[name=tax_mode]").value,p_tax_rate:$("[name=tax_mode]").value==="none"?0:Number($("[name=tax_rate]").value),p_payments:paymentMethods.map(p=>({method:p.method,amount_paise:p.amount_paise})),p_idempotency_key:key};const {data,error}=selectedTableOrders.length?await client.rpc("complete_billing_table_checkout",{...checkoutArgs,p_table_id:selected.table_id}):await client.rpc("complete_billing_checkout",{...checkoutArgs,p_order_id:orderId});if(error){msg(error.message||"Payment failed.",true);return;}const receipt={order:selected,items:activeItems(selected),totals:t,paymentMethods:paymentMethods.map(x=>({...x})),reference:key,tableOrders:selectedTableOrders.map(o=>o.order_number)};renderReceipt(receipt);if(data?.status==="completed"){msg(selectedTableOrders.length?"Payment collected. "+selectedTableOrders.length+" orders closed and "+selectedTableName+" released.":"Bill fully paid and closed.");if(printerSettings.auto_print_receipt)printReceipt();selectedTableOrders=[];selectedTableName="";await refresh();resetWorkspace();}else{msg("Partial payment recorded. Remaining balance: "+money(Number(data?.due_paise||0)));await refresh();const refreshed=orders.find(o=>o.id===orderId);if(refreshed)await selectOrder(orderId);if(printerSettings.auto_print_receipt)printReceipt();}};
$("[data-print-receipt]").onclick=printReceipt;
 const transport=$("[data-web-printer-transport]");if(transport){transport.value=webPrinter.transport;transport.onchange=saveWebPrinter;}
 const connect=$("[data-web-printer-connect]");if(connect)connect.onclick=async()=>{try{saveWebPrinter();if(webPrinter.transport==="qz")await connectQzPrinter();else if(webPrinter.transport==="usb")await connectUsbPrinter();else if(webPrinter.transport==="ble")await connectBlePrinter();else printerStatus("Browser print dialog selected.");}catch(e){printerStatus(e.message||String(e));}};
 const test=$("[data-web-printer-test]");if(test)test.onclick=async()=>{try{await testThermalPrinter();}catch(e){printerStatus(e.message||String(e));}};
await refresh();}
function renderReceipt(r){lastReceipt=r;const shell=$("[data-receipt]"),el=$("[data-receipt-content]");if(!shell||!el)return;el.innerHTML='<h2 class="receipt-restaurant-name">'+esc(root.dataset.restaurantName||"Restaurant") +'</h2><h3>'+(r.paymentMethods?.length?'Tax Invoice / Receipt':'Customer Bill')+'</h3><p>'+(r.tableOrders?.length?'Table '+esc(r.order.dining_tables?.name||"")+' · Orders '+r.tableOrders.map(esc).join(", "):'Order #'+esc(r.order.order_number))+'</p><p>'+esc(String(r.order.order_type||"takeaway").replace("_"," ").toUpperCase())+' · '+esc(r.order.dining_tables?.name||"Takeaway / Delivery")+'</p>'+(r.order.customer_name?'<p>Customer: '+esc(r.order.customer_name)+'</p>':'')+'<hr>'+(r.items||[]).map(x=>'<p>'+(x.source_order_number?'Order #'+esc(x.source_order_number)+' · ':'')+Number(x.quantity)+' × '+esc(x.item_name)+' — '+money(Number(x.quantity)*Number(x.unit_price_paise))+'</p>').join("")+'<hr><p>Subtotal: '+money(r.totals.sub)+'</p><p>Discount: −'+money(r.totals.discount)+'</p><p>GST / Tax: '+money(r.totals.tax)+'</p><h2>Total: '+money(r.totals.total)+'</h2>'+(r.paymentMethods?.length?'<h3>Payments</h3>'+r.paymentMethods.map(p=>'<p>'+esc(p.method.toUpperCase())+': '+money(p.amount_paise)+'</p>').join(""):'')+(r.reference?'<small>Checkout ref: '+esc(r.reference)+'</small>':'');shell.hidden=false; shell.querySelectorAll("[data-preview-close]").forEach(button=>button.onclick=()=>{shell.hidden=true;});const print=$("[data-print-receipt]");if(print)print.onclick=()=>printReceipt();}
document.addEventListener("funtastik:workspace-ready",()=>init().catch(e=>msg(e.message||"Could not load billing workspace.",true)));if(root.dataset.restaurantId)init().catch(e=>msg(e.message||"Could not load billing workspace.",true));
})();