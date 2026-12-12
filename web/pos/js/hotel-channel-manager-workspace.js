const el=(tag,text,className)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(className)n.className=className;return n;};
const field=(label,control)=>{const wrap=el("label",undefined,"field");wrap.append(el("span",label),control);return wrap;};
const button=(label,secondary=true)=>{const b=el("button",label,secondary?"secondary":"");b.type="button";return b;};
const providers=[["booking_com","Booking.com"],["expedia","Expedia"],["agoda","Agoda"]];
const statusLabel={connected:"Connected",disconnected:"Disconnected",pending:"Pending",error:"Error"};
const modeLabel={mock:"Mock adapter",sandbox:"Sandbox",live:"Live"};

export async function mountHotelChannelManagerEntry({client,restaurant}){
 if(!client||!restaurant?.id)throw new Error("Channel Manager requires an authenticated restaurant.");
 if(!["owner","manager"].includes(String(restaurant.role||"").toLowerCase()))return ()=>{};
 const master=document.querySelector("#masterWorkspace");
 const grid=master?.querySelector(".workspace-grid");
 if(!master||!grid)throw new Error("Hotel Dashboard is unavailable.");
 const moreCard=el("div",undefined,"workspace");
 moreCard.append(el("strong","More"),el("span","Additional hotel operations and integrations."));
 const open=button("Hotel Channel Manager",false);open.style.marginTop="12px";open.style.width="100%";moreCard.append(open);grid.append(moreCard);
 const section=el("section",undefined,"card hidden");section.id="hotelChannelManagerWorkspace";
 const heading=el("div",undefined,"row between");
 const intro=el("div");intro.append(el("div","HOTEL MANAGEMENT · INTEGRATIONS","eyebrow"),el("h1",restaurant.name+" · Channel Manager"),el("p","Connect Booking.com, Expedia and Agoda. Mock connections are clearly labelled and never presented as live OTA links."));
 const back=button("Back to Hotel Dashboard");heading.append(intro,back);section.append(heading);
 const notice=el("div","Loading channel connections…","notice");notice.setAttribute("aria-live","polite");section.append(notice);
 const formCard=el("div",undefined,"workspace");formCard.append(el("h2","Channel connection"));
 const form=document.createElement("form");
 const provider=document.createElement("select");for(const [v,l] of providers)provider.append(new Option(l,v));
 const mode=document.createElement("select");for(const [v,l] of Object.entries(modeLabel))mode.append(new Option(l,v));
 const externalProperty=document.createElement("input");externalProperty.maxLength=160;externalProperty.placeholder="External hotel / property ID";
 const credentials=document.createElement("textarea");credentials.rows=3;credentials.maxLength=12000;credentials.placeholder='Optional JSON credentials (sent directly to the secure server; never saved in browser storage)';
 credentials.style.width="100%";credentials.style.padding="12px";credentials.style.border="1px solid #d5e0d9";credentials.style.borderRadius="10px";
 const save=el("button","Save connection");save.type="submit";
 const reset=button("Clear form");form.append(field("Provider",provider),field("Connection mode",mode),field("External property ID",externalProperty),field("Provider credentials (JSON)",credentials),save,reset);formCard.append(form);section.append(formCard);
 const connectionCard=el("div",undefined,"workspace");connectionCard.append(el("h2","Connected channels"));const connectionsList=el("div");connectionCard.append(connectionsList);section.append(connectionCard);
 const mappingCard=el("div",undefined,"workspace");mappingCard.append(el("h2","Room type mapping"));
 const mappingForm=document.createElement("form");const mappingConnection=document.createElement("select");const roomType=document.createElement("select");const externalRoomId=document.createElement("input");externalRoomId.maxLength=160;externalRoomId.required=true;externalRoomId.placeholder="External room type ID";const externalRoomName=document.createElement("input");externalRoomName.maxLength=160;externalRoomName.placeholder="External room type name (optional)";
 const mapSave=el("button","Save room mapping");mapSave.type="submit";mappingForm.append(field("Channel",mappingConnection),field("Funtastik room type",roomType),field("External room type ID",externalRoomId),field("External room type name",externalRoomName),mapSave);mappingCard.append(mappingForm);const mappingsList=el("div");mappingCard.append(mappingsList);section.append(mappingCard);
 const logsCard=el("div",undefined,"workspace");logsCard.append(el("h2","Integration activity"));const logsList=el("div");logsCard.append(logsList);section.append(logsCard);
 const refresh=button("Refresh");heading.append(refresh);master.after(section);
 const state={connections:[],mappings:[],logs:[],roomTypes:[],editingId:null,disposed:false,loading:false};
 const setNotice=(text,kind="notice")=>{notice.className=kind;notice.textContent=text;};
 const invoke=async(action,values={})=>{const {data,error}=await client.functions.invoke("hotel-channel-manager",{body:{restaurant_id:restaurant.id,action,...values}});if(error){let detail="";try{detail=(await error.context?.json?.())?.error||"";}catch{}throw new Error(detail||error.message||"Channel Manager request failed.");}if(!data||data.error)throw new Error(data?.error||"Channel Manager returned no data.");return data;};
 const resetForm=()=>{state.editingId=null;form.reset();provider.value="booking_com";mode.value="mock";save.textContent="Save connection";};
 const render=()=>{
  connectionsList.replaceChildren();
  if(!state.connections.length)connectionsList.append(el("p","No channel connections configured yet.","muted"));
  for(const c of state.connections){
   const row=el("div",undefined,"restaurant"),details=el("div");const providerName=providers.find(x=>x[0]===c.provider)?.[1]||c.provider;
   details.append(el("strong",providerName+" · "+(statusLabel[c.status]||c.status)),el("div",(modeLabel[c.connection_mode]||c.connection_mode)+" · Property ID: "+(c.external_property_id||"Not mapped"),"muted"));
   if(c.last_error)details.append(el("div",c.last_error,"muted"));
   const controls=el("div",undefined,"row");
   const edit=button("Edit");edit.addEventListener("click",()=>{state.editingId=c.id;provider.value=c.provider;mode.value=c.connection_mode;externalProperty.value=c.external_property_id||"";credentials.value="";save.textContent="Update connection";form.scrollIntoView({behavior:"smooth",block:"start"});});
   const test=button("Test connection",false);test.addEventListener("click",()=>void run("Testing channel",async()=>{const r=await invoke("test_connection",{connection_id:c.id});setNotice(r.message||"Connection test completed.",r.connection?.status==="connected"?"success":"notice");await load();}));
   const reconnect=button("Reconnect");reconnect.addEventListener("click",()=>void run("Requesting reconnect",async()=>{const r=await invoke("reconnect",{connection_id:c.id});setNotice(r.message||"Reconnect requested.");await load();}));
   controls.append(edit,test,reconnect);row.append(details,controls);connectionsList.append(row);
  }
  mappingConnection.replaceChildren();for(const c of state.connections)mappingConnection.append(new Option(providers.find(x=>x[0]===c.provider)?.[1]||c.provider,c.id));
  roomType.replaceChildren();for(const t of state.roomTypes)roomType.append(new Option(t.name+" · "+t.code,t.id));
  mappingsList.replaceChildren();
  const names=new Map(state.roomTypes.map(t=>[t.id,t.name]));const channels=new Map(state.connections.map(c=>[c.id,providers.find(x=>x[0]===c.provider)?.[1]||c.provider]));
  if(!state.mappings.length)mappingsList.append(el("p","No room types mapped yet.","muted"));
  for(const m of state.mappings){const row=el("div",undefined,"restaurant");row.append(el("strong",(names.get(m.room_type_id)||"Room type")+" → "+m.external_room_type_id),el("span",(channels.get(m.connection_id)||"Channel")+(m.external_room_type_name?" · "+m.external_room_type_name:""),"muted"));mappingsList.append(row);}
  logsList.replaceChildren();if(!state.logs.length)logsList.append(el("p","No integration activity recorded yet.","muted"));
  for(const log of state.logs.slice(0,30)){const row=el("div",undefined,"restaurant");row.append(el("strong",log.event_type.replaceAll("_"," ")+" · "+log.status),el("div",log.message+" · "+new Date(log.created_at).toLocaleString(),"muted"));logsList.append(row);}
 };
 const load=async()=>{if(state.loading||state.disposed)return;state.loading=true;setNotice("Loading hotel channel configuration…");try{const data=await invoke("list");state.connections=data.connections||[];state.mappings=data.mappings||[];state.logs=data.logs||[];state.roomTypes=data.room_types||[];render();setNotice("Channel Manager configuration is up to date.","success");}catch(error){setNotice(error.message||"Unable to load channel connections.","error");}finally{state.loading=false;}};
 const run=async(label,work)=>{setNotice(label+"…");try{await work();}catch(error){setNotice(error.message||"The operation failed.","error");}};
 form.addEventListener("submit",async event=>{event.preventDefault();if(!form.reportValidity())return;save.disabled=true;await run("Saving channel connection",async()=>{
  let parsedCredentials=null;if(credentials.value.trim()){try{parsedCredentials=JSON.parse(credentials.value);}catch{throw new Error("Credentials must be valid JSON.");}if(!parsedCredentials||Array.isArray(parsedCredentials)||typeof parsedCredentials!=="object")throw new Error("Credentials must be a JSON object.");}
  const data=await invoke("save_connection",{...(state.editingId?{connection_id:state.editingId}:{}),provider:provider.value,connection_mode:mode.value,external_property_id:externalProperty.value.trim(),...(parsedCredentials?{credentials:parsedCredentials}:{})});
  setNotice("Connection saved as Pending. Run Test connection to validate the selected adapter.", "success");resetForm();await load();
 });save.disabled=false;});
 reset.addEventListener("click",resetForm);
 mappingForm.addEventListener("submit",async event=>{event.preventDefault();if(!mappingForm.reportValidity())return;mapSave.disabled=true;await run("Saving room type mapping",async()=>{await invoke("save_mapping",{connection_id:mappingConnection.value,room_type_id:roomType.value,external_room_type_id:externalRoomId.value.trim(),external_room_type_name:externalRoomName.value.trim()});mappingForm.reset();await load();setNotice("Room type mapping saved.","success");});mapSave.disabled=false;});
 const showSection=async()=>{section.classList.remove("hidden");master.classList.add("hidden");await load();};
 open.addEventListener("click",showSection);back.addEventListener("click",()=>{section.classList.add("hidden");master.classList.remove("hidden");});refresh.addEventListener("click",load);
 await load();
 return()=>{state.disposed=true;moreCard.remove();section.remove();};
}
