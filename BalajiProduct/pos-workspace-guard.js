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
  // Authentication opens every workspace without requiring restaurant setup.
  // Resolve an existing active membership opportunistically for data-backed
  // workspaces; never redirect or block sign-in when no membership exists.
  root.dataset.restaurantId="";
  root.dataset.membershipRole="account";
  root.dataset.restaurantName="";
  {
    const {data:memberships,error:membershipError}=await client
      .from("restaurant_memberships")
      .select("restaurant_id,role,restaurants(name)")
      .eq("user_id",data.session.user.id)
      .eq("status","active");
    if(!membershipError&&memberships?.length===1){
      const membership=memberships[0];
      root.dataset.restaurantId=membership.restaurant_id;
      root.dataset.membershipRole=membership.role;
      root.dataset.restaurantName=membership.restaurants?.name||"Restaurant workspace";
    }else if(!membershipError&&memberships?.length>1){
      root.dataset.masterMembershipCount=String(memberships.length);
      root.dataset.membershipSelectionRequired="true";
    }
  }
  const name=root.querySelector("[data-workspace-restaurant]");
  if(name)name.textContent=root.dataset.restaurantName||"Signed-in account";
  const role=root.querySelector("[data-workspace-role]");
  if(role)role.textContent=root.dataset.restaurantId?(root.dataset.membershipRole||"Member"):"Signed-in account";
  const plan=root.querySelector("[data-workspace-plan]");
  if(plan)plan.textContent="Free access";
  showWorkspace();
}
start().catch(error=>{
  console.error("POS account authentication failed",error);
  if(notice){notice.hidden=false;notice.textContent="We could not verify your account. Please sign in again.";}
});
})();