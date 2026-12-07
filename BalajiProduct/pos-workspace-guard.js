(function(){
"use strict";
const root=document.querySelector("[data-pos-workspace]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const workspace=root.dataset.posWorkspace;
const notice=root.querySelector("[data-workspace-access-message]");
const content=root.querySelector("[data-workspace-content]");
function showWorkspace(){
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
  const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
  const {data,error}=await client.auth.getSession();
  if(error||!data.session){
    window.location.replace("login.html?next="+encodeURIComponent(workspace+"-pos.html"));
    return;
  }
  // Authentication is the only Web POS entry requirement.
  // No restaurant profile, restaurant lookup, membership, approval,
  // subscription, or terminal record is required to open a workspace.
  root.dataset.restaurantId="";
  root.dataset.membershipRole="account";
  root.dataset.restaurantName="";
  const name=root.querySelector("[data-workspace-restaurant]");
  if(name)name.textContent="Web POS workspace";
  const role=root.querySelector("[data-workspace-role]");
  if(role)role.textContent="Signed-in account";
  const plan=root.querySelector("[data-workspace-plan]");
  if(plan)plan.textContent="Free access";
  showWorkspace();
}
start().catch(error=>{
  console.error("POS account authentication failed",error);
  if(notice){notice.hidden=false;notice.textContent="We could not verify your account. Please sign in again.";}
});
})();