(function(){
"use strict";
if(document.querySelector(".funtastik-workspace-nav"))return;
const links=[
["Dashboard","dashboard.html"],["Master POS","master-pos.html"],["Billing POS","billing-pos.html"],["Waiter POS","waiter-pos.html"],["Kitchen POS","kitchen-pos.html"],["Hotel POS","hotel-dashboard.html"],["Hotel Master","hotel-master-pos.html"],["Reports","reports.html"]
];
const style=document.createElement("style");
style.textContent=`
.funtastik-workspace-nav{position:relative;top:auto;z-index:20;display:flex;align-items:center;gap:8px;flex-wrap:nowrap;overflow-x:auto;padding:9px max(16px,calc((100vw - 1500px)/2));background:rgba(255,255,255,.97);border-bottom:1px solid #d8e2ef;box-shadow:0 3px 12px rgba(38,54,76,.08);scrollbar-width:thin;backdrop-filter:blur(12px)}
.funtastik-workspace-nav a{display:inline-flex;align-items:center;justify-content:center;flex:0 0 auto;min-height:40px;padding:8px 14px;border:1px solid #d3dfef;border-radius:9px;background:#edf3fc;color:#26364c!important;font:700 14px/1.2 system-ui,sans-serif;text-decoration:none;white-space:nowrap}
.funtastik-workspace-nav a:hover,.funtastik-workspace-nav a:focus-visible{background:#dceaff;border-color:#a9c5ef;outline:2px solid #82a9e6;outline-offset:1px}
.funtastik-workspace-nav a[aria-current=page]{background:#dceaff;border-color:#9bbbe9;color:#174f91!important}

@media(max-width:600px){.funtastik-workspace-nav{gap:6px;padding:8px 10px}.funtastik-workspace-nav a{min-height:38px;padding:8px 11px;font-size:13px}}
`;

/* Keep the outgoing workspace from remaining visible while the next page loads. */
const transitionStyle=document.createElement("style");
transitionStyle.textContent=`
#funtastik-navigation-transition{position:fixed;inset:0;z-index:2147483000;display:grid;place-items:center;background:#f7f9fd;opacity:1;visibility:visible;transition:opacity .12s ease}
#funtastik-navigation-transition[hidden]{display:none}
#funtastik-navigation-transition .funtastik-transition-card{display:flex;flex-direction:column;align-items:center;gap:14px;padding:24px 30px;border:1px solid #dce5f0;border-radius:16px;background:#fff;box-shadow:0 12px 40px rgba(38,54,76,.12);color:#26364c;font:700 14px/1.4 system-ui,sans-serif}
#funtastik-navigation-transition .funtastik-transition-spinner{width:30px;height:30px;border:3px solid #dce5f0;border-top-color:#527fc5;border-radius:50%;animation:funtastik-nav-spin .7s linear infinite}
@keyframes funtastik-nav-spin{to{transform:rotate(360deg)}}
@media(prefers-reduced-motion:reduce){#funtastik-navigation-transition .funtastik-transition-spinner{animation:none;border-top-color:#527fc5}}
`;
document.head.appendChild(transitionStyle);
const transition=document.createElement("div");
transition.id="funtastik-navigation-transition";
transition.hidden=true;
transition.setAttribute("role","status");
transition.setAttribute("aria-live","polite");
transition.innerHTML='<div class="funtastik-transition-card"><span class="funtastik-transition-spinner" aria-hidden="true"></span><span>Opening workspace…</span></div>';
document.body.appendChild(transition);
let navigationStarted=false;
document.addEventListener("click",event=>{
 if(event.defaultPrevented||event.button!==0||event.metaKey||event.ctrlKey||event.shiftKey||event.altKey)return;
 const link=event.target.closest("a[href]");
 if(!link||link.target&&link.target!=="_self"||link.hasAttribute("download"))return;
 const target=new URL(link.href,window.location.href);
 if(target.origin!==window.location.origin)return;
 if(target.pathname===window.location.pathname&&target.search===window.location.search&&target.hash)return;
 if(!/\\.html?$/.test(target.pathname)||target.pathname===window.location.pathname&&target.search===window.location.search)return;
 navigationStarted=true;
 transition.hidden=false;
 document.documentElement.style.overflow="hidden";
},{capture:true});
window.addEventListener("pageshow",()=>{
 navigationStarted=false;
 transition.hidden=true;
 document.documentElement.style.overflow="";
});
window.addEventListener("pagehide",()=>{navigationStarted=true;});

document.head.appendChild(style);
const nav=document.createElement("nav");nav.className="funtastik-workspace-nav";nav.setAttribute("aria-label","Funtastik workspaces");
const current=location.pathname.split("/").pop()||"dashboard.html";
links.forEach(([label,href])=>{const a=document.createElement("a");a.href=href;a.textContent=label;if(current===href)a.setAttribute("aria-current","page");nav.appendChild(a);});
const header=document.querySelector("body>header, .dashboard-shell>.dash-header, .hotel-topbar, .master-appbar");
if(header){
 /* Pages with their own workspace links already have navigation. Avoid a
    duplicate second row; the shared bar is only a fallback for bare headers. */
 if(!header.querySelector("nav"))header.insertAdjacentElement("afterend",nav);
}else{document.body.insertBefore(nav,document.body.firstChild);}
})();