(function(){
"use strict";
const root=document.querySelector("[data-payroll]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=(v,c="INR")=>new Intl.NumberFormat("en-IN",{style:"currency",currency:c,maximumFractionDigits:2}).format(Number(v)||0);
const today=()=>new Date().toISOString().slice(0,10),monthStart=()=>today().slice(0,7)+"-01";
let user=null,restaurantId=null,role="",employees=[],runs=[],balances=[],selectedRun=null,reportRows=[];
function notice(message,kind="info"){const el=$("[data-message]");el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
function fail(error){console.error("Payroll UI:",error);notice(error?.message||String(error)||"Payroll request failed.", "error");}
function rowsHtml(rows,empty,cols){return rows.length?rows.join(""):'<tr><td class="payroll-empty" colspan="'+cols+'">'+esc(empty)+'</td></tr>';}
function status(value){return '<span class="payroll-status" data-status="'+esc(value)+'">'+esc(String(value||"draft").replaceAll("_"," "))+'</span>';}
function assertManager(){if(!["owner","manager"].includes(role))throw Error("Payroll management is restricted to owners and managers with payroll.manage permission.");}
async function loadEmployees(){
 const {data,error}=await client.from("payroll_employee_salary_profiles").select("*").eq("restaurant_id",restaurantId).order("employee_name");
 if(error)throw error;employees=data||[];renderEmployees();renderPaymentEmployeeOptions();
}
function renderEmployees(){
 const q=String($("[data-employee-search]").value||"").toLowerCase(),st=$("[data-employee-status]").value;
 const list=employees.filter(e=>(st==="all"||e.employment_status===st)&&[e.employee_name,e.employee_code,e.department,e.designation].some(v=>String(v||"").toLowerCase().includes(q)));
 $("[data-employees]").innerHTML=rowsHtml(list.map(e=>'<tr><td>'+esc(e.employee_code)+'</td><td>'+esc(e.employee_name)+'</td><td>'+esc(e.department||"—")+'</td><td>'+esc(e.designation||"—")+'</td><td>'+esc(e.salary_basis)+'</td><td>'+money(e.basic_salary,e.currency_code)+'</td><td>'+money(e.gross_salary,e.currency_code)+'</td><td>'+status(e.employment_status)+'</td><td><div class="payroll-actions"><button class="payroll-btn-secondary" data-edit-profile="'+e.id+'">Edit</button><button class="payroll-btn-secondary" data-status-profile="'+e.id+'">Change status</button></div></td></tr>'),"No employee salary profiles found.",9);
}
function renderPaymentEmployeeOptions(){
 const select=$("[data-payment-employees]");select.innerHTML=employees.filter(e=>e.employment_status!=="terminated").map(e=>'<option value="'+e.id+'">'+esc(e.employee_name)+' · '+esc(e.employee_code)+'</option>').join("");
}
async function loadAttendance(){
 const from=$("[data-attendance-from]").value||monthStart(),to=$("[data-attendance-to]").value||today();
 const {data,error}=await client.from("payroll_attendance_records").select("*").eq("restaurant_id",restaurantId).gte("attendance_date",from).lte("attendance_date",to).order("attendance_date",{ascending:false}).limit(500);
 if(error)throw error;
 $("[data-attendance]").innerHTML=rowsHtml((data||[]).map(a=>{const e=employees.find(x=>x.id===a.employee_salary_profile_id);return '<tr><td>'+esc(a.attendance_date)+'</td><td>'+esc(e?.employee_name||"Employee")+'</td><td>'+status(a.attendance_status)+'</td><td>'+esc(a.clock_in?new Date(a.clock_in).toLocaleTimeString():"—")+'</td><td>'+esc(a.clock_out?new Date(a.clock_out).toLocaleTimeString():"—")+'</td><td>'+a.late_minutes+'</td><td>'+a.overtime_minutes+'</td></tr>';}),"No attendance records in this date range.",7);
}
async function loadLeave(){
 const [leave,corr]=await Promise.all([
  client.from("payroll_leave_requests").select("*").eq("restaurant_id",restaurantId).eq("status","pending").order("created_at",{ascending:true}),
  client.from("payroll_attendance_corrections").select("*").eq("restaurant_id",restaurantId).eq("status","pending").order("created_at",{ascending:true})
 ]);
 if(leave.error)throw leave.error;if(corr.error)throw corr.error;
 $("[data-leave-requests]").innerHTML=rowsHtml((leave.data||[]).map(x=>{const e=employees.find(p=>p.id===x.employee_salary_profile_id);return '<tr><td>'+esc(e?.employee_name||"Employee")+'</td><td>'+esc(x.starts_on)+' – '+esc(x.ends_on)+'</td><td>'+x.day_units+'</td><td>'+(x.is_paid?"Yes":"No")+'</td><td>'+esc(x.reason)+'</td><td><div class="payroll-actions"><button data-leave-review="'+x.id+'" data-decision="approved">Approve</button><button class="payroll-btn-danger" data-leave-review="'+x.id+'" data-decision="rejected">Reject</button></div></td></tr>';}),"No pending leave requests.",6);
 $("[data-corrections]").innerHTML=rowsHtml((corr.data||[]).map(x=>{const a=employees.find(p=>p.id===x.employee_salary_profile_id);return '<tr><td>'+esc(a?.employee_name||"Employee")+'</td><td>'+esc(x.attendance_record_id)+'</td><td>'+esc(x.requested_clock_in||"—")+'</td><td>'+esc(x.requested_clock_out||"—")+'</td><td>'+esc(x.reason)+'</td><td><div class="payroll-actions"><button data-correction-review="'+x.id+'" data-decision="approved">Approve</button><button class="payroll-btn-danger" data-correction-review="'+x.id+'" data-decision="rejected">Reject</button></div></td></tr>';}),"No pending attendance corrections.",6);
}
async function loadRuns(){
 const [rr,ww]=await Promise.all([
  client.from("payroll_calculation_runs").select("*").eq("restaurant_id",restaurantId).order("period_start",{ascending:false}).limit(36),
  client.from("payroll_processing_workflows").select("payroll_run_id,workflow_status").eq("restaurant_id",restaurantId)
 ]);
 if(rr.error)throw rr.error;if(ww.error)throw ww.error;
 const states=new Map((ww.data||[]).map(w=>[w.payroll_run_id,w.workflow_status]));
 runs=(rr.data||[]).map(r=>({...r,workflow_status:states.get(r.id)||"draft"}));renderRuns();renderRecentRuns();renderPaymentRunOptions();
}
function runCells(r){return '<td>'+esc(r.period_start)+' – '+esc(r.period_end)+'</td><td>'+r.employee_count+'</td><td>'+money(r.gross_total)+'</td><td>'+money(r.deduction_total)+'</td><td>'+money(r.net_total)+'</td>';}
function renderRecentRuns(){$("[data-recent-runs]").innerHTML=rowsHtml(runs.slice(0,6).map(r=>'<tr>'+runCells(r)+'<td>'+status(r.workflow_status)+'</td></tr>'),"No payroll runs generated yet.",6);}
function renderRuns(){
 $("[data-runs]").innerHTML=rowsHtml(runs.map(r=>'<tr>'+runCells(r)+'<td>'+status(r.status)+'</td><td>'+status(r.workflow_status)+'</td><td><div class="payroll-actions"><button class="payroll-btn-secondary" data-select-run="'+r.id+'">Review</button>'+ (r.status==="draft"||r.status==="validated" ? '<button data-validate-run="'+r.id+'">Validate</button>':'')+(["draft","reopened","rejected"].includes(r.workflow_status)&&r.status==="validated" ? '<button data-submit-run="'+r.id+'">Submit</button>':'')+(r.workflow_status==="submitted" ? '<button data-review-run="'+r.id+'" data-approve="true">Approve</button><button class="payroll-btn-danger" data-review-run="'+r.id+'" data-approve="false">Reject</button>':'')+(r.workflow_status==="approved" ? '<button data-lock-run="'+r.id+'">Lock</button>':'')+'</div></td></tr>'),"No payroll runs found.",8);
}
function renderPaymentRunOptions(){
 const s=$("[data-payment-runs]"),valid=runs.filter(r=>r.workflow_status==="locked");
 s.innerHTML=valid.map(r=>'<option value="'+r.id+'">'+esc(r.period_start)+' – '+esc(r.period_end)+' · '+money(r.net_total)+'</option>').join("");
 if(!valid.length)s.innerHTML='<option value="">No locked payroll runs</option>';
}
async function selectRun(id){
 selectedRun=runs.find(r=>r.id===id);if(!selectedRun)return;
 $("[data-selected-run-label]").textContent=selectedRun.period_start+" – "+selectedRun.period_end+" · "+selectedRun.employee_count+" employees · "+status(selectedRun.workflow_status);
 const {data,error}=await client.from("payroll_employee_salary_breakdown").select("*").eq("restaurant_id",restaurantId).eq("payroll_run_id",id).order("employee_name");
 if(error)throw error;
 $("[data-breakdown]").innerHTML=rowsHtml((data||[]).map(x=>'<tr><td>'+esc(x.employee_name)+' · '+esc(x.employee_code)+'</td><td>'+x.present_days+'</td><td>'+x.unpaid_days+'</td><td>'+money(x.basic_earned,x.currency_code)+'</td><td>'+money(x.component_earnings,x.currency_code)+'</td><td>'+money(x.overtime_earnings,x.currency_code)+'</td><td>'+money(x.gross_pay,x.currency_code)+'</td><td>'+money(x.total_deductions,x.currency_code)+'</td><td>'+money(x.net_pay,x.currency_code)+'</td></tr>'),"No calculation lines in this run.",9);
}
async function loadBalances(){
 const {data,error}=await client.from("payroll_salary_payment_balances").select("*").eq("restaurant_id",restaurantId).order("period_start",{ascending:false}).limit(500);
 if(error)throw error;balances=data||[];renderBalances();
}
function renderBalances(){
 const filter=$("[data-payment-filter]").value,list=balances.filter(b=>filter==="all"||b.payment_status===filter);
 $("[data-payment-balances]").innerHTML=rowsHtml(list.map(b=>'<tr><td>'+esc(b.period_start)+'</td><td>'+esc(b.employee_name)+' · '+esc(b.employee_code)+'</td><td>'+money(b.net_pay,b.currency_code)+'</td><td>'+money(b.paid_amount,b.currency_code)+'</td><td>'+money(b.pending_amount,b.currency_code)+'</td><td>'+status(b.payment_status)+'</td><td><div class="payroll-actions"><button class="payroll-btn-secondary" data-payslip="'+b.payroll_item_id+'">Payslip</button></div></td></tr>'),"No salary payment balances.",7);
 const pending=balances.reduce((s,b)=>s+Number(b.pending_amount||0),0);
 $("[data-kpi-pending]").textContent=money(pending);
}
async function loadOverview(){
 $("[data-kpi-employees]").textContent=employees.filter(e=>e.employment_status==="active").length;
 const from=monthStart(),to=today();
 const {count,error}=await client.from("payroll_attendance_records").select("id",{count:"exact",head:true}).eq("restaurant_id",restaurantId).eq("attendance_status","present").gte("attendance_date",from).lte("attendance_date",to);
 if(error)throw error;$("[data-kpi-present]").textContent=count??0;
 $("[data-kpi-approvals]").textContent=runs.filter(r=>r.workflow_status==="submitted").length;
}
async function refresh(){
 notice("Loading payroll workspace…");
 try{
  const {data:s,error:se}=await client.auth.getSession();if(se||!s.session){location.replace("login.html");return;}user=s.session.user;
  const {data:m,error:me}=await client.from("restaurant_memberships").select("restaurant_id,role,permissions").eq("user_id",user.id).eq("status","active");
  if(me)throw me;
  const eligible=(m||[]).filter(x=>["owner","manager"].includes(String(x.role).toLowerCase())||x.permissions?.payroll?.manage===true||x.permissions?.payroll?.admin===true);
  const membership=await FuntastikAccess.enter(client,user,eligible);if(!membership){notice("No active restaurant membership with payroll management permission was found.", "error");return;}
  restaurantId=membership.restaurant_id;role=String(membership.role||"").toLowerCase();
  $("[data-restaurant-label]").textContent="Payroll workspace · "+(role==="owner"?"Owner":role==="manager"?"Manager":"Payroll manager");
  await loadEmployees();await loadRuns();await loadBalances();await loadAttendance();await loadLeave();await loadOverview();
  notice("Payroll data loaded. All records are scoped to your active restaurant.");
 }catch(e){fail(e);}
}
function resetProfile(){const f=$("[data-profile-form]");f.reset();f.elements.id.value="";f.elements.effective_from.value=today();$("[data-profile-form-title]").textContent="Add employee salary profile";}
function fillProfile(e){
 const f=$("[data-profile-form]");for(const k of ["id","employee_code","employee_name","email","phone","department","designation","date_of_joining","salary_basis","pay_frequency","basic_salary","gross_salary","currency_code","effective_from"])if(f.elements[k])f.elements[k].value=e[k]??"";
 $("[data-profile-form-title]").textContent="Edit salary profile · "+e.employee_name;showTab("employees");window.scrollTo({top:0,behavior:"smooth"});
}
async function saveProfile(event){
 event.preventDefault();assertManager();const f=event.currentTarget,d=new FormData(f),id=d.get("id");
 const payload={restaurant_id:restaurantId,employee_code:String(d.get("employee_code")).trim(),employee_name:String(d.get("employee_name")).trim(),email:String(d.get("email")).trim()||null,phone:String(d.get("phone")).trim()||null,department:String(d.get("department")).trim()||null,designation:String(d.get("designation")).trim()||null,date_of_joining:d.get("date_of_joining")||null,salary_basis:d.get("salary_basis"),pay_frequency:d.get("pay_frequency"),basic_salary:Number(d.get("basic_salary")),gross_salary:Number(d.get("gross_salary")),currency_code:d.get("currency_code"),effective_from:d.get("effective_from")||today()};
 if(!payload.employee_code||!payload.employee_name||payload.basic_salary<0||payload.gross_salary<0)throw Error("Enter a valid employee code, name and non-negative salary amounts.");
 if(id){delete payload.restaurant_id;const {error}=await client.from("payroll_employee_salary_profiles").update(payload).eq("restaurant_id",restaurantId).eq("id",id);if(error)throw error;notice("Salary profile updated. A salary revision snapshot is recorded by the database.");}
 else{payload.created_by=user.id;const {error}=await client.from("payroll_employee_salary_profiles").insert(payload);if(error)throw error;notice("Employee salary profile created.");}
 resetProfile();await loadEmployees();await loadOverview();
}
async function generate(event){
 event.preventDefault();assertManager();const month=event.currentTarget.elements.month.value;if(!month)throw Error("Choose a payroll month.");
 const {data,error}=await client.rpc("generate_monthly_payroll",{p_restaurant_id:restaurantId,p_month:month+"-01"});if(error)throw error;
 await loadRuns();await selectRun(data);notice("Payroll run generated. Review the employee breakdown and validate it before submitting.");
}
async function actRpc(name,args,message){assertManager();const {data,error}=await client.rpc(name,args);if(error)throw error;await loadRuns();await loadBalances();if(selectedRun)await selectRun(selectedRun.id);await loadOverview();notice(message);return data;}
async function recordPayment(event){
 event.preventDefault();assertManager();const d=new FormData(event.currentTarget),amount=Number(d.get("amount"));
 if(!d.get("payroll_run_id"))throw Error("Select a locked payroll run.");if(!(amount>0))throw Error("Enter a payment amount greater than zero.");
 const {error}=await client.rpc("record_payroll_salary_payment",{p_payroll_run_id:d.get("payroll_run_id"),p_employee_salary_profile_id:d.get("employee_salary_profile_id"),p_amount:amount,p_payment_method:d.get("payment_method"),p_payment_reference:String(d.get("payment_reference")||"").trim()||null,p_paid_on:d.get("paid_on")||today(),p_notes:String(d.get("notes")||"")});
 if(error)throw error;event.currentTarget.reset();event.currentTarget.elements.paid_on.value=today();await loadBalances();notice("Salary payment recorded in the append-only payment ledger.");
}
async function reviewRequest(table,id,decision){
 assertManager();const note=prompt("Review note (optional):","")??"";
 const {error}=await client.from(table).update({status:decision,reviewed_by:user.id,reviewed_at:new Date().toISOString(),review_note:note}).eq("restaurant_id",restaurantId).eq("id",id).eq("status","pending");
 if(error)throw error;await loadLeave();notice("Request "+decision+".");
}
async function loadReport(){
 const table=$("[data-report-type]").value,{data,error}=await client.from(table).select("*").eq("restaurant_id",restaurantId).limit(1000);
 if(error)throw error;reportRows=data||[];
 const cols=reportRows.length?Object.keys(reportRows[0]):[];
 $("[data-report-head]").innerHTML="<tr>"+cols.map(c=>"<th>"+esc(c.replaceAll("_"," "))+"</th>").join("")+"</tr>";
 $("[data-report-body]").innerHTML=rowsHtml(reportRows.map(r=>"<tr>"+cols.map(c=>"<td>"+esc(r[c])+"</td>").join("")+"</tr>"),"No report rows found.",Math.max(1,cols.length));
}
function exportCsv(){
 if(!reportRows.length)throw Error("Load a report before exporting.");const cols=Object.keys(reportRows[0]),cell=v=>'"'+String(v??"").replaceAll('"','""')+'"';
 const csv=[cols.map(cell).join(","),...reportRows.map(r=>cols.map(c=>cell(r[c])).join(","))].join("\r\n");
 const url=URL.createObjectURL(new Blob(["\uFEFF"+csv],{type:"text/csv;charset=utf-8"})),a=document.createElement("a");a.href=url;a.download="funtastik-payroll-"+$("[data-report-type]").value+"-"+today()+".csv";a.click();URL.revokeObjectURL(url);
}
async function printPayslip(itemId){
 const b=balances.find(x=>x.payroll_item_id===itemId);if(!b)throw Error("Payslip salary line not found.");
 const {data:entries,error}=await client.from("payroll_salary_payments").select("amount,payment_method,payment_reference,paid_on").eq("restaurant_id",restaurantId).eq("payroll_item_id",itemId).order("paid_on");
 if(error)throw error;
 const w=window.open("","_blank","width=900,height=720");if(!w)throw Error("Allow pop-ups to print the payslip.");
 const html='<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Salary Payslip</title><style>body{font:14px Arial,sans-serif;color:#243247;margin:40px}h1{font-size:24px}table{width:100%;border-collapse:collapse;margin:20px 0}td,th{padding:10px;border:1px solid #ddd;text-align:left}.total{font-weight:bold}@media print{button{display:none}}</style></head><body><h1>Funtastik POS · Salary Payslip</h1><p>'+esc(b.employee_name)+' · '+esc(b.employee_code)+'</p><p>Period: '+esc(b.period_start)+' to '+esc(b.period_end)+'</p><table><tr><th>Gross earnings</th><td>'+money(b.gross_pay,b.currency_code)+'</td></tr><tr><th>Deductions</th><td>'+money(b.total_deductions,b.currency_code)+'</td></tr><tr class="total"><th>Net salary</th><td>'+money(b.net_pay,b.currency_code)+'</td></tr><tr><th>Paid to date</th><td>'+money(b.paid_amount,b.currency_code)+'</td></tr><tr><th>Pending balance</th><td>'+money(b.pending_amount,b.currency_code)+'</td></tr></table><h2>Payment history</h2><table><tr><th>Date</th><th>Method</th><th>Reference</th><th>Amount</th></tr>'+((entries||[]).map(p=>'<tr><td>'+esc(p.paid_on)+'</td><td>'+esc(p.payment_method)+'</td><td>'+esc(p.payment_reference||"—")+'</td><td>'+money(p.amount,b.currency_code)+'</td></tr>').join("")||'<tr><td colspan="4">No payments recorded.</td></tr>')+'</table><button onclick="window.print()">Print / Save PDF</button></body></html>';
 w.document.open();w.document.write(html);w.document.close();
}
function showTab(tab){root.querySelectorAll("[data-payroll-view]").forEach(v=>v.hidden=v.dataset.payrollView!==tab);root.querySelectorAll("[data-tab]").forEach(b=>b.setAttribute("aria-selected",String(b.dataset.tab===tab)));}
root.addEventListener("click",async e=>{
 const tab=e.target.closest("[data-tab]");if(tab){showTab(tab.dataset.tab);return;}
 try{
  const edit=e.target.closest("[data-edit-profile]");if(edit){const p=employees.find(x=>x.id===edit.dataset.editProfile);if(p)fillProfile(p);return;}
  const state=e.target.closest("[data-status-profile]");if(state){assertManager();const p=employees.find(x=>x.id===state.dataset.statusProfile);if(!p)return;const next=prompt("Employment status: active, on_leave, suspended or terminated",p.employment_status);if(next===null)return;if(!["active","on_leave","suspended","terminated"].includes(next))throw Error("Invalid employment status.");const {error}=await client.from("payroll_employee_salary_profiles").update({employment_status:next}).eq("restaurant_id",restaurantId).eq("id",p.id);if(error)throw error;await loadEmployees();notice("Employment status updated.");return;}
  const sel=e.target.closest("[data-select-run]");if(sel){await selectRun(sel.dataset.selectRun);return;}
  const validate=e.target.closest("[data-validate-run]");if(validate){const {data,error}=await client.rpc("validate_payroll_run",{p_run_id:validate.dataset.validateRun});if(error)throw error;await loadRuns();await selectRun(validate.dataset.validateRun);notice(data?"Payroll validation passed.":"Payroll validation found issues; inspect run validation details.");return;}
  const submit=e.target.closest("[data-submit-run]");if(submit){await actRpc("submit_payroll_for_approval",{p_run_id:submit.dataset.submitRun},"Payroll submitted for approval.");return;}
  const review=e.target.closest("[data-review-run]");if(review){const approve=review.dataset.approve==="true",note=prompt(approve?"Approval note (optional):":"Reason for rejection:","")??"";if(!approve&&note.trim().length<3)throw Error("Enter a reason for rejection.");await actRpc("review_payroll_run",{p_run_id:review.dataset.reviewRun,p_approve:approve,p_note:note},approve?"Payroll approved.":"Payroll rejected.");return;}
  const lock=e.target.closest("[data-lock-run]");if(lock){if(!confirm("Lock this approved payroll? Salary payments will be enabled and calculation lines will be protected."))return;await actRpc("lock_payroll_run",{p_run_id:lock.dataset.lockRun},"Payroll locked. Salary payments can now be recorded.");return;}
  const leave=e.target.closest("[data-leave-review]");if(leave){await reviewRequest("payroll_leave_requests",leave.dataset.leaveReview,leave.dataset.decision);return;}
  const correction=e.target.closest("[data-correction-review]");if(correction){await reviewRequest("payroll_attendance_corrections",correction.dataset.correctionReview,correction.dataset.decision);return;}
  const payslip=e.target.closest("[data-payslip]");if(payslip){await printPayslip(payslip.dataset.payslip);return;}
 }catch(err){fail(err);}
});
$("[data-profile-form]").addEventListener("submit",e=>saveProfile(e).catch(fail));
$("[data-profile-reset]").addEventListener("click",resetProfile);
$("[data-generate-form]").addEventListener("submit",e=>generate(e).catch(fail));
$("[data-payment-form]").addEventListener("submit",e=>recordPayment(e).catch(fail));
$("[data-employee-search]").addEventListener("input",renderEmployees);$("[data-employee-status]").addEventListener("change",renderEmployees);
$("[data-attendance-load]").addEventListener("click",()=>loadAttendance().catch(fail));
$("[data-payment-filter]").addEventListener("change",renderBalances);
$("[data-report-load]").addEventListener("click",()=>loadReport().catch(fail));
$("[data-report-export]").addEventListener("click",()=>{try{exportCsv();}catch(e){fail(e);}});
$("[data-refresh]").addEventListener("click",()=>refresh());
$("[data-attendance-from]").value=monthStart();$("[data-attendance-to]").value=today();
$("[data-payment-form]").elements.paid_on.value=today();
$("[data-generate-form]").elements.month.value=today().slice(0,7);
resetProfile();refresh();
})();