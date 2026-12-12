(function(){
"use strict";
if(document.querySelector(".funtastik-workspace-nav"))return;
const links=[
["Dashboard","dashboard.html"],["Master POS","master-pos.html"],["Billing POS","billing-pos.html"],["Waiter POS","waiter-pos.html"],["Kitchen POS","kitchen-pos.html"],["Hotel POS","hotel-dashboard.html"],["Hotel Master","hotel-master-pos.html"],["Reports","reports.html"]
];
const style=document.createElement("style");
style.textContent=`
.funtastik-workspace-nav{position:sticky;top:0;z-index:10000;display:flex;align-items:center;gap:8px;flex-wrap:nowrap;overflow-x:auto;padding:9px max(16px,calc((100vw - 1500px)/2));background:rgba(255,255,255,.97);border-bottom:1px solid #d8e2ef;box-shadow:0 3px 12px rgba(38,54,76,.08);scrollbar-width:thin;backdrop-filter:blur(12px)}
.funtastik-workspace-nav a{display:inline-flex;align-items:center;justify-content:center;flex:0 0 auto;min-height:40px;padding:8px 14px;border:1px solid #d3dfef;border-radius:9px;background:#edf3fc;color:#26364c!important;font:700 14px/1.2 system-ui,sans-serif;text-decoration:none;white-space:nowrap}
.funtastik-workspace-nav a:hover,.funtastik-workspace-nav a:focus-visible{background:#dceaff;border-color:#a9c5ef;outline:2px solid #82a9e6;outline-offset:1px}
.funtastik-workspace-nav a[aria-current=page]{background:#dceaff;border-color:#9bbbe9;color:#174f91!important}
body.restaurant-app .workspace-grid{display:none!important}
@media(max-width:600px){.funtastik-workspace-nav{gap:6px;padding:8px 10px}.funtastik-workspace-nav a{min-height:38px;padding:8px 11px;font-size:13px}}
`;
document.head.appendChild(style);
const nav=document.createElement("nav");nav.className="funtastik-workspace-nav";nav.setAttribute("aria-label","Funtastik workspaces");
const current=location.pathname.split("/").pop()||"dashboard.html";
links.forEach(([label,href])=>{const a=document.createElement("a");a.href=href;a.textContent=label;if(current===href)a.setAttribute("aria-current","page");nav.appendChild(a);});
const header=document.querySelector("body>header, .dashboard-shell>.dash-header, .hotel-topbar, .master-appbar");
if(header){header.insertAdjacentElement("afterend",nav);}else{document.body.insertBefore(nav,document.body.firstChild);}
})();