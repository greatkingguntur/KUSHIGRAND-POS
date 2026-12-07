(function(){
"use strict";
const root=document.querySelector("[data-pos-workspace]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const workspace=root.dataset.posWorkspace;
const requiredRoles={
 master:["owner","manager"],
 billing:["owner","manager","cashier"],
 waiter:["owner","manager","server"],
 kitchen:["owner","manager","kitchen"]
};
const titles={master:"Master POS",billing:"Billing POS",waiter:"Waiter POS",kitchen:"Kitchen POS"};
const notice=root.querySelector("[data-workspace-access-message]");
const content=root.querySelector("[data-workspace-content]");
function block(message,link="dashboard.html"){
 if(notice){notice.hidden=false;notice.textContent=message;}
 if(content)content.hidden=true;
 const action=root.querySelector("[data-workspace-dashboard]");
 if(action){action.hidden=false;action.href=link;}
}
async function start(){
 if(!config.url||!config.anonKey||!window.supabase?.createClient){
  block("Funtastik account services are temporarily unavailable. Please refresh or contact support.");
  return;
 }
 const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
 const {data:sessionData,error:sessionError}=await client.auth.getSession();
 if(sessionError||!sessionData.session){window.location.replace("login.html?next="+encodeURIComponent(workspace+"-pos.html"));return;}
 const {data:userData,error:userError}=await client.auth.getUser();
 if(userError||!userData.user?.email_confirmed_at){window.location.replace("login.html");return;}
 // This endpoint provisions the account's one-time 3-day trial when the
 // signed-in owner has no restaurant yet. Do not use the paid-checkout API
 // for workspace access: it cannot perform first-login trial provisioning.
 const {data,error}=await client.functions.invoke("restaurant-dashboard",{body:{}});
 if(error||!data){
  console.error("Restaurant trial/workspace lookup failed",error);
  block("Your free 3-day trial is being set up. Open your dashboard and retry in a moment.");
  return;
 }
 const memberships=data.restaurants||[];
 const requested=new URLSearchParams(window.location.search).get("restaurant");
 const membership=requested
  ? memberships.find(x=>x.restaurant_id===requested)
  : memberships.find(x=>x.restaurants?.status==="active")||memberships[0];
 if(!membership){block("Your private restaurant workspace is not available yet. Open your dashboard and retry.");return;}
 if(membership.restaurants?.status!=="active"){
  block("This restaurant is awaiting platform approval or is currently unavailable. POS access will open after approval.");
  return;
 }
 // Development phase policy: every authenticated customer receives full
 // feature access across all four POS modules. Commercial plan and role
 // restrictions will be introduced only for production launch.
 const subscription=(data.subscriptions||[]).find(x=>x.restaurant_id===membership.restaurant_id);
 const plan=subscription?.subscription_plans;
 root.dataset.restaurantId=membership.restaurant_id;
 root.dataset.membershipRole=membership.role;
 root.dataset.restaurantName=membership.restaurants?.name||"Restaurant";
 root.dataset.subscriptionPlan=plan?.name||"";
 if(notice)notice.hidden=true;
 if(content)content.hidden=false;
 const name=root.querySelector("[data-workspace-restaurant]");
 if(name)name.textContent=root.dataset.restaurantName;
 const role=root.querySelector("[data-workspace-role]");
 if(role)role.textContent=membership.role.charAt(0).toUpperCase()+membership.role.slice(1);
 const planLabel=root.querySelector("[data-workspace-plan]");
 if(planLabel)planLabel.textContent=plan?.name||"Active subscription";
 const switcher=root.querySelector("[data-workspace-switch]");
 if(switcher)switcher.addEventListener("change",()=>{const url=new URL(window.location.href);url.searchParams.set("restaurant",switcher.value);window.location.assign(url.href);});
 document.dispatchEvent(new CustomEvent("funtastik:workspace-ready"));
 if(switcher&&memberships.length>1){
  switcher.hidden=false;
  switcher.innerHTML=memberships.filter(x=>x.restaurants?.status==="active").map(x=>'<option value="'+String(x.restaurant_id).replace(/[^a-f0-9-]/gi,"")+'">'+String(x.restaurants?.name||"Restaurant").replace(/[&<>"']/g,"")+'</option>').join("");
  switcher.value=membership.restaurant_id;
 }
}
start().catch(error=>{console.error("POS workspace access check failed",error);block("We could not verify workspace access. Please retry.");});
})();