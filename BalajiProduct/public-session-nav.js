(function () {
  "use strict";
  const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
  if(!config.url||!config.anonKey||!window.supabase?.createClient)return;
  const client=window.supabase.createClient(config.url,config.anonKey,{
    auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}
  });
  const dashboardUrl=new URL("dashboard.html",document.currentScript.src).href;
  const nav=document.querySelector(".nav");
  const isPublicHome=/\/(?:index\.html)?$/.test(window.location.pathname);
  if(isPublicHome){client.auth.getSession().then(({data,error})=>{if(!error&&data.session)window.location.replace(dashboardUrl);});}
  if(!nav)return;
  const loginLinks=[...nav.querySelectorAll('a[href="login.html"],a[href="signup.html"]')];
  function render(session){
    if(session){
      for(const link of loginLinks)link.remove();
      let account=nav.querySelector("[data-account-nav]");
      if(!account){
        account=document.createElement("span");
        account.dataset.accountNav="true";
        account.style.cssText="display:inline-flex;align-items:center;gap:12px;flex-wrap:wrap";
        const dashboard=document.createElement("a");
        dashboard.href=dashboardUrl;dashboard.textContent="Dashboard";dashboard.style.color="var(--gold,#e9b85c)";
        const identity=document.createElement("span");
        identity.dataset.accountIdentity="true";
        identity.style.cssText="color:var(--muted,#aab7ca);font-size:.88rem";
        const logout=document.createElement("button");
        logout.type="button";logout.textContent="Log out";
        logout.style.cssText="border:1px solid currentColor;background:transparent;color:inherit;border-radius:8px;padding:7px 11px;cursor:pointer";
        logout.addEventListener("click",async()=>{
          logout.disabled=true;
          const {error}=await client.auth.signOut();
          if(error){logout.disabled=false;return;}
          window.location.reload();
        });
        account.append(dashboard,identity,logout);nav.append(account);
      }
      account.querySelector("[data-account-identity]").textContent=session.user?.email||"Signed in";
    }else{
      nav.querySelector("[data-account-nav]")?.remove();
      if(!nav.querySelector('a[href="login.html"]')){
        const login=document.createElement("a");login.href="login.html";login.textContent="Login";
        const signup=document.createElement("a");signup.href="signup.html";signup.textContent="Get started";signup.className="nav-cta";
        nav.append(login,signup);
      }
    }
  }
  client.auth.getSession().then(({data,error})=>{if(!error)render(data.session);});
  client.auth.onAuthStateChange((_event,session)=>render(session));
})();