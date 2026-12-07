(function(){
"use strict";
const root=document.querySelector("[data-dashboard]");
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
window.funtastikDashboardClient=client;
const $=s=>root.querySelector(s);
function notice(message,kind="error"){const el=$("[data-dashboard-message]");if(!el)return;el.textContent=message;el.dataset.kind=kind;el.hidden=!message;}
function showWorkspaces(){
  $("[data-create-state]").hidden=false;
  $("[data-workspace]").hidden=true;
  const email=$("[data-account-email]");
  if(email&&window.funtastikAccountEmail)email.textContent=window.funtastikAccountEmail;
}
async function load(){
  if(!client){notice("Account services are not configured. Please contact support.");return;}
  const {data,error}=await client.auth.getSession();
  if(error||!data.session){window.location.replace("login.html");return;}
  window.funtastikAccountEmail=data.session.user?.email||"Google account connected";
  showWorkspaces();
  notice("");
  // Deliberately do not call restaurant-dashboard. Restaurant setup is optional
  // and must never block dashboard navigation or access to the four POS pages.
}
load().catch(error=>{console.error(error);notice(error.message||"Unable to open your dashboard.");});
})();