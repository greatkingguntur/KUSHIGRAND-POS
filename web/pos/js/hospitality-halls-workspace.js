import { validateHall } from "./hospitality-hall-policy.js";
const make=(tag,text,cls)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(cls)n.className=cls;return n;};
const field=(label,control)=>{const n=make("label",undefined,"field");n.append(make("span",label),control);return n;};
const input=(type,value="")=>{const n=document.createElement("input");n.type=type;n.value=value;return n;};
const arrangements=[["theatre","Theatre"],["classroom","Classroom"],["u_shape","U-shape"],["conference","Conference"],["birthday_party","Birthday party"]];
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const money=p=>"₹"+(Number(p||0)/100).toFixed(2);
export async function mountHospitalityHallsEntry({client,restaurant}){
 if(!client||!uuid.test(String(restaurant?.id||"")))throw new Error("Function Hall Management requires an authenticated restaurant.");
 if(!["owner","manager"].includes(restaurant.role))return()=>{};
 const master=document.querySelector("#masterWorkspace"),grid=master?.querySelector(".workspace-grid");
 if(!grid)throw new Error("Master POS workspace is unavailable.");
 const tile=make("div",undefined,"workspace"),open=make("button","Open Function Hall Management","secondary");open.type="button";open.style.width="100%";
 tile.append(make("strong","Hospitality · Function Halls"),make("span","Configure halls, capacities, facilities, seating and rental tariffs."),open);grid.append(tile);
 const section=make("section");section.id="hospitalityHallsWorkspace";section.className="card hidden";
 const header=make("div",undefined,"row between"),heading=make("div");heading.append(make("div","HOSPITALITY MANAGEMENT","eyebrow"),make("h1",restaurant.name+" · Function Hall Management"),make("p","Manage hall inventory, facilities, seating arrangements and hourly, half-day and full-day rental rates."));
 const back=make("button","Back to Master POS","secondary");back.type="button";header.append(heading,back);section.append(header);
 const notice=make("div","Loading function halls…","notice");notice.setAttribute("aria-live","polite");section.append(notice);
 const setNotice=(s,c="notice")=>{notice.className=c;notice.textContent=s;};
 const invoke=async(action,values={})=>{const {data,error}=await client.functions.invoke("hospitality-hall-management",{body:{restaurant_id:restaurant.id,action,...values}});if(error)throw error;if(!data||data.error)throw new Error(data?.error||error?.message||"Function Hall request failed.");return data;};
 const formCard=make("div",undefined,"workspace");formCard.append(make("h2","Configure function hall"));
 const form=document.createElement("form"),name=input("text"),description=input("text"),capacity=input("number","100"),facilities=input("text");
 name.required=true;name.maxLength=120;name.placeholder="Grand Hall";description.maxLength=1000;description.placeholder="Description";capacity.min="1";capacity.max="10000";capacity.step="1";capacity.required=true;facilities.placeholder="Projector, stage, AC, sound system";
 const rates=["hourly_rent_paise","half_day_rent_paise","full_day_rent_paise"].map(()=>input("number","0"));
 for(const r of rates){r.min="0";r.step="0.01";r.required=true;}
 const checks=arrangements.map(([value,label])=>{const wrap=make("label");const box=document.createElement("input");box.type="checkbox";box.value=value;wrap.append(box,document.createTextNode(" "+label));return {wrap,box,value};});
 const seating=make("div",undefined,"row");for(const c of checks)seating.append(c.wrap);
 const submit=make("button","Add hall"),cancel=make("button","Cancel edit","secondary");submit.type="submit";cancel.type="button";cancel.classList.add("hidden");
 form.append(field("Hall name",name),field("Description",description),field("Capacity",capacity),field("Facilities (comma separated)",facilities),field("Hourly rent (₹)",rates[0]),field("Half-day rent (₹)",rates[1]),field("Full-day rent (₹)",rates[2]),field("Seating arrangements",seating),submit,cancel);formCard.append(form);section.append(formCard);
 const list=make("div",undefined,"workspace-grid");section.append(make("h2","Configured halls"),list);master.after(section);
 const state={halls:[],editing:null,loading:false,disposed:false};
 const reset=()=>{state.editing=null;form.reset();capacity.value="100";rates.forEach(x=>x.value="0");submit.textContent="Add hall";cancel.classList.add("hidden");};
 const render=()=>{list.replaceChildren();if(!state.halls.length){list.append(make("p","No function halls configured yet.","muted"));return;}
 for(const h of state.halls){const card=make("article",undefined,"workspace");card.append(make("strong",h.name),make("p",h.description||"No description"),make("div",h.capacity+" people · "+(h.facilities||[]).join(" · "),"muted"),make("div",(h.seating_arrangements||[]).map(v=>arrangements.find(x=>x[0]===v)?.[1]||v).join(" · "),"muted"),make("div","Hourly "+money(h.hourly_rent_paise)+" · Half-day "+money(h.half_day_rent_paise)+" · Full-day "+money(h.full_day_rent_paise),"muted"));
 const actions=make("div",undefined,"row"),edit=make("button","Edit","secondary"),deactivate=make("button","Deactivate","secondary");edit.type=deactivate.type="button";
 edit.addEventListener("click",()=>{state.editing=h.id;name.value=h.name;description.value=h.description||"";capacity.value=String(h.capacity);facilities.value=(h.facilities||[]).join(", ");rates[0].value=(h.hourly_rent_paise/100).toFixed(2);rates[1].value=(h.half_day_rent_paise/100).toFixed(2);rates[2].value=(h.full_day_rent_paise/100).toFixed(2);for(const c of checks)c.box.checked=(h.seating_arrangements||[]).includes(c.value);submit.textContent="Save hall";cancel.classList.remove("hidden");form.scrollIntoView({behavior:"smooth",block:"start"});});
 deactivate.addEventListener("click",async()=>{if(!window.confirm("Deactivate "+h.name+"? Existing booking history will be retained."))return;deactivate.disabled=true;try{await invoke("deactivate",{hall_id:h.id});setNotice("Hall deactivated.","success");await load();}catch(e){setNotice(e.message||"Unable to deactivate hall.","error");}finally{deactivate.disabled=false;}});
 actions.append(edit,deactivate);card.append(actions);list.append(card);}};
 const load=async()=>{if(state.loading||state.disposed)return;state.loading=true;setNotice("Loading function halls…");try{const data=await invoke("list");state.halls=Array.isArray(data.halls)?data.halls:[];render();setNotice("Function halls are up to date.","success");}catch(e){setNotice(e.message||"Unable to load function halls.","error");}finally{state.loading=false;}};
 form.addEventListener("submit",async e=>{e.preventDefault();if(!form.reportValidity())return;submit.disabled=true;try{const values=validateHall({name:name.value,capacity:capacity.value,baseTariffPaise:0,facilities:facilities.value.split(",")});values.description=description.value.trim();values.seating_arrangements=checks.filter(c=>c.box.checked).map(c=>c.value);values.hourly_rent_paise=Math.round(Number(rates[0].value)*100);values.half_day_rent_paise=Math.round(Number(rates[1].value)*100);values.full_day_rent_paise=Math.round(Number(rates[2].value)*100);if([values.hourly_rent_paise,values.half_day_rent_paise,values.full_day_rent_paise].some(v=>!Number.isSafeInteger(v)||v<0))throw new Error("Enter valid non-negative hall rental rates.");await invoke(state.editing?"update":"create",{...(state.editing?{hall_id:state.editing}:{}),...values});setNotice(state.editing?"Hall updated.":"Hall created.","success");reset();await load();}catch(e){setNotice(e.message||"Unable to save hall.","error");}finally{submit.disabled=false;}});
 cancel.addEventListener("click",reset);open.addEventListener("click",async()=>{section.classList.remove("hidden");master.classList.add("hidden");await load();});back.addEventListener("click",()=>{section.classList.add("hidden");master.classList.remove("hidden");});
 await load();return()=>{state.disposed=true;tile.remove();section.remove();};
}
