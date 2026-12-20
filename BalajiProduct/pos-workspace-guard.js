(function(){
"use strict";
const root=document.querySelector("[data-pos-workspace]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const workspace=root.dataset.posWorkspace;
const notice=root.querySelector("[data-workspace-access-message]");
const content=root.querySelector("[data-workspace-content]");
const allowed={
 account:["master","billing","waiter","kitchen","dashboard","delivery"],
 owner:["master","billing","waiter","kitchen","dashboard","delivery"],
 manager:["master","billing","waiter","kitchen","dashboard","delivery"],
 cashier:["billing","delivery"],
 server:["waiter","delivery"],
 waiter:["waiter","delivery"],
 kitchen:["kitchen"]
};
const destination={cashier:"billing-pos.html",server:"waiter-pos.html",waiter:"waiter-pos.html",kitchen:"kitchen-pos.html"};
function deny(message,target){
 if(notice){notice.hidden=false;notice.textContent=message;}
 if(content)content.hidden=true;
 if(target)window.location.replace(target);
}
function showWorkspace(){
 if(notice)notice.hidden=true;
 if(content)content.hidden=false;
 const action=root.querySelector("[data-workspace-dashboard]");
 if(action)action.hidden=true;
 document.dispatchEvent(new CustomEvent("funtastik:workspace-ready"));
}
async function start(){
 if(!config.url||!config.anonKey||!window.supabase?.createClient){
  deny("Funtastik account services are temporarily unavailable. Please refresh or contact support.");return;
 }
 const client=window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
 // Delegate from document so logout continues to work if a header is moved or re-rendered.
 document.addEventListener("click",async event=>{
  const signOut=event.target.closest("[data-pos-signout]");
  if(!signOut||signOut.disabled)return;
  event.preventDefault();
  signOut.disabled=true;
  FuntastikAccess.clearDrafts();
  signOut.textContent="Signing out…";
  try{
   // Local scope avoids a network-dependent global revocation blocking this browser's logout.
   const {error}=await client.auth.signOut({scope:"local"});
   if(error)console.warn("Supabase local sign out returned an error; clearing this browser session.",error);
  }catch(error){
   console.warn("Supabase local sign out failed; clearing this browser session.",error);
  }finally{
   // Supabase's persisted key is project-specific. Remove it as a final fallback so
   // login.html cannot immediately restore the staff session after navigation.
   try{
    const projectRef=new URL(config.url).hostname.split(".")[0];
    const storageKey="sb-"+projectRef+"-auth-token";
    localStorage.removeItem(storageKey);
    sessionStorage.removeItem(storageKey);
   }catch(error){console.warn("Could not clear fallback auth storage.",error);}
   window.location.replace("login.html?logged_out=1");
  }
 },true);
 const {data,error}=await client.auth.getSession();
 if(error||!data.session){window.location.replace("login.html?next="+encodeURIComponent(workspace+"-pos.html"));return;}
 if(!data.session.user.email_confirmed_at){deny("Verify your email before continuing.");return;}
 root.dataset.restaurantId="";
 root.dataset.membershipRole="account";
 root.dataset.restaurantName="";
 const {data:memberships,error:membershipError}=await client.from("restaurant_memberships")
  .select("restaurant_id,role,restaurants!inner(name,status)")
  .eq("user_id",data.session.user.id).eq("status","active").eq("restaurants.status","active");
 if(membershipError){deny("We could not verify your restaurant permissions. Please sign in again.");return;}
 if(!memberships?.length){
  root.dataset.membershipRole="account";
  root.dataset.restaurantId="";
  root.dataset.restaurantName="";
  const roleNode=root.querySelector("[data-workspace-role]");if(roleNode)roleNode.textContent="Signed-in account";
  const name=root.querySelector("[data-workspace-restaurant]");if(name)name.textContent="Signed-in account";
  const plan=root.querySelector("[data-workspace-plan]");if(plan)plan.textContent="Free access";
  showWorkspace();return;
 }
 const membership=await FuntastikAccess.enter(client,data.session.user,memberships);
 if(!membership){deny("No active restaurant.");return;}
 root.dataset.staffId=data.session.user.id;
 const role=FuntastikAccess.normalize(membership.role);
 const permitted=allowed[role]||[];
 if(!permitted.includes(workspace)){
  const target=destination[role]||"login.html";
  deny("Access denied. Your account is assigned to "+(destination[role]||"an authorised workspace").replace(".html","").replace("-pos","").toUpperCase()+". Redirecting…",target);
  return;
 }
 root.dataset.restaurantId=membership.restaurant_id;
 root.dataset.membershipRole=role;
 root.dataset.restaurantName=membership.restaurants?.name||"Restaurant workspace";
 const name=root.querySelector("[data-workspace-restaurant]");if(name)name.textContent=root.dataset.restaurantName;
 const roleNode=root.querySelector("[data-workspace-role]");if(roleNode)roleNode.textContent=role;
 const plan=root.querySelector("[data-workspace-plan]");if(plan)plan.textContent="Free access";
 document.querySelectorAll("a[href='master-pos.html'],a[href='billing-pos.html'],a[href='waiter-pos.html'],a[href='kitchen-pos.html'],a[href='dashboard.html']").forEach(link=>{
  const page=(link.getAttribute("href")||"").replace(".html","").replace("-pos","");
  const key=page==="dashboard"?"dashboard":page;
  if(!permitted.includes(key))link.hidden=true;
 });
 showWorkspace();
}
start().catch(error=>{console.error("POS account authentication failed",error);deny("We could not verify your account. Please sign in again.");});
})();