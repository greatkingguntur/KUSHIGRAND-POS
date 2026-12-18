(function(){
"use strict";
const root=document.querySelector("[data-pr7-outlets]");if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let groups=[],outlets=[],restaurants=[];
function message(s,bad=false){const e=root.querySelector("[data-pr7-message]");e.textContent=s;e.hidden=!s;e.dataset.error=String(bad);}
function money(p){return "₹"+(Number(p||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});}
function groupId(){return root.querySelector("[name=group_id]")?.value||"";}
async function load(){
 if(!db){message("Supabase configuration is unavailable.",true);return;}
 const {data:userData,error:ue}=await db.auth.getUser();if(ue)throw ue;if(!userData.user){message("Sign in to manage your outlet group.",true);return;}
 const [gr,mr]=await Promise.all([
  db.from("restaurant_groups").select("id,name,currency_code,timezone,is_active,created_at").order("created_at"),
  db.from("restaurant_memberships").select("restaurant_id,role,status,restaurants(id,name)").eq("user_id",userData.user.id).eq("status","active").eq("role","owner")
 ]);
 if(gr.error)throw gr.error;if(mr.error)throw mr.error;
 groups=gr.data||[];restaurants=(mr.data||[]).map(x=>({id:x.restaurant_id,name:x.restaurants?.name||x.restaurant_id}));
 const sel=root.querySelector("[name=group_id]");sel.innerHTML=groups.map(g=>'<option value="'+g.id+'">'+esc(g.name)+'</option>').join("");
 root.querySelector("[data-pr7-create-group]").hidden=groups.length>0;
 root.querySelector("[data-pr7-add-outlet]").hidden=!groups.length;
 await loadGroup();
}
async function loadGroup(){
 const id=groupId();if(!id){root.querySelector("[data-pr7-outlet-list]").innerHTML="<tr><td colspan='5'>Create a group to get started.</td></tr>";return;}
 const [or,sr,er]=await Promise.all([
  db.from("restaurant_group_outlets").select("id,restaurant_id,outlet_code,display_name,is_active").eq("group_id",id).order("display_name"),
  db.from("restaurant_group_outlet_sales_v").select("*").eq("group_id",id),
  db.from("restaurant_group_outlet_expenses_v").select("*").eq("group_id",id)
 ]);
 for(const r of [or,sr,er])if(r.error)throw r.error;
 outlets=or.data||[];
 const sales=new Map((sr.data||[]).map(x=>[x.outlet_id,x])),expenses=new Map((er.data||[]).map(x=>[x.outlet_id,x]));
 root.querySelector("[data-pr7-outlet-list]").innerHTML=outlets.map(o=>{const s=sales.get(o.id)||{},e=expenses.get(o.id)||{};return '<tr><td>'+esc(o.display_name)+'</td><td>'+esc(o.outlet_code)+'</td><td>'+money(s.gross_sales_paise)+'</td><td>'+money(e.expense_paise)+'</td><td>'+(o.is_active?"Active":"Inactive")+'</td></tr>';}).join("")||"<tr><td colspan='5'>No outlets linked yet. Add an existing restaurant account that you own.</td></tr>";
 const totalSales=[...sales.values()].reduce((n,x)=>n+Number(x.gross_sales_paise||0),0),totalExpenses=[...expenses.values()].reduce((n,x)=>n+Number(x.expense_paise||0),0);
 root.querySelector("[data-pr7-sales]").textContent=money(totalSales);root.querySelector("[data-pr7-expenses]").textContent=money(totalExpenses);root.querySelector("[data-pr7-count]").textContent=String(outlets.length);
 root.querySelector("[name=outlet_restaurant_id]").innerHTML=restaurants.filter(r=>!outlets.some(o=>o.restaurant_id===r.id)).map(r=>'<option value="'+r.id+'">'+esc(r.name)+'</option>').join("");
}
root.addEventListener("change",async e=>{if(e.target.name==="group_id")try{await loadGroup();}catch(x){message(x.message,true);}});
root.addEventListener("submit",async e=>{
 try{
  if(e.target.matches("[data-pr7-group-form]")){
   e.preventDefault();const f=new FormData(e.target);const {data,error}=await db.rpc("create_restaurant_group",{p_name:String(f.get("group_name")).trim(),p_currency_code:"INR",p_timezone:"Asia/Kolkata"});if(error)throw error;message("Restaurant group created.");await load();root.querySelector("[name=group_id]").value=data;await loadGroup();e.target.reset();
  }
  if(e.target.matches("[data-pr7-outlet-form]")){
   e.preventDefault();const f=new FormData(e.target);const {data,error}=await db.rpc("add_restaurant_group_outlet",{p_group_id:groupId(),p_restaurant_id:f.get("outlet_restaurant_id"),p_outlet_code:String(f.get("outlet_code")).trim(),p_display_name:String(f.get("outlet_name")).trim()});if(error)throw error;message("Outlet linked. Existing restaurant staff, inventory and financial records remain scoped to that outlet.");e.target.reset();await loadGroup();
  }
 }catch(x){message(x.message||"Unable to save outlet group.",true);}
});
root.querySelector("[data-pr7-refresh]").addEventListener("click",async()=>{try{await loadGroup();message("Outlet performance refreshed.");}catch(e){message(e.message,true);}});
load().catch(e=>message(e.message||"Unable to load outlet management.",true));
})();