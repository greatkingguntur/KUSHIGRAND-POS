(() => {
"use strict";
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient
  ?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>document.querySelector(s);
const state={user:null,restaurants:[],restaurant:null,membership:null,section:"overview",entitlements:{},terminal:null,sync:{cursor:0,count:0,lastSync:null,error:null,changes:[]}};
const modules=[
 {id:"overview",label:"Overview",roles:["owner","manager","cashier","server","kitchen"],app:null},
 {id:"billing",label:"Billing & Orders",roles:["owner","manager","cashier"],app:"billing"},
 {id:"tables",label:"Tables & Reservations",roles:["owner","manager","server"],app:"waiter"},
 {id:"kitchen",label:"Kitchen & KOT",roles:["owner","manager","kitchen"],app:"kitchen"},
 {id:"menu",label:"Menu & Modifiers",roles:["owner","manager"],app:"master"},
 {id:"staff",label:"Staff & Permissions",roles:["owner","manager"],app:"master"},
 {id:"inventory",label:"Inventory & Recipes",roles:["owner","manager"],app:"master"},
 {id:"reports",label:"Reports & Reconciliation",roles:["owner","manager"],app:"master"},
 {id:"settings",label:"Restaurant Settings",roles:["owner","manager"],app:"master"}
];
function notice(message,kind="error"){const el=$("#notice");el.textContent=message;el.className="notice "+kind;el.hidden=!message}
function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]))}
function relation(value){return Array.isArray(value)?value[0]:value}
function showLogin(){$(".app-shell").hidden=true;$("#login-required").hidden=false}
async function boot(){
 if(!client){notice("Account services are not configured. Please contact support.");showLogin();return}
 const {data:{session},error}=await client.auth.getSession();
 if(error||!session){showLogin();return}
 state.user=session.user;$("#user-email").textContent=session.user.email||"Signed in";
 const {data:members,error:memberError}=await client.from("restaurant_memberships")
  .select("restaurant_id,role,status,permissions,restaurants(id,name,status)")
  .eq("user_id",session.user.id).eq("status","active");
 if(memberError){notice("Unable to load restaurant access: "+memberError.message);return}
 state.restaurants=(members||[]).map(m=>({...m,restaurants:relation(m.restaurants)}))
  .filter(m=>m.restaurants?.status==="active");
 if(!state.restaurants.length){
  $("#workspace").innerHTML='<div class="card"><h2>No restaurant found</h2><p class="muted">Create your restaurant profile to continue.</p><a class="button button-primary" href="../setup-restaurant.html">Set up restaurant</a></div>';return
 }
 $("#restaurant-select").innerHTML=state.restaurants.map(m=>'<option value="'+esc(m.restaurant_id)+'">'+esc(m.restaurants.name)+'</option>').join("");
 $("#restaurant-select").addEventListener("change",()=>selectRestaurant($("#restaurant-select").value));
 await selectRestaurant(state.restaurants[0].restaurant_id);
}
async function selectRestaurant(id){
 const m=state.restaurants.find(x=>x.restaurant_id===id);if(!m)return;
 state.restaurant=m.restaurants;state.membership=m;state.section="overview";state.entitlements={};
 $("#role-label").textContent=(m.role||"staff").toUpperCase()+" WORKSPACE";
 const entitled=await loadEntitlements();
 if(entitled) await connectWebTerminal();
 renderNavigation();renderSection();
}
async function loadEntitlements(){
 const role=mappedAppRole(state.membership.role);
 const roles=role==="master"?["master","billing","waiter","kitchen"]:[role];
 const results=await Promise.all(roles.map(async app=>{
  const {data,error}=await client.rpc("restaurant_has_app_entitlement",{
   p_restaurant_id:state.restaurant.id,p_app_role:app
  });
  return {app,allowed:!error&&data===true,error};
 }));
 results.forEach(x=>state.entitlements[x.app]=x.allowed);
 const primary=state.entitlements[role]===true;
 const el=$("#subscription-state");
 el.textContent=primary?"Subscription active":"Plan required";
 if(!primary){
  notice("This account does not currently have an active subscription entitlement for the "+role+" workspace. Choose or renew a plan to continue.");
  $("#workspace").innerHTML='<div class="card"><h2>Subscription required</h2><p class="muted">Your restaurant profile is ready. POS access becomes available when payment is verified and the selected plan includes this workspace.</p><a class="button button-primary" href="../pricing.html">View subscription plans</a></div>';
  return false;
 }
 notice("");
 return true;
}

async function connectWebTerminal(appRoleOverride){
 const appRole=appRoleOverride||mappedAppRole(state.membership.role);
 const storageKey="funtastik-web-terminal:"+state.restaurant.id+":"+appRole;
 const cursorKey=storageKey+":cursor";
 state.sync.cursor=Number(sessionStorage.getItem(cursorKey)||0)||0;
 try{
  const cached=JSON.parse(sessionStorage.getItem(storageKey)||"null");
  if(cached?.device_id&&cached?.device_token&&cached?.expires_at&&Date.parse(cached.expires_at)>Date.now()+60000){state.terminal=cached;await syncNow();return;}
  const {data,error}=await client.functions.invoke("web-pos-terminal",{body:{restaurant_id:state.restaurant.id,app_role:appRole,display_name:"Funtastik Web POS"}});
  if(error)throw new Error(error.message||"Web terminal registration failed");
  if(!data?.device_id||!data?.device_token||!data?.expires_at)throw new Error(data?.error||"Invalid terminal registration response");
  state.terminal=data;sessionStorage.setItem(storageKey,JSON.stringify(data));await syncNow();
 }catch(error){state.sync.error=error.message||"Web terminal unavailable";notice("Web terminal connection: "+state.sync.error);}
}
async function syncNow(){
 if(!state.terminal)return;
 try{
  const {data,error}=await client.functions.invoke("sync-changes",{body:{restaurant_id:state.restaurant.id,device_id:state.terminal.device_id,after_sequence_id:state.sync.cursor,limit:100},headers:{"x-pos-device-token":state.terminal.device_token}});
  if(error)throw new Error(error.message||"Cloud sync request failed");
  if(!data||!Array.isArray(data.changes))throw new Error(data?.error||"Invalid cloud change-feed response");
  state.sync.count=data.count??data.changes.length;state.sync.changes=data.changes;state.sync.cursor=Number(data.next_cursor)||state.sync.cursor;sessionStorage.setItem("funtastik-web-terminal:"+state.restaurant.id+":"+state.terminal.app_role+":cursor",String(state.sync.cursor));state.sync.lastSync=new Date();state.sync.error=null;
  renderSection();
 }catch(error){state.sync.error=error.message||"Cloud sync failed";notice("Cloud sync: "+state.sync.error);}
}

function mappedAppRole(role){return ({owner:"master",manager:"master",cashier:"billing",server:"waiter",kitchen:"kitchen"})[role]||"master"}
function canOpen(item){
 if(!item.roles.includes(state.membership.role))return false;
 if(!item.app)return true;
 if(state.membership.role==="owner"||state.membership.role==="manager")return state.entitlements[item.app]===true;
 return state.entitlements[mappedAppRole(state.membership.role)]===true&&state.entitlements[item.app]===true;
}
function renderNavigation(){
 const visible=modules.filter(canOpen);
 if(!visible.some(x=>x.id===state.section))state.section="overview";
 $("#navigation").innerHTML=visible.map(x=>'<button data-section="'+x.id+'" class="'+(x.id===state.section?"active":"")+'">'+x.label+'</button>').join("");
 $("#navigation").querySelectorAll("button").forEach(b=>b.addEventListener("click",async()=>{state.section=b.dataset.section;const item=modules.find(x=>x.id===state.section);if(item?.app&&state.entitlements[item.app])await connectWebTerminal(item.app);renderNavigation();renderSection();$(".sidebar").classList.remove("open")}));
}
function renderSection(){
 const item=modules.find(x=>x.id===state.section);
 $("#page-title").textContent=item?.label||"Overview";
 const content={
 overview:'<div class="grid"><article class="card"><div class="muted">Restaurant</div><div class="metric">'+esc(state.restaurant.name)+'</div></article><article class="card"><div class="muted">Your role</div><div class="metric">'+esc(state.membership.role)+'</div></article><article class="card"><div class="muted">Workspace</div><div class="metric">Web POS</div></article></div><div class="card" style="margin-top:16px"><h2>Welcome to Funtastik Web POS</h2><p class="muted">Your browser workspace uses the same restaurant identity as Funtastik Android terminals. Available modules are limited by your staff role and subscription entitlements.</p></div>',
 billing:'<div class="card"><h2>Billing & Orders</h2><p class="muted">Billing workflows are being implemented against the shared POS sync contract. No local-only orders or simulated payments are created here.</p></div>',
 tables:'<div class="card"><h2>Tables & Reservations</h2><p class="muted">Table and waiter workflows will be enabled when the shared cloud entity contract is available.</p></div>',
 kitchen:'<div class="card"><h2>Kitchen & KOT</h2><p class="muted">Kitchen workflows will use the shared cloud change feed so Android and Web terminals receive consistent KOT updates.</p></div>',
 menu:'<div class="card"><h2>Menu & Modifiers</h2><p class="muted">Menu management will use the shared cloud entity contract; the current Android menu repository is local SQLite and is not a safe direct Web API.</p></div>',
 staff:'<div class="card"><h2>Staff & Permissions</h2><p class="muted">Staff access is read from the restaurant membership service. Role and permission editing will be connected to an audited server-side workflow.</p></div>',
 inventory:'<div class="card"><h2>Inventory & Recipes</h2><p class="muted">Inventory workflows require registered shared entities and server-side validation before enabling writes.</p></div>',
 reports:'<div class="card"><h2>Reports & Reconciliation</h2><p class="muted">Reports will be derived from verified shared orders and payment events, not browser-local totals.</p></div>',
 settings:'<div class="card"><h2>Restaurant Settings</h2><p class="muted">Restaurant identity and subscription access are shared with Android. Sensitive terminal and billing settings remain server controlled.</p></div>'
 };
 $("#workspace").innerHTML=content[state.section]||content.overview;
 if(state.section==="overview"){
  const feed=document.createElement("div");feed.className="card";
  const feedTitle=document.createElement("h2");feedTitle.textContent="Recent cloud activity";feed.append(feedTitle);
  if(!state.sync.changes.length){const empty=document.createElement("p");empty.className="muted";empty.textContent="No new cloud events in this sync batch.";feed.append(empty);}
  else {const list=document.createElement("div");list.className="cloud-event-list";state.sync.changes.slice().reverse().forEach(event=>{const row=document.createElement("div");row.className="cloud-event";const heading=document.createElement("strong");heading.textContent=(event.entity_type||"Update")+" · "+(event.operation||"event");const detail=document.createElement("p");detail.className="muted";detail.textContent="Sequence "+event.sequence_id+" · "+(event.created_at?new Date(event.created_at).toLocaleString():"time unavailable");row.append(heading,detail);list.append(row)});feed.append(list);}
  $("#workspace").append(feed);
  const panel=document.createElement("div");panel.className="card";
  panel.innerHTML="<h2>Cloud terminal</h2><p class=\"muted\"></p><button type=\"button\">Sync now</button>";
  const p=panel.querySelector("p");p.textContent=state.sync.error?"Sync error: "+state.sync.error:(state.terminal?"Connected · "+state.terminal.app_role+" · "+state.sync.count+" change events received":"Connecting browser terminal…");
  panel.querySelector("button").addEventListener("click",syncNow);$("#workspace").prepend(panel);
 }
}
$("#signout").addEventListener("click",async()=>{for(let i=sessionStorage.length-1;i>=0;i--){const key=sessionStorage.key(i);if(key?.startsWith("funtastik-web-terminal:"))sessionStorage.removeItem(key);}await client?.auth.signOut();window.location.href="../login.html"});
$("#mobile-menu").addEventListener("click",()=>$(".sidebar").classList.toggle("open"));
boot().catch(e=>notice(e.message||"Unable to start Web POS"));
})();