(function(){
"use strict";
const root=document.querySelector("[data-pos-workspace]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const workspace=root.dataset.posWorkspace;
const notice=root.querySelector("[data-workspace-access-message]");
const content=root.querySelector("[data-workspace-content]");

function showWorkspace(){
  // A restaurant profile is NOT a prerequisite for entering any Web POS module.
  // Keep the workspace UI available immediately after account authentication.
  if(notice)notice.hidden=true;
  if(content)content.hidden=false;
  const action=root.querySelector("[data-workspace-dashboard]");
  if(action)action.hidden=true;
  document.dispatchEvent(new CustomEvent("funtastik:workspace-ready"));
}

async function start(){
  if(!config.url||!config.anonKey||!window.supabase?.createClient){
    if(notice){notice.hidden=false;notice.textContent="Funtastik account services are temporarily unavailable. Please refresh or contact support.";}
    return;
  }
  const client=window.supabase.createClient(config.url,config.anonKey,{
    auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}
  });
  const {data:sessionData,error:sessionError}=await client.auth.getSession();
  if(sessionError||!sessionData.session){
    window.location.replace("login.html?next="+encodeURIComponent(workspace+"-pos.html"));
    return;
  }
  const {data:userData,error:userError}=await client.auth.getUser();
  if(userError||!userData.user){
    window.location.replace("login.html");
    return;
  }

  // Do not call restaurant-dashboard here. Do not require a restaurant,
  // membership, approval, terminal, subscription or profile to enter Web POS.
  // Restaurant-scoped data setup is a separate, optional workflow.
  root.dataset.restaurantId="";
  root.dataset.membershipRole="owner";
  root.dataset.restaurantName="";
  const name=root.querySelector("[data-workspace-restaurant]");
  if(name)name.textContent="Personal workspace";
  const role=root.querySelector("[data-workspace-role]");
  if(role)role.textContent="Account access";
  const planLabel=root.querySelector("[data-workspace-plan]");
  if(planLabel)planLabel.textContent="Free access";
  showWorkspace();
}
start().catch(error=>{
  console.error("POS account authentication failed",error);
  if(notice){notice.hidden=false;notice.textContent="We could not verify your account. Please sign in again.";}
});
})();