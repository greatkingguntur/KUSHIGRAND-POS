(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');
if(!root)return;
const content=root.querySelector("[data-workspace-content]");
const operations=root.querySelector("[data-master-operations]");
if(!content||!operations)return;
const style=document.createElement("style");
style.id="master-pos-left-tile-layout";
style.textContent=`
.master-workspace-shell{display:grid;grid-template-columns:minmax(210px,260px) minmax(0,1fr);gap:16px;align-items:start;margin:16px 0 28px}
.master-workspace-sidebar{position:sticky;top:88px;display:flex;flex-direction:column;gap:8px;max-height:calc(100dvh - 110px);overflow:auto;padding:10px;background:#fff;border:1px solid #dce5f0;border-radius:14px;box-shadow:0 3px 12px rgba(38,54,76,.055)}
.master-workspace-navtile{display:flex;align-items:center;gap:10px;width:100%;min-height:48px;padding:11px 12px;text-align:left;border:1px solid #dce5f0;border-radius:10px;background:#f7f9fd;color:#26364c;font-weight:750;cursor:pointer}
.master-workspace-navtile:hover{background:#eaf2ff;border-color:#b9d0f1}
.master-workspace-navtile[aria-current=true]{background:#dceaff;border-color:#9dbce9;color:#174f91;box-shadow:inset 3px 0 #3977d5}
.master-workspace-navtile .master-nav-icon{width:26px;flex:0 0 26px;text-align:center;font-size:18px}
.master-workspace-detail{min-width:0;min-height:420px;padding:16px;background:#fff;border:1px solid #dce5f0;border-radius:14px;box-shadow:0 3px 12px rgba(38,54,76,.055)}
.master-workspace-detail>[data-master-panel]{min-width:0}
.master-workspace-detail>[data-master-panel][hidden]{display:none!important}
.master-workspace-detail .card{margin:0;box-shadow:none!important}
.master-workspace-detail .master-operations-grid,.master-workspace-detail .admin-grid{display:block;padding:0}
.master-workspace-detail .master-operations-grid>.card,.master-workspace-detail .admin-grid>.card{width:100%;margin:0 0 12px}
.master-workspace-detail .service-views{width:100%;margin:0}
.master-workspace-empty{padding:28px;text-align:center;color:#596b82}
@media(max-width:760px){
 .master-workspace-shell{grid-template-columns:1fr;gap:10px}
 .master-workspace-sidebar{position:static;max-height:none;display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:7px;padding:8px}
 .master-workspace-navtile{min-width:0;min-height:54px;padding:8px;font-size:.82rem}
 .master-workspace-detail{padding:10px;min-height:320px}
}
@media(max-width:380px){.master-workspace-sidebar{grid-template-columns:1fr}}
`;
document.head.append(style);
const shell=document.createElement("div");shell.className="master-workspace-shell";
const sidebar=document.createElement("nav");sidebar.className="master-workspace-sidebar";sidebar.setAttribute("aria-label","Master POS modules");
const detail=document.createElement("section");detail.className="master-workspace-detail";detail.dataset.masterDetail="";detail.setAttribute("aria-label","Selected Master POS module");
shell.append(sidebar,detail);
const overview=operations.querySelector(".master-overview");
const lead=operations.querySelector(".lead");
(lead||overview||operations).after(shell);
const entries=new Map();let activeId=null;let sequence=0;
const empty=document.createElement("div");empty.className="master-workspace-empty";empty.textContent="Select a module tile on the left to open its workspace here.";detail.append(empty);
const icons=["📂","🍽️","🧾","🪑","👥","🖥️","🏨","📊"];
function addPanel(panel,label,icon){
 if(!panel||entries.has(panel))return;
 const id="master-module-"+(++sequence);
 const button=document.createElement("button");button.type="button";button.className="master-workspace-navtile";button.dataset.target=id;button.setAttribute("aria-controls",id);button.setAttribute("aria-current","false");
 const glyph=document.createElement("span");glyph.className="master-nav-icon";glyph.textContent=icon||icons[(sequence-1)%icons.length];
 const text=document.createElement("span");text.textContent=label;
 button.append(glyph,text);sidebar.append(button);
 const wrapper=document.createElement("div");wrapper.dataset.masterPanel="";wrapper.id=id;wrapper.hidden=true;wrapper.append(panel);detail.append(wrapper);
 entries.set(panel,{id,button,wrapper,label});
 button.addEventListener("click",()=>{
  if(panel.dataset.roomServiceTile==="true"){
   const open=panel.querySelector("button");if(open)open.click();
   select(panel);
  }else select(panel);
 });
 
}
function select(panel){
 const entry=entries.get(panel);if(!entry)return;
 activeId=entry.id;
 for(const [p,e] of entries){const active=p===panel;e.wrapper.hidden=!active;e.button.setAttribute("aria-current",String(active));}
 empty.hidden=true;
 const room=root.querySelector("#hospitalityRoomServiceWorkspace");if(room)room.hidden=!(panel.dataset.roomServiceTile==="true");
}
function labelFor(panel){
 const heading=panel.querySelector(":scope > h2,:scope > h3")||panel.querySelector("h2,h3");
 return (heading?.textContent||"Master POS").trim().replace(/\s+/g," ");
}
function scan(){
 const grids=[...operations.querySelectorAll(":scope > .master-operations-grid"),...content.querySelectorAll(":scope > .admin-grid")];
 for(const grid of grids){
  for(const panel of [...grid.querySelectorAll(":scope > article.card")]){
   const isRoom=/Room Service/i.test(labelFor(panel));
   if(isRoom)panel.dataset.roomServiceTile="true";
   addPanel(panel,isRoom?"Room Service":labelFor(panel),isRoom?"🏨":null);
  }
  if(grid.querySelectorAll(":scope > article.card").length===0)grid.hidden=true;
 }
 const service=operations.querySelector(".service-views");
 if(service)addPanel(service,"Table & Order Operations","📋");
 const roomSection=root.querySelector("#hospitalityRoomServiceWorkspace");
 if(roomSection&&roomSection.parentElement!==detail){roomSection.hidden=true;detail.append(roomSection);}
}
scan();
const observer=new MutationObserver(()=>scan());
observer.observe(operations,{childList:true,subtree:true});
observer.observe(root,{childList:true,subtree:true});
root.addEventListener("funtastik:workspace-ready",scan);
})();
