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
 const subscription=(data.subscriptions||[]).find(x=>x.restaurant_id===membership.restaurant_id);
 const plan=subscription?.subscription_plans;
 const now=Date.now();
 const active=subscription?.status==="active"&&(!subscription.current_period_ends_at||new Date(subscription.current_period_ends_at).getTime()>now);
 const trial=subscription?.status==="trialing"&&subscription.trial_ends_at&&new Date(subscription.trial_ends_at).getTime()>now;
 if(!active&&!trial){block("An active Funtastik subscription or paid trial is required. Open your dashboard to activate a plan.");return;}
 // Trial accounts receive all four workspaces regardless of their assigned operational role.
 if(!trial&&!requiredRoles[workspace]?.includes(membership.role)){
  block("Your assigned role ("+membership.role+") cannot access "+(titles[workspace]||"this workspace")+".");
  return;
 }
 // A live 3-day trial unlocks every Web POS workspace, even when the
 // lowest-priced plan's paid enabled_apps list is narrower. Paid accounts
 // continue to follow their purchased plan entitlements.
 if(!trial){
  const enabled=plan?.features?.enabled_apps;
  if(!Array.isArray(enabled)||!enabled.includes(workspace)){
   block("Your current subscription does not include "+(titles[workspace]||"this POS")+" access. Review your plan in the dashboard.");
   return;
  }
 }
 if(!trial&&workspace==="master"&&!["owner","manager"].includes(membership.role)){
  block("Only restaurant owners and managers can access Master POS.");
  return;
 }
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
  switcher.innerHTML=memberships.filter(x=>requiredRoles[workspace]?.includes(x.role)&&x.restaurants?.status==="active").map(x=>'<option value="'+String(x.restaurant_id).replace(/[^a-f0-9-]/gi,"")+'">'+String(x.restaurants?.name||"Restaurant").replace(/[&<>"']/g,"")+'</option>').join("");
  switcher.value=membership.restaurant_id;
 }
}
start().catch(error=>{console.error("POS workspace access check failed",error);block("We could not verify workspace access. Please retry.");});
})();