(() => {
"use strict";
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>document.querySelector(s);
const state={user:null,restaurants:[],restaurant:null,membership:null,section:"overview"};
const modules=[
 {id:"overview",label:"Overview",roles:["owner","manager","cashier","server","kitchen"]},
 {id:"billing",label:"Billing & Orders",roles:["owner","manager","cashier"]},
 {id:"tables",label:"Tables & Reservations",roles:["owner","manager","server"]},
 {id:"kitchen",label:"Kitchen & KOT",roles:["owner","manager","kitchen"]},
 {id:"menu",label:"Menu & Modifiers",roles:["owner","manager"]},
 {id:"staff",label:"Staff & Permissions",roles:["owner","manager"]},
 {id:"inventory",label:"Inventory & Recipes",roles:["owner","manager"]},
 {id:"reports",label:"Reports & Reconciliation",roles:["owner","manager"]},
 {id:"settings",label:"Restaurant Settings",roles:["owner","manager"]}
];
function notice(message,kind="error"){const el=$("#notice");el.textContent=message;el.className="notice "+kind;el.hidden=!message}
function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]))}
function showLogin(){ $(".app-shell").hidden=true;$("#login-required").hidden=false}
async function boot(){
 if(!client){notice("Account services are not configured. Please contact support.");showLogin();return}
 const {data:{session},error}=await client.auth.getSession();
 if(error||!session){showLogin();return}
 state.user=session.user;$("#user-email").textContent=session.user.email||"Signed in";
 const {data:members,error:memberError}=await client.from("restaurant_memberships").select("restaurant_id,role,status,restaurants(id,name,status)").eq("user_id",session.user.id).eq("status","active");
 if(memberError){notice("Unable to load restaurant access: "+memberError.message);return}
 state.restaurants=(members||[]).filter(m=>m.restaurants?.status==="active");
 if(!state.restaurants.length){$("#workspace").innerHTML='<div class="card"><h2>No restaurant found</h2><p class="muted">Create your restaurant profile to continue.</p><a class="button button-primary" href="../setup-restaurant.html">Set up restaurant</a></div>';return}
 $("#restaurant-select").innerHTML=state.restaurants.map(m=>'<option value="'+esc(m.restaurant_id)+'">'+esc(m.restaurants.name)+'</option>').join("");
 $("#restaurant-select").addEventListener("change",()=>selectRestaurant($("#restaurant-select").value));
 await selectRestaurant(state.restaurants[0].restaurant_id);
}
async function selectRestaurant(id){
 const m=state.restaurants.find(x=>x.restaurant_id===id);if(!m)return;
 state.restaurant=m.restaurants;state.membership=m;state.section="overview";
 $("#role-label").textContent=(m.role||"staff").toUpperCase()+" WORKSPACE";
 await checkEntitlement();renderNavigation();renderSection();
}
async function checkEntitlement(){
 const {data,error}=await client.rpc("restaurant_has_app_entitlement",{p_restaurant_id:state.restaurant.id,p_app_role:"master"});
 const el=$("#subscription-state");
 if(error){el.textContent="Subscription status unavailable";notice("We couldn't verify this restaurant's subscription. Please retry or contact support.");return false}
 el.textContent=data?"Subscription active":"Plan required";
 if(!data){$("#workspace").innerHTML='<div class="card"><h2>Choose a plan to continue</h2><p class="muted">Your restaurant account is ready. POS access starts after subscription payment is verified.</p><a class="button button-primary" href="../pricing.html">View plans</a></div>';return false}
 return true;
}
function renderNavigation(){
 $("#navigation").innerHTML=modules.filter(x=>x.roles.includes(state.membership.role)).map(x=>'<button data-section="'+x.id+'" class="'+(x.id===state.section?"active":"")+'">'+x.label+'</button>').join("");
 $("#navigation").querySelectorAll("button").forEach(b=>b.addEventListener("click",()=>{state.section=b.dataset.section;renderNavigation();renderSection()}));
}
function renderSection(){
 const item=modules.find(x=>x.id===state.section);$("#page-title").textContent=item?.label||"Overview";
 const content={
 overview:'<div class="grid"><article class="card"><div class="muted">Restaurant</div><div class="metric">'+esc(state.restaurant.name)+'</div></article><article class="card"><div class="muted">Your role</div><div class="metric">'+esc(state.membership.role)+'</div></article><article class="card"><div class="muted">Workspace</div><div class="metric">Web POS</div></article></div><div class="card" style="margin-top:16px"><h2>Welcome to Funtastik Web POS</h2><p class="muted">Your browser workspace is connected to the same restaurant account used by Funtastik Android terminals. Use the modules on the left to manage restaurant operations.</p></div>',
 billing:'<div class="card"><h2>Billing & Orders</h2><p class="muted">Billing workspace foundation. Order creation, cart, bill-level GST, split payments, refunds and receipts are being connected to the shared POS data model.</p></div>',
 tables:'<div class="card"><h2>Tables & Reservations</h2><p class="muted">Table layout, availability, reservations and waiter order flows are being connected to the shared POS data model.</p></div>',
 kitchen:'<div class="card"><h2>Kitchen & KOT</h2><p class="muted">Live kitchen tickets, station routing and item-level preparation updates are being connected to the shared POS data model.</p></div>',
 menu:'<div class="card"><h2>Menu & Modifiers</h2><p class="muted">Menu items, categories, variants, add-ons and custom instructions are being connected to the shared POS data model.</p></div>',
 staff:'<div class="card"><h2>Staff & Permissions</h2><p class="muted">Restaurant staff, roles and permission management are being connected to the shared POS data model.</p></div>',
 inventory:'<div class="card"><h2>Inventory & Recipes</h2><p class="muted">Stock, ingredients, recipes, purchases and wastage are being connected to the shared POS data model.</p></div>',
 reports:'<div class="card"><h2>Reports & Reconciliation</h2><p class="muted">Sales, GST, payments, refunds and staff reports are being connected to the shared POS data model.</p></div>',
 settings:'<div class="card"><h2>Restaurant Settings</h2><p class="muted">Restaurant profile, taxes, service charges, terminals and operational preferences.</p></div>'
 };
 $("#workspace").innerHTML=content[state.section]||content.overview;
}
$("#signout").addEventListener("click",async()=>{await client?.auth.signOut();window.location.href="../login.html"});
$("#mobile-menu").addEventListener("click",()=>$(".sidebar").classList.toggle("open"));
boot().catch(e=>notice(e.message||"Unable to start Web POS"));
})();