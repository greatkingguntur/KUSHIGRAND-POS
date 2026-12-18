(()=>{"use strict";
const root=document.querySelector("[data-pr4-accounting]");if(!root)return;
const page=document.querySelector('[data-pos-workspace="master"]'),cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=n=>"₹"+(Number(n||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});
const paise=v=>{const n=Number(v);if(!Number.isFinite(n)||n<=0)throw Error("Enter an amount greater than zero.");return Math.round(n*100);};
const key=()=>crypto.randomUUID(),$=s=>root.querySelector(s);
let rid="",role="",userId="",shift=null,drawers=[],categories=[],vendors=[];
function say(msg,error=false){const e=$("[data-pr4-msg]");e.hidden=false;e.textContent=msg;e.dataset.error=String(error);}
async function rpc(name,args){const {data,error}=await db.rpc(name,args);if(error)throw error;return data;}
function options(rows,label){return rows.map(x=>'<option value="'+esc(x.id)+'">'+esc(x[label])+'</option>').join("");}
function tableRows(rows,cols,empty){return rows.length?rows.map(r=>"<tr>"+cols.map(c=>"<td>"+c(r)+"</td>").join("")+"</tr>").join(""):'<tr><td colspan="8">'+empty+"</td></tr>";}
function render(){
root.innerHTML=`
<p class="notice" data-pr4-msg role="status" aria-live="polite" hidden></p>
<div class="grid">
<section class="panel"><h3>Cash register &amp; cashier shift</h3>
<form data-drawer-form><label>New drawer name<input name="name" maxlength="80" required></label><label>Location<input name="location" maxlength="160"></label><button>Create cash drawer</button></form>
<form data-open-form><label>Cash drawer<select name="drawer"><option value="">Select drawer</option>${options(drawers,"name")}</select></label><label>Opening float (₹)<input name="float" type="number" min="0" step=".01" value="0" required></label><button>Open my shift</button></form>
<div data-shift-summary class="notice">No open shift.</div>
<form data-movement-form><label>Movement<select name="direction"><option value="in">Cash in</option><option value="out">Cash out</option></select></label><label>Amount (₹)<input name="amount" type="number" min=".01" step=".01" required></label><label>Reason<input name="reason" maxlength="500" required></label><button>Record cash movement</button></form>
<form data-close-form><label>Counted closing cash (₹)<input name="counted" type="number" min="0" step=".01" required></label><label>Closing notes<input name="notes" maxlength="1000"></label><button>Close shift</button></form>
</section>
<section class="panel"><h3>Expense tracking &amp; accounts payable</h3>
<form data-category-form><label>New expense category<input name="name" maxlength="100" required></label><button>Add category</button></form>
<form data-expense-form><label>Category<select name="category"><option value="">Select category</option>${options(categories,"name")}</select></label><label>Supplier (optional)<select name="vendor"><option value="">No supplier</option>${options(vendors,"name")}</select></label><label>Description<input name="description" maxlength="500" required></label><label>Amount before GST (₹)<input name="amount" type="number" min=".01" step=".01" required></label><label>GST amount (₹)<input name="tax" type="number" min="0" step=".01" value="0"></label><label>Expense date<input name="date" type="date" required></label><label>Due date<input name="due" type="date"></label><button>Submit expense for approval</button></form>
<h4>Outstanding expenses</h4><div class="table-scroll"><table><thead><tr><th>Description</th><th>Supplier</th><th>Total</th><th>Outstanding</th><th>Due</th><th>Action</th></tr></thead><tbody data-expenses></tbody></table></div>
</section>
<section class="panel"><h3>Suppliers &amp; supplier bills</h3>
<form data-vendor-form><label>Supplier name<input name="name" maxlength="160" required></label><label>Contact name<input name="contact"></label><label>Phone<input name="phone"></label><label>Email<input name="email" type="email"></label><label>GSTIN<input name="gstin" maxlength="15"></label><button>Add supplier</button></form>
<form data-bill-form><label>Supplier<select name="vendor" required><option value="">Select supplier</option>${options(vendors,"name")}</select></label><label>Bill number<input name="number" maxlength="80" required></label><label>Bill date<input name="date" type="date" required></label><label>Due date<input name="due" type="date"></label><label>Subtotal (₹)<input name="subtotal" type="number" min="0" step=".01" required></label><label>GST (₹)<input name="tax" type="number" min="0" step=".01" value="0"></label><label>Notes<input name="notes"></label><button>Create supplier bill</button></form>
<div class="table-scroll"><table><thead><tr><th>Supplier</th><th>Bill</th><th>Total</th><th>Paid</th><th>Outstanding</th><th>Action</th></tr></thead><tbody data-bills></tbody></table></div>
</section>
<section class="panel"><h3>Financial reconciliation</h3><label>Report date<input type="date" data-report-date></label><button type="button" data-refresh>Refresh reports</button><div class="grid"><article class="panel"><h4>Completed sales</h4><strong data-sales>—</strong></article><article class="panel"><h4>Captured payments</h4><strong data-captured>—</strong></article><article class="panel"><h4>Expenses</h4><strong data-expense-total>—</strong></article><article class="panel"><h4>Cash variance</h4><strong data-variance>—</strong></article></div>
<h4>Payment-mode reconciliation</h4><div class="table-scroll"><table><thead><tr><th>Mode</th><th>Transactions</th><th>Captured</th></tr></thead><tbody data-modes></tbody></table></div>
<h4>GST summary</h4><div class="table-scroll"><table><thead><tr><th>Tax mode</th><th>Orders</th><th>Taxable</th><th>CGST</th><th>SGST</th><th>IGST</th><th>Total GST</th></tr></thead><tbody data-gst></tbody></table></div>
<h4>Customer outstanding balances</h4><div class="table-scroll"><table><thead><tr><th>Customer</th><th>Phone</th><th>Outstanding</th><th>Last activity</th></tr></thead><tbody data-customers></tbody></table></div>
<div class="actions"><button type="button" data-export>Export accounting CSV</button></div>
</section>
<section class="panel"><h3>Day-end financial closing</h3><p class="muted">Close a business date after reconciling collections, expenses, refunds and cashier variances. A dated snapshot is retained for audit.</p><form data-day-close><label>Business date<input name="date" type="date" required></label><label>Notes<input name="notes" maxlength="1000"></label><button>Close business day</button></form><div class="table-scroll"><table><thead><tr><th>Date</th><th>Status</th><th>Sales</th><th>Captured</th><th>Expenses</th><th>Closed at</th></tr></thead><tbody data-closings></tbody></table></div></section>
</div>`;
}
async function load(){
const today=new Date().toLocaleDateString("en-CA",{timeZone:"Asia/Kolkata"});$("[data-report-date]").value=today;
$('[data-day-close] [name=date]').value=today;
const results=await Promise.all([
db.from("billing_cash_drawers").select("id,name").eq("restaurant_id",rid).eq("is_active",true).order("name"),
db.from("billing_expense_categories").select("id,name").eq("restaurant_id",rid).eq("is_active",true).order("name"),
db.from("billing_vendors").select("id,name").eq("restaurant_id",rid).eq("is_active",true).order("name"),
db.from("billing_cashier_shifts").select("*").eq("restaurant_id",rid).eq("cashier_user_id",userId).eq("status","open").order("opened_at",{ascending:false}).limit(1)
]);for(const r of results)if(r.error)throw r.error;
drawers=results[0].data||[];categories=results[1].data||[];vendors=results[2].data||[];shift=results[3].data?.[0]||null;
render();const shiftBox=$("[data-shift-summary]");
shiftBox.textContent=shift?"Open shift · Expected cash "+money(shift.expected_cash_paise)+" · Opened "+new Date(shift.opened_at).toLocaleString():"No open shift. Open one before recording cash movements.";
$("[data-movement-form] button").disabled=!shift;$("[data-close-form] button").disabled=!shift;
await refreshReports();
}
async function refreshReports(){
const date=$("[data-report-date]").value;
const queries=await Promise.all([
db.from("billing_daily_financial_summary_v").select("*").eq("restaurant_id",rid).eq("business_date",date),
db.from("billing_payment_mode_reconciliation_v").select("*").eq("restaurant_id",rid).eq("business_date",date),
db.from("billing_gst_summary_v").select("*").eq("restaurant_id",rid).eq("business_date",date),
db.from("billing_customer_outstanding_v").select("*").eq("restaurant_id",rid).order("outstanding_paise",{ascending:false}).limit(200),
db.from("billing_expense_payables_v").select("*").eq("restaurant_id",rid).order("due_date",{ascending:true}).limit(100),
db.from("billing_vendor_bills").select("id,vendor_id,bill_number,total_paise,paid_paise,status").eq("restaurant_id",rid).in("status",["unpaid","partially_paid"]).limit(100),
db.from("billing_vendors").select("id,name").eq("restaurant_id",rid),
db.from("billing_day_closings").select("*").eq("restaurant_id",rid).order("business_date",{ascending:false}).limit(30),
db.from("billing_cashier_shifts").select("variance_paise").eq("restaurant_id",rid).eq("status","closed").gte("closed_at",date+"T00:00:00+05:30").lt("closed_at",(new Date(new Date(date+"T00:00:00+05:30").getTime()+86400000)).toISOString())
]);for(const r of queries)if(r.error)throw r.error;
const daily=queries[0].data?.[0]||{},modes=queries[1].data||[],gst=queries[2].data||[],customers=queries[3].data||[],expenses=queries[4].data||[],bills=queries[5].data||[],vendorMap=new Map((queries[6].data||[]).map(v=>[v.id,v.name])),closings=queries[7].data||[],variance=(queries[8].data||[]).reduce((n,x)=>n+Number(x.variance_paise||0),0);
const captured=modes.reduce((n,x)=>n+Number(x.captured_paise||0),0);
$("[data-sales]").textContent=money(daily.gross_sales_paise);$("[data-captured]").textContent=money(captured);$("[data-expense-total]").textContent=money(expenses.reduce((n,x)=>n+Number(x.total_paise||0),0));$("[data-variance]").textContent=money(variance);
$("[data-modes]").innerHTML=tableRows(modes,[x=>esc(x.method),x=>x.captured_transactions,x=>money(x.captured_paise)],"No captured payments for this date.");
$("[data-gst]").innerHTML=tableRows(gst,[x=>esc(x.tax_mode)+" · "+x.tax_rate+"%",x=>x.order_count,x=>money(x.taxable_paise),x=>money(x.cgst_paise),x=>money(x.sgst_paise),x=>money(x.igst_paise),x=>money(x.tax_paise)],"No completed GST orders for this date.");
$("[data-customers]").innerHTML=tableRows(customers,[x=>esc(x.customer_name),x=>esc(x.phone),x=>money(x.outstanding_paise),x=>esc(x.last_activity_at)],"No customer outstanding balances.");
$("[data-expenses]").innerHTML=expenses.map(x=>'<tr><td>'+esc(x.description)+'</td><td>'+esc(x.vendor_name||"—")+'</td><td>'+money(x.total_paise)+'</td><td>'+money(x.outstanding_paise)+'</td><td>'+esc(x.due_date||"—")+'</td><td>'+(["submitted","rejected"].includes(x.status)?'<button data-review="'+esc(x.expense_id)+'">Approve</button>':x.status==="approved"||x.status==="partially_paid"?'<button data-pay-expense="'+esc(x.expense_id)+'">Pay</button>':esc(x.status))+'</td></tr>').join("")||'<tr><td colspan="6">No outstanding expenses.</td></tr>';
$("[data-bills]").innerHTML=bills.map(x=>'<tr><td>'+esc(vendorMap.get(x.vendor_id)||"Supplier")+'</td><td>'+esc(x.bill_number)+'</td><td>'+money(x.total_paise)+'</td><td>'+money(x.paid_paise)+'</td><td>'+money(x.total_paise-x.paid_paise)+'</td><td><button data-pay-bill="'+esc(x.id)+'">Record payment</button></td></tr>').join("")||'<tr><td colspan="6">No supplier bills outstanding.</td></tr>';
$("[data-closings]").innerHTML=tableRows(closings,[x=>esc(x.business_date),x=>esc(x.status),x=>money(x.summary?.gross_sales_paise),x=>money(x.summary?.captured_payments_paise),x=>money(x.summary?.expenses_paise),x=>esc(x.closed_at)],"No day-end closings yet.");
}
function bind(){
$("[data-drawer-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("create_billing_cash_drawer",{p_restaurant_id:rid,p_name:fd.get("name"),p_location:fd.get("location")});say("Cash drawer created.");await load();}catch(x){say(x.message,true);}};
$("[data-open-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("open_billing_cashier_shift",{p_restaurant_id:rid,p_drawer_id:fd.get("drawer")||null,p_opening_float_paise:Math.round(Number(fd.get("float"))*100),p_idempotency_key:key()});say("Cashier shift opened.");await load();}catch(x){say(x.message,true);}};
$("[data-movement-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget),dir=fd.get("direction");await rpc("record_billing_cash_movement",{p_restaurant_id:rid,p_shift_id:shift.id,p_transaction_type:dir==="in"?"cash_in":"cash_out",p_direction:dir,p_amount_paise:paise(fd.get("amount")),p_description:fd.get("reason"),p_idempotency_key:key()});say("Cash movement recorded.");await load();}catch(x){say(x.message,true);}};
$("[data-close-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);const variance=await rpc("close_billing_cashier_shift",{p_restaurant_id:rid,p_shift_id:shift.id,p_counted_cash_paise:Math.round(Number(fd.get("counted"))*100),p_closing_notes:fd.get("notes")});say("Shift closed. Cash variance: "+money(variance));await load();}catch(x){say(x.message,true);}};
$("[data-category-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("create_billing_expense_category",{p_restaurant_id:rid,p_name:fd.get("name"),p_account_code:null});say("Expense category added.");await load();}catch(x){say(x.message,true);}};
$("[data-expense-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("create_billing_expense",{p_restaurant_id:rid,p_category_id:fd.get("category")||null,p_vendor_id:fd.get("vendor")||null,p_amount_paise:paise(fd.get("amount")),p_tax_paise:Math.round(Number(fd.get("tax")||0)*100),p_expense_date:fd.get("date"),p_due_date:fd.get("due")||null,p_description:fd.get("description"),p_payment_method:null});say("Expense submitted for approval.");e.currentTarget.reset();await load();}catch(x){say(x.message,true);}};
$("[data-vendor-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("create_billing_vendor",{p_restaurant_id:rid,p_name:fd.get("name"),p_contact_name:fd.get("contact"),p_phone:fd.get("phone"),p_email:fd.get("email"),p_gstin:fd.get("gstin")});say("Supplier created.");await load();}catch(x){say(x.message,true);}};
$("[data-bill-form]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("create_billing_vendor_bill",{p_restaurant_id:rid,p_vendor_id:fd.get("vendor"),p_bill_number:fd.get("number"),p_bill_date:fd.get("date"),p_due_date:fd.get("due")||null,p_subtotal_paise:Math.round(Number(fd.get("subtotal"))*100),p_tax_paise:Math.round(Number(fd.get("tax")||0)*100),p_notes:fd.get("notes")});say("Supplier bill recorded.");await load();}catch(x){say(x.message,true);}};
$("[data-day-close]").onsubmit=async e=>{e.preventDefault();try{const fd=new FormData(e.currentTarget);await rpc("close_billing_day",{p_restaurant_id:rid,p_business_date:fd.get("date"),p_notes:fd.get("notes")});say("Business day closed and snapshot saved.");await refreshReports();}catch(x){say(x.message,true);}};
$("[data-refresh]").onclick=()=>refreshReports().catch(x=>say(x.message,true));
root.addEventListener("click",async e=>{const review=e.target.closest("[data-review]"),pay=e.target.closest("[data-pay-expense]"),bill=e.target.closest("[data-pay-bill]");try{if(review){await rpc("review_billing_expense",{p_restaurant_id:rid,p_expense_id:review.dataset.review,p_approve:true});say("Expense approved.");}else if(pay){const amount=prompt("Payment amount in ₹");if(amount===null)return;const method=prompt("Payment mode: cash, upi, card, bank_transfer, other","upi");await rpc("pay_billing_expense",{p_restaurant_id:rid,p_expense_id:pay.dataset.payExpense,p_amount_paise:paise(amount),p_payment_method:method,p_payment_reference:""});say("Expense payment recorded.");}else if(bill){const row=(await db.from("billing_vendor_bills").select("vendor_id").eq("restaurant_id",rid).eq("id",bill.dataset.payBill).single());if(row.error)throw row.error;const amount=prompt("Payment amount in ₹");if(amount===null)return;const method=prompt("Payment mode: cash, upi, card, bank_transfer, other","upi");await rpc("record_billing_vendor_payment",{p_restaurant_id:rid,p_vendor_id:row.data.vendor_id,p_bill_id:bill.dataset.payBill,p_amount_paise:paise(amount),p_payment_method:method,p_payment_reference:"",p_idempotency_key:key()});say("Supplier payment recorded.");}await refreshReports();}catch(x){say(x.message,true);}});
$("[data-export]").onclick=()=>{const date=$("[data-report-date]").value,rows=[["Report","Value"],["Business date",date],["Sales",money($("[data-sales]").textContent)],["Captured payments",money($("[data-captured]").textContent)],["Expenses",money($("[data-expense-total]").textContent)],["Cash variance",money($("[data-variance]").textContent)],...Array.from($("[data-modes]").rows).map(r=>["Payment mode",r.innerText.replace(/\s+/g," ")])];const csv=rows.map(r=>r.map(v=>'"'+String(v??"").replace(/"/g,'""')+'"').join(",")).join("\r\n");const a=document.createElement("a"),url=URL.createObjectURL(new Blob([csv],{type:"text/csv"}));a.href=url;a.download="funtastik-accounting-"+date+".csv";a.click();URL.revokeObjectURL(url);};
}
async function mount(){rid=page?.dataset.restaurantId||"";role=page?.dataset.membershipRole||"";if(!db||!rid||!["owner","manager","cashier"].includes(role)){root.innerHTML='<p class="notice">Accounting access is available to restaurant owners, managers and cashiers.</p>';return;}const {data,error}=await db.auth.getUser();if(error||!data.user){root.innerHTML='<p class="notice">Sign in to access accounting.</p>';return;}userId=data.user.id;render();bind();try{await load();}catch(e){say(e.message||String(e),true);}}
document.addEventListener("funtastik:workspace-ready",()=>mount().catch(e=>say(e.message,true)));if(page?.dataset.restaurantId)mount().catch(e=>say(e.message,true));
})();