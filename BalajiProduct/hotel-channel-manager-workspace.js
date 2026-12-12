const el=(tag,text,className)=>{const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(className)n.className=className;return n;};
const field=(label,control)=>{const wrap=el("label",undefined,"field");wrap.append(el("span",label),control);return wrap;};
const button=(label,secondary=true)=>{const b=el("button",label,secondary?"secondary":"");b.type="button";return b;};
const providers=[["booking_com","Booking.com"],["expedia","Expedia"],["agoda","Agoda"]];
const statusLabel={connected:"Connected",disconnected:"Disconnected",pending:"Pending",error:"Error"};
const modeLabel={mock:"Mock adapter",sandbox:"Sandbox",live:"Live"};

export async function mountHotelChannelManagerEntry({client,restaurant}){
 if(!client||!restaurant?.id)throw new Error("Channel Manager requires an authenticated restaurant.");
 if(!["owner","manager"].includes(String(restaurant.role||"").toLowerCase()))return ()=>{};
 const hotelNav=document.querySelector("#hotelChannelManagerNav");
 const master=document.querySelector("#masterWorkspace")||(hotelNav?document.querySelector(".content"):null);
 const grid=master?.querySelector(".workspace-grid");
 if(!master||(!grid&&!hotelNav))throw new Error("Hotel Master workspace is unavailable.");
 const moreCard=el("div",undefined,"workspace");
 let open;
 if(hotelNav){open=hotelNav;}else{moreCard.append(el("strong","More"),el("span","Additional hotel operations and integrations."));open=button("Hotel Channel Manager",false);open.style.marginTop="12px";open.style.width="100%";moreCard.append(open);grid.append(moreCard);}
 const section=el("section",undefined,"panel hidden");section.id="hotelChannelManagerWorkspace";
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
 const calendarCard=el("div",undefined,"workspace");calendarCard.append(el("h2","Central inventory calendar"));
 const calendarControls=el("div",undefined,"row");
 const calendarConnection=document.createElement("select"),calendarDate=document.createElement("input"),calendarView=document.createElement("select");
 calendarDate.type="date";calendarDate.value=new Date(Date.now()-new Date().getTimezoneOffset()*60000).toISOString().slice(0,10);
 for(const [v,l] of [["daily","Daily"],["weekly","Weekly"],["monthly","Monthly"]])calendarView.append(new Option(l,v));
 const calendarLoad=button("Load calendar",false);calendarControls.append(field("Channel",calendarConnection),field("Date",calendarDate),field("View",calendarView),calendarLoad);calendarCard.append(calendarControls);
 const calendarTable=el("div");calendarCard.append(calendarTable);section.append(calendarCard);
 const inventoryCard=el("div",undefined,"workspace");inventoryCard.append(el("h2","Bulk inventory update"));
 const inventoryForm=document.createElement("form"),inventoryConnection=document.createElement("select"),inventoryType=document.createElement("select"),inventoryScope=document.createElement("select"),inventoryRoom=document.createElement("select"),inventoryStart=document.createElement("input"),inventoryEnd=document.createElement("input"),inventoryAllotment=document.createElement("input"),inventoryStatus=document.createElement("select"),inventoryMin=document.createElement("input"),inventoryMax=document.createElement("input");
 inventoryStart.type=inventoryEnd.type="date";inventoryAllotment.type=inventoryMin.type=inventoryMax.type="number";inventoryAllotment.min="0";inventoryMin.min=inventoryMax.min="1";inventoryAllotment.placeholder="No cap";inventoryMin.placeholder="No override";inventoryMax.placeholder="No limit";
 for(const [v,l] of [["room_type","Entire room type"],["room","Individual room"]])inventoryScope.append(new Option(l,v));
 inventoryStatus.append(new Option("Use actual room status",""),new Option("Blocked","blocked"),new Option("Out of service","out_of_service"));
 const invStop=document.createElement("input"),invCta=document.createElement("input"),invCtd=document.createElement("input");invStop.type=invCta.type=invCtd.type="checkbox";inventoryRoom.disabled=true;
 const invSubmit=el("button","Save inventory controls");invSubmit.type="submit";
 inventoryForm.append(field("Channel",inventoryConnection),field("Room type",inventoryType),field("Inventory scope",inventoryScope),field("Individual room (optional)",inventoryRoom),field("Start date",inventoryStart),field("End date",inventoryEnd),field("Channel allotment (blank = actual availability)",inventoryAllotment),field("Status override",inventoryStatus),field("Minimum stay (nights)",inventoryMin),field("Maximum stay (nights)",inventoryMax),field("Stop sell",invStop),field("Closed to arrival",invCta),field("Closed to departure",invCtd),invSubmit);inventoryCard.append(inventoryForm);section.append(inventoryCard);
 const rateMappingCard=el("div",undefined,"workspace");rateMappingCard.append(el("h2","Rate plan mapping validation"));
 const rateMappingForm=document.createElement("form"),rateMappingConnection=document.createElement("select"),rateMappingTariff=document.createElement("select"),externalRateId=document.createElement("input"),externalRateName=document.createElement("input"),rateMappingSubmit=el("button","Validate and map rate plan");rateMappingSubmit.type="submit";externalRateId.required=true;externalRateId.maxLength=160;externalRateId.placeholder="External rate plan ID";externalRateName.maxLength=160;externalRateName.placeholder="External rate plan name (optional)";
 rateMappingForm.append(field("Channel",rateMappingConnection),field("Funtastik rate plan",rateMappingTariff),field("External rate plan ID",externalRateId),field("External rate plan name",externalRateName),rateMappingSubmit);rateMappingCard.append(rateMappingForm);const rateMappingList=el("div");rateMappingCard.append(rateMappingList);section.append(rateMappingCard);
 const rateCard=el("div",undefined,"workspace");rateCard.append(el("h2","Bulk rate calendar update"));
 const rateForm=document.createElement("form"),rateConnection=document.createElement("select"),rateTariff=document.createElement("select"),rateStart=document.createElement("input"),rateEnd=document.createElement("input"),nightlyRate=document.createElement("input"),extraAdult=document.createElement("input"),extraChild=document.createElement("input"),ratePattern=document.createElement("select"),rateMin=document.createElement("input"),rateMax=document.createElement("input"),seasonLabel=document.createElement("input");
 rateStart.type=rateEnd.type="date";nightlyRate.type=extraAdult.type=extraChild.type=rateMin.type=rateMax.type="number";nightlyRate.min=extraAdult.min=extraChild.min="0";nightlyRate.step=extraAdult.step=extraChild.step="0.01";rateMin.min=rateMax.min="1";nightlyRate.required=true;seasonLabel.maxLength=80;seasonLabel.placeholder="e.g. Summer 2027 / Festival season";
 for(const [v,l] of [["all","All days"],["weekdays","Weekdays (Mon–Fri)"],["weekends","Weekends (Sat–Sun)"]])ratePattern.append(new Option(l,v));
 const rateRefund=document.createElement("input"),rateCta=document.createElement("input"),rateCtd=document.createElement("input");rateRefund.type=rateCta.type=rateCtd.type="checkbox";rateRefund.checked=true;
 const rateSubmit=el("button","Validate and save rates");rateSubmit.type="submit";
 rateForm.append(field("Channel",rateConnection),field("Funtastik rate plan",rateTariff),field("Start date",rateStart),field("End date",rateEnd),field("Apply to",ratePattern),field("Nightly rate (₹)",nightlyRate),field("Extra adult (₹)",extraAdult),field("Extra child (₹)",extraChild),field("Minimum stay (nights)",rateMin),field("Maximum stay (nights)",rateMax),field("Season label (optional)",seasonLabel),field("Refundable rate plan",rateRefund),field("Closed to arrival",rateCta),field("Closed to departure",rateCtd),rateSubmit);rateCard.append(rateForm);section.append(rateCard);
 const rateListCard=el("div",undefined,"workspace");rateListCard.append(el("h2","Saved rate calendar"));const rateList=el("div");rateListCard.append(rateList);section.append(rateListCard);
 const logsCard=el("div",undefined,"workspace");logsCard.append(el("h2","Integration activity"));const logsList=el("div");logsCard.append(logsList);section.append(logsCard);
 const syncCard=el("div",undefined,"workspace");syncCard.append(el("h2","Reservation import and synchronization"));
 const syncForm=document.createElement("form"),syncConnection=document.createElement("select"),syncEventId=document.createElement("input"),syncEventType=document.createElement("select"),syncPayload=document.createElement("textarea"),syncSubmit=el("button","Import / synchronize reservation");syncSubmit.type="submit";
 syncEventId.required=true;syncEventId.maxLength=200;syncEventId.value="manual-"+crypto.randomUUID();syncEventId.placeholder="Unique external event ID";
 for(const [v,l] of [["reservation.created","New booking"],["reservation.modified","Booking modification"],["reservation.cancelled","Booking cancellation"]])syncEventType.append(new Option(l,v));
 syncPayload.rows=10;syncPayload.required=true;syncPayload.maxLength=50000;syncPayload.style.width="100%";syncPayload.style.padding="12px";syncPayload.style.border="1px solid #d5e0d9";syncPayload.style.borderRadius="10px";
 syncPayload.placeholder=JSON.stringify({external_reservation_id:"BOOKING-123",external_room_type_id:"EXT-ROOM-1",check_in_date:"2027-01-10",check_out_date:"2027-01-12",adults:2,children:0,rooms_count:1,nightly_rate:2500,guest:{full_name:"Guest Name",email:"guest@example.com",phone:"+919876543210"},special_requests:"Late arrival"},null,2);
 syncForm.append(field("Channel (mock / sandbox)",syncConnection),field("Unique event ID",syncEventId),field("Event type",syncEventType),field("Normalized reservation JSON",syncPayload),syncSubmit);
 syncCard.append(syncForm,el("p","Manual import is intended for mock and sandbox testing. Live channel events must use the signed webhook endpoint.","muted"));section.append(syncCard);
 const syncHistoryCard=el("div",undefined,"workspace");syncHistoryCard.append(el("h2","Synchronization history and retries"));const syncHistoryList=el("div");syncHistoryCard.append(syncHistoryList);section.append(syncHistoryCard);
 const channelNotificationsCard=el("div",undefined,"workspace");channelNotificationsCard.append(el("h2","Reception and housekeeping notifications"));const channelNotificationsList=el("div");channelNotificationsCard.append(channelNotificationsList);section.append(channelNotificationsCard);
 const revenueCard=el("div",undefined,"workspace");revenueCard.append(el("h2","Revenue intelligence and forecast"));
 const revenueControls=el("div",undefined,"row"),revenueFrom=document.createElement("input"),revenueTo=document.createElement("input"),revenueLoad=button("Load revenue report",false),revenueExport=button("Export report CSV");
 revenueFrom.type=revenueTo.type="date";revenueTo.value=new Date().toISOString().slice(0,10);revenueFrom.value=new Date(Date.now()-29*86400000).toISOString().slice(0,10);
 revenueControls.append(field("From",revenueFrom),field("To",revenueTo),revenueLoad,revenueExport);
 const revenueSummary=el("div"),revenueChannels=el("div"),revenueForecast=el("div"),revenueRecommendation=el("div");
 revenueCard.append(revenueControls,revenueSummary,el("h3","Revenue by booking channel"),revenueChannels,el("h3","7 / 30 / 90-day forecast (estimates)"),revenueForecast,el("h3","Rate recommendation"),revenueRecommendation);section.append(revenueCard);
 let revenueReport=null;
 const loadRevenue=async()=>{
  if(!revenueFrom.value||!revenueTo.value||revenueTo.value<revenueFrom.value){setNotice("Choose a valid revenue report date range.","error");return;}
  revenueLoad.disabled=true;
  try{
   const response=await invoke("revenue_intelligence",{from_date:revenueFrom.value,to_date:revenueTo.value});revenueReport=response.report||{};
   const a=revenueReport.actual||{},fmt=n=>"₹"+Number(n||0).toLocaleString("en-IN",{maximumFractionDigits:2});
   revenueSummary.replaceChildren();const metrics=[["Occupancy",Number(a.occupancy_percent||0).toFixed(1)+"%"],["ADR",fmt(a.adr)],["RevPAR",fmt(a.revpar)],["Room revenue",fmt(a.room_revenue)],["Payments collected",fmt(a.collected_payments)],["Folio outstanding",fmt(a.folio_outstanding)],["Cancellations",String(a.cancelled||0)],["No-shows",String(a.no_shows||0)]];
   for(const [label,value] of metrics){const item=el("div",undefined,"metric");item.append(el("span",label),el("strong",value));revenueSummary.append(item);}
   revenueChannels.replaceChildren();for(const item of revenueReport.channels||[]){revenueChannels.append(el("p",item.channel+" · "+item.reservations+" bookings · "+fmt(item.booked_revenue)+" booked · "+(item.cancelled||0)+" cancelled · "+(item.no_shows||0)+" no-shows"));}
   revenueForecast.replaceChildren();for(const item of revenueReport.forecast||[]){revenueForecast.append(el("p",item.horizon_days+" days · "+Number(item.estimated_occupancy_percent||0).toFixed(1)+"% estimated occupancy · "+fmt(item.estimated_adr)+" estimated ADR · "+fmt(item.estimated_room_revenue)+" estimated room revenue · "+item.classification));}
   const rec=revenueReport.rate_recommendation||{};revenueRecommendation.textContent=(rec.action||"hold").replaceAll("_"," ")+" · "+Number(rec.suggested_adjustment_percent||0)+"% suggested adjustment · "+(rec.basis||"");
   setNotice("Revenue report loaded. Forecast values are estimates; actual collections are reported separately from booked room revenue.","success");
  }catch(error){setNotice(error.message||"Unable to load revenue intelligence.","error");}
  finally{revenueLoad.disabled=false;}
 };
 revenueLoad.addEventListener("click",loadRevenue);
 revenueExport.addEventListener("click",()=>{
  if(!revenueReport)return;const rows=[["Section","Metric","Value"],...Object.entries(revenueReport.actual||{}).map(([k,v])=>["Actual",k,v]),...(revenueReport.channels||[]).map(x=>["Channel",x.channel,JSON.stringify(x)]),...(revenueReport.forecast||[]).map(x=>["Forecast",x.horizon_days+" days",JSON.stringify(x)]),["Direct versus OTA","counts",JSON.stringify(revenueReport.direct_vs_ota||{})],["Recommendation","rate",JSON.stringify(revenueReport.rate_recommendation||{})]];
  const csv=rows.map(row=>row.map(v=>'"'+String(v??"").replace(/"/g,'""')+'"').join(",")).join("\n"),blob=new Blob([csv],{type:"text/csv;charset=utf-8"}),url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download="hotel-revenue-intelligence.csv";a.click();URL.revokeObjectURL(url);
 });
 const reconciliationCard=el("div",undefined,"workspace");reconciliationCard.append(el("h2","Inventory reconciliation and conflict recovery"));
 const reconcileControls=el("div",undefined,"row"),reconcileStart=document.createElement("input"),reconcileDays=document.createElement("input"),reconcileButton=button("Run reconciliation",false),reloadRecovery=button("Refresh recovery queues");
 reconcileStart.type="date";reconcileStart.value=new Date().toISOString().slice(0,10);reconcileDays.type="number";reconcileDays.min="1";reconcileDays.max="366";reconcileDays.value="90";
 reconcileControls.append(field("Start date",reconcileStart),field("Days to check",reconcileDays),reconcileButton,reloadRecovery);
 const conflictsList=el("div"),availabilityJobsList=el("div");reconciliationCard.append(reconcileControls,el("h3","Open inventory conflicts"),conflictsList,el("h3","Outbound availability queue"),availabilityJobsList);section.append(reconciliationCard);
 const refresh=button("Refresh");heading.append(refresh);section.style.gridColumn="2 / -1";master.after(section);
 const state={connections:[],mappings:[],logs:[],roomTypes:[],tariffs:[],rateMappings:[],rooms:[],calendar:[],rates:[],syncEvents:[],syncJobs:[],channelNotifications:[],editingId:null,disposed:false,loading:false,calendarLoading:false,syncLoading:false};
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
  rateMappingList.replaceChildren();if(!state.rateMappings.length)rateMappingList.append(el("p","No rate plans mapped yet. Map a room type first, then validate each rate plan.","muted"));
  for(const mapping of state.rateMappings){const tariff=state.tariffs.find(t=>t.id===mapping.tariff_id),connection=state.connections.find(x=>x.id===mapping.connection_id);rateMappingList.append(el("div",(tariff?.name||"Rate plan")+" → "+mapping.external_rate_plan_id+" · "+(providers.find(x=>x[0]===connection?.provider)?.[1]||"Channel"),"muted"));}
  logsList.replaceChildren();if(!state.logs.length)logsList.append(el("p","No integration activity recorded yet.","muted"));
  for(const log of state.logs.slice(0,30)){const row=el("div",undefined,"restaurant");row.append(el("strong",log.event_type.replaceAll("_"," ")+" · "+log.status),el("div",log.message+" · "+new Date(log.created_at).toLocaleString(),"muted"));logsList.append(row);}
 };
 const fillSelect=(select,items,label,value,placeholder)=>{const previous=select.value;select.replaceChildren();if(placeholder)select.append(new Option(placeholder,""));for(const item of items)select.append(new Option(label(item),item[value]));if(items.some(item=>item[value]===previous))select.value=previous;};
 const syncSelectors=()=>{
  for(const select of [calendarConnection,inventoryConnection,rateMappingConnection,rateConnection])fillSelect(select,state.connections,c=>providers.find(x=>x[0]===c.provider)?.[1]||c.provider,"id","Select channel");fillSelect(syncConnection,state.connections,c=>(providers.find(x=>x[0]===c.provider)?.[1]||c.provider)+" · "+c.connection_mode,"id","Select channel");
  for(const select of [inventoryType])fillSelect(select,state.roomTypes,t=>t.name+" · "+t.code,"id","Select room type");
  for(const select of [rateMappingTariff,rateTariff])fillSelect(select,state.tariffs,t=>t.name+" · "+t.rate_plan+" · ₹"+Number(t.base_rate).toFixed(2),"id","Select rate plan");
  fillSelect(inventoryRoom,state.rooms,r=>r.room_number+" · "+(state.roomTypes.find(t=>t.id===r.room_type_id)?.name||"Room"),"id","Select individual room");
 };
 const range=()=>{const start=calendarDate.value;if(!start)return null;const d=new Date(start+"T00:00:00Z");let end=start;if(calendarView.value==="weekly")end=new Date(d.getTime()+6*86400000).toISOString().slice(0,10);else if(calendarView.value==="monthly"){const monthStart=new Date(Date.UTC(d.getUTCFullYear(),d.getUTCMonth(),1));const next=new Date(Date.UTC(d.getUTCFullYear(),d.getUTCMonth()+1,0));return {start:monthStart.toISOString().slice(0,10),end:next.toISOString().slice(0,10)};}return {start,end};};
 const loadCalendar=async()=>{if(state.calendarLoading||state.disposed)return;const dates=range();if(!dates)return;const connectionId=calendarConnection.value||inventoryConnection.value||rateConnection.value;if(!connectionId){calendarTable.replaceChildren(el("p","Create a channel connection to view its inventory calendar.","muted"));return;}state.calendarLoading=true;setNotice("Calculating availability from hotel rooms and reservations…");try{const data=await invoke("calendar",{connection_id:connectionId,start_date:dates.start,end_date:dates.end});state.calendar=data.inventory||[];state.rooms=data.rooms||[];state.rates=data.rates||[];syncSelectors();renderCalendar();renderRates();setNotice("Calendar reflects actual hotel rooms, active reservations and channel inventory overrides.","success");}catch(error){setNotice(error.message||"Unable to load inventory calendar.","error");}finally{state.calendarLoading=false;}};
 const renderCalendar=()=>{
  calendarTable.replaceChildren();if(!state.calendar.length){calendarTable.append(el("p","No active rooms are configured for this date range.","muted"));return;}
  const table=document.createElement("table");const head=document.createElement("tr");for(const title of ["Date","Room type","Total","Available","Reserved","Occupied","Blocked","Out of service","Channel allotment","Sellable"])head.append(el("th",title));table.append(head);
  for(const item of state.calendar){const row=document.createElement("tr");const values=[item.date,state.roomTypes.find(t=>t.id===item.room_type_id)?.name||"Room type",item.total_units,item.available_units,item.reserved_units,item.occupied_units,item.blocked_units,item.out_of_service_units,item.allotment===null?"Actual":item.allotment,item.effective_available];for(const value of values)row.append(el("td",String(value)));table.append(row);}
  calendarTable.append(table);
  const roomDetails=document.createElement("details");roomDetails.append(el("summary","Show individual room status"));const roomList=el("div");
  const grouped=new Map();for(const day of state.calendar){for(const room of day.rooms||[]){if(!grouped.has(day.date))grouped.set(day.date,[]);grouped.get(day.date).push(room);}}
  for(const [date,rooms] of grouped){roomList.append(el("strong",date));for(const room of rooms)roomList.append(el("div",room.room_number+" · "+(state.roomTypes.find(t=>t.id===room.room_type_id)?.name||"Room")+" · "+room.status,"muted"));}
  roomDetails.append(roomList);calendarTable.append(roomDetails);
 };
 const renderRates=()=>{
  rateList.replaceChildren();if(!state.rates.length){rateList.append(el("p","No daily rate overrides in this date range. Base tariff rates remain active.","muted"));return;}
  const table=document.createElement("table");const head=document.createElement("tr");for(const title of ["Date","Rate plan","Nightly rate","Extra adult","Extra child","Refundable","Min stay","Max stay","Season"])head.append(el("th",title));table.append(head);
  for(const rate of state.rates){const tariff=state.tariffs.find(t=>t.id===rate.tariff_id);const row=document.createElement("tr");for(const value of [rate.stay_date,tariff?.name||"Rate plan","₹"+Number(rate.nightly_rate).toFixed(2),"₹"+Number(rate.extra_adult_rate).toFixed(2),"₹"+Number(rate.extra_child_rate).toFixed(2),rate.is_refundable?"Yes":"No",rate.minimum_stay_nights,rate.maximum_stay_nights??"—",rate.season_label||"—"])row.append(el("td",String(value)));table.append(row);}rateList.append(table);
 };
 const renderSyncHistory=()=>{
  syncHistoryList.replaceChildren();
  if(!state.syncEvents.length){syncHistoryList.append(el("p","No external reservation events received yet.","muted"));return;}
  const table=document.createElement("table"),head=document.createElement("tr");
  for(const title of ["Received","Provider","External event","Type","Status","Attempts","Error","Action"])head.append(el("th",title));table.append(head);
  for(const item of state.syncEvents){const row=document.createElement("tr");for(const value of [new Date(item.received_at).toLocaleString(),item.provider,item.provider_event_id,item.event_type,item.status,item.attempts,item.last_error||"—"])row.append(el("td",String(value)));
   const actionCell=el("td");if(item.status==="failed"){const retry=button("Retry",false);retry.addEventListener("click",async()=>{retry.disabled=true;await run("Retrying failed reservation event",async()=>{const result=await invoke("retry_event",{event_id:item.id});await loadSyncHistory();if(result.result?.ok===false)setNotice(result.result.error||"Retry failed; event remains queued for retry.","error");else setNotice("Reservation event retry completed.","success");});retry.disabled=false;});actionCell.append(retry);}else actionCell.append(el("span",item.status==="processed"?"Complete":"Queued","muted"));row.append(actionCell);table.append(row);
  }syncHistoryList.append(table);
  const failed=state.syncEvents.filter(x=>x.status==="failed").length;const pending=state.syncEvents.filter(x=>["pending","processing"].includes(x.status)).length;
  syncHistoryList.prepend(el("p",failed+" failed · "+pending+" pending/processing · "+state.syncEvents.filter(x=>x.status==="processed").length+" processed","muted"));
 };
 const renderChannelNotifications=()=>{
  channelNotificationsList.replaceChildren();
  if(!state.channelNotifications.length){channelNotificationsList.append(el("p","No channel reservation notifications yet.","muted"));return;}
  for(const item of state.channelNotifications){const row=el("div",undefined,"row between");const copy=el("div");copy.append(el("strong",item.title),el("p",item.message,"muted"),el("small",item.audience+" · "+new Date(item.created_at).toLocaleString()));row.append(copy,el("span",item.read_at?"Read":"Unread","muted"));channelNotificationsList.append(row);}
 };
 const loadRecovery=async()=>{
  try{
   const [conflicts,jobs]=await Promise.all([invoke("inventory_conflicts"),invoke("availability_queue")]);
   conflictsList.replaceChildren();availabilityJobsList.replaceChildren();
   const open=conflicts.conflicts||[],queue=jobs.jobs||[];
   if(!open.length)conflictsList.append(el("p","No open inventory conflicts detected.","muted"));
   for(const item of open){
    const row=el("div",undefined,"row between"),copy=el("div");
    copy.append(el("strong",item.conflict_type+" · "+item.stay_date),el("p",item.reserved_units+" reserved / "+item.capacity_units+" sellable · "+item.status,"muted"));
    const resolve=button("Mark resolved");resolve.addEventListener("click",async()=>{resolve.disabled=true;await run("Resolving inventory conflict",async()=>{await invoke("resolve_conflict",{conflict_id:item.id});await loadRecovery();});resolve.disabled=false;});
    row.append(copy,resolve);conflictsList.append(row);
   }
   if(!queue.length)availabilityJobsList.append(el("p","No pending or failed availability updates.","muted"));
   for(const item of queue){
    const row=el("div",undefined,"row between"),copy=el("div");
    copy.append(el("strong",item.status+" · "+item.stay_date),el("p","Attempts: "+item.attempts+" · Next: "+new Date(item.next_attempt_at).toLocaleString()+" · "+(item.last_error||"No error"),"muted"));
    if(["retry","dead_letter"].includes(item.status)){const retry=button("Requeue");retry.addEventListener("click",async()=>{retry.disabled=true;await run("Requeueing availability update",async()=>{await invoke("retry_availability",{job_id:item.id});await loadRecovery();});retry.disabled=false;});row.append(copy,retry);}else row.append(copy);
    availabilityJobsList.append(row);
   }
  }catch(error){setNotice(error.message||"Unable to load reconciliation queues.","error");}
 };
 const loadSyncHistory=async()=>{if(state.syncLoading||state.disposed)return;state.syncLoading=true;try{const data=await invoke("sync_history");state.syncEvents=data.events||[];state.syncJobs=data.jobs||[];state.channelNotifications=data.notifications||[];renderSyncHistory();renderChannelNotifications();}catch(error){setNotice(error.message||"Unable to load synchronization history.","error");}finally{state.syncLoading=false;}};
 const load=async()=>{if(state.loading||state.disposed)return;state.loading=true;setNotice("Loading hotel channel configuration…");try{const data=await invoke("list");state.connections=data.connections||[];state.mappings=data.mappings||[];state.logs=data.logs||[];state.roomTypes=data.room_types||[];state.tariffs=data.tariffs||[];state.rateMappings=data.rate_mappings||[];render();syncSelectors();setNotice("Channel Manager configuration is up to date.","success");}catch(error){setNotice(error.message||"Unable to load channel connections.","error");}finally{state.loading=false;}};
 const run=async(label,work)=>{setNotice(label+"…");try{await work();}catch(error){setNotice(error.message||"The operation failed.","error");}};
 form.addEventListener("submit",async event=>{event.preventDefault();if(!form.reportValidity())return;save.disabled=true;await run("Saving channel connection",async()=>{
  let parsedCredentials=null;if(credentials.value.trim()){try{parsedCredentials=JSON.parse(credentials.value);}catch{throw new Error("Credentials must be valid JSON.");}if(!parsedCredentials||Array.isArray(parsedCredentials)||typeof parsedCredentials!=="object")throw new Error("Credentials must be a JSON object.");}
  const data=await invoke("save_connection",{...(state.editingId?{connection_id:state.editingId}:{}),provider:provider.value,connection_mode:mode.value,external_property_id:externalProperty.value.trim(),...(parsedCredentials?{credentials:parsedCredentials}:{})});
  setNotice("Connection saved as Pending. Run Test connection to validate the selected adapter.", "success");resetForm();await load();
 });save.disabled=false;});
 reset.addEventListener("click",resetForm);
 inventoryScope.addEventListener("change",()=>{inventoryRoom.disabled=inventoryScope.value!=="room";});
 rateTariff.addEventListener("change",()=>{const tariff=state.tariffs.find(t=>t.id===rateTariff.value);if(tariff?.rate_plan==="non_refundable"){rateRefund.checked=false;rateRefund.disabled=true;}else{rateRefund.disabled=false;rateRefund.checked=tariff?.is_refundable??true;}});
 inventoryType.addEventListener("change",()=>{const typeId=inventoryType.value;const rooms=state.rooms.filter(r=>r.room_type_id===typeId);fillSelect(inventoryRoom,rooms,r=>r.room_number,"id","Select individual room");});
 calendarLoad.addEventListener("click",loadCalendar);calendarDate.addEventListener("change",loadCalendar);calendarView.addEventListener("change",loadCalendar);calendarConnection.addEventListener("change",loadCalendar);
 inventoryForm.addEventListener("submit",async event=>{event.preventDefault();if(!inventoryForm.reportValidity())return;invSubmit.disabled=true;await run("Validating bulk inventory",async()=>{
  if(inventoryScope.value==="room"&&!inventoryRoom.value)throw new Error("Choose an individual room for room-level inventory.");
  const result=await invoke("bulk_inventory",{connection_id:inventoryConnection.value,room_type_id:inventoryType.value,scope_type:inventoryScope.value,room_id:inventoryScope.value==="room"?inventoryRoom.value:null,start_date:inventoryStart.value,end_date:inventoryEnd.value,allotment:inventoryAllotment.value===""?null:Number(inventoryAllotment.value),stop_sell:invStop.checked,status_override:inventoryStatus.value||null,minimum_stay_nights:inventoryMin.value===""?null:Number(inventoryMin.value),maximum_stay_nights:inventoryMax.value===""?null:Number(inventoryMax.value),closed_to_arrival:invCta.checked,closed_to_departure:invCtd.checked});
  setNotice(result.message||"Inventory saved.","success");await loadCalendar();
 });invSubmit.disabled=false;});
 rateMappingForm.addEventListener("submit",async event=>{event.preventDefault();if(!rateMappingForm.reportValidity())return;rateMappingSubmit.disabled=true;await run("Validating rate plan mapping",async()=>{
  const result=await invoke("save_rate_mapping",{connection_id:rateMappingConnection.value,tariff_id:rateMappingTariff.value,external_rate_plan_id:externalRateId.value.trim(),external_rate_plan_name:externalRateName.value.trim()});
  rateMappingForm.reset();await load();setNotice(result.message||"Rate plan mapping saved.","success");
 });rateMappingSubmit.disabled=false;});
 rateForm.addEventListener("submit",async event=>{event.preventDefault();if(!rateForm.reportValidity())return;rateSubmit.disabled=true;await run("Validating and saving rate calendar",async()=>{
  const result=await invoke("bulk_rates",{connection_id:rateConnection.value,tariff_id:rateTariff.value,start_date:rateStart.value,end_date:rateEnd.value,day_pattern:ratePattern.value,nightly_rate:Number(nightlyRate.value),extra_adult_rate:extraAdult.value===""?0:Number(extraAdult.value),extra_child_rate:extraChild.value===""?0:Number(extraChild.value),minimum_stay_nights:rateMin.value===""?1:Number(rateMin.value),maximum_stay_nights:rateMax.value===""?null:Number(rateMax.value),season_label:seasonLabel.value,is_refundable:rateRefund.checked,closed_to_arrival:rateCta.checked,closed_to_departure:rateCtd.checked});
  setNotice(result.message||"Rates saved.","success");await loadCalendar();
 });rateSubmit.disabled=false;});
 syncForm.addEventListener("submit",async event=>{event.preventDefault();if(!syncForm.reportValidity())return;syncSubmit.disabled=true;await run("Validating and importing external reservation",async()=>{
  let payload;try{payload=JSON.parse(syncPayload.value);}catch{throw new Error("Reservation payload must be valid JSON.");}
  if(!payload||Array.isArray(payload)||typeof payload!=="object")throw new Error("Reservation payload must be a JSON object.");
  const result=await invoke("sync_event",{connection_id:syncConnection.value,event_id:syncEventId.value.trim(),event_type:syncEventType.value,payload});
  await loadSyncHistory();await loadCalendar();
  if(result.result?.ok===false)setNotice("Import failed and was saved to the retry queue: "+(result.result.error||"Unknown error"),"error");
  else if(result.result?.duplicate)setNotice("Duplicate event detected. Existing reservation was retained; no duplicate was created.","success");
  else setNotice("External reservation "+result.result.action+" successfully. Reception and housekeeping notifications were created.","success");
  syncEventId.value="manual-"+crypto.randomUUID();
 });syncSubmit.disabled=false;});
 mappingForm.addEventListener("submit",async event=>{event.preventDefault();if(!mappingForm.reportValidity())return;mapSave.disabled=true;await run("Saving room type mapping",async()=>{await invoke("save_mapping",{connection_id:mappingConnection.value,room_type_id:roomType.value,external_room_type_id:externalRoomId.value.trim(),external_room_type_name:externalRoomName.value.trim()});mappingForm.reset();await load();setNotice("Room type mapping saved.","success");});mapSave.disabled=false;});
 reconcileButton.addEventListener("click",async()=>{if(!reconcileStart.value||!Number.isInteger(Number(reconcileDays.value))||Number(reconcileDays.value)<1||Number(reconcileDays.value)>366){setNotice("Choose a valid reconciliation start date and 1–366 days.","error");return;}reconcileButton.disabled=true;await run("Reconciling room inventory",async()=>{const result=await invoke("reconcile_inventory",{start_date:reconcileStart.value,days:Number(reconcileDays.value)});setNotice("Reconciliation completed. "+(result.result?.open_conflicts_detected||0)+" open conflict(s) detected.","success");await loadRecovery();});reconcileButton.disabled=false;});
 reloadRecovery.addEventListener("click",loadRecovery);
 const showSection=async()=>{section.classList.remove("hidden");master.classList.add("hidden");await load();await loadSyncHistory();await loadCalendar();await loadRecovery();await loadRevenue();};
 open.addEventListener("click",showSection);back.addEventListener("click",()=>{section.classList.add("hidden");master.classList.remove("hidden");});refresh.addEventListener("click",async()=>{await load();await loadSyncHistory();await loadCalendar();await loadRecovery();await loadRevenue();});
 await load();await loadSyncHistory();await loadCalendar();
 return()=>{state.disposed=true;if(!hotelNav)moreCard.remove();section.remove();};
}
