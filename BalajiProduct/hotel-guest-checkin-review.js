(() => {
 "use strict";
 const config=window.FUNTASTIK_SUPABASE_CONFIG,client=window.supabase?.createClient?.(config?.url,config?.anonKey);
 const params=new URLSearchParams(location.search),hotelId=params.get("hotel_id")||"";
 const $=id=>document.getElementById(id);
 const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
 const notice=(msg,type="")=>{$("notice").textContent=msg;$("notice").className="notice "+type;};
 const invoke=async body=>{const {data,error}=await client.functions.invoke("hotel-guest-checkin",{body});if(error)throw new Error(data?.error||error.message);if(data?.error)throw new Error(data.error);return data;};
 const refresh=async()=>{
  if(!client||!/^[0-9a-f-]{36}$/i.test(hotelId)){notice("Open this page from Hotel POS with a valid hotel property ID.","error");return;}
  $("refresh").disabled=true;notice("Loading pending guest registrations…");
  try{
   const data=await invoke({action:"staff_list",hotel_id:hotelId});$("list").replaceChildren();
   if(!data.submissions?.length){notice("No pending digital check-ins. All guest registrations are up to date.","success");return;}
   for(const item of data.submissions){
    const card=document.createElement("article");card.className="guest";
    const h=document.createElement("h2");h.textContent=item.full_legal_name;
    const details=document.createElement("p");details.textContent=[item.reservation?.reservation_number,item.reservation?.check_in_date+" → "+item.reservation?.check_out_date,item.room?.room_number?"Room "+item.room.room_number:"Room not assigned",item.email,item.phone,item.nationality].filter(Boolean).join(" · ");
    const address=document.createElement("p");address.textContent="Address: "+item.address;
    const id=document.createElement("p");id.textContent="Identity: "+item.document_type+" · ending "+(item.document_last_four||"not provided");
    const doc=document.createElement("a");doc.className="doc";doc.href=item.document_url||"#";doc.target="_blank";doc.rel="noopener noreferrer";doc.textContent="Open identity document (secure 5-minute link)";
    const additional=document.createElement("pre");additional.style.whiteSpace="pre-wrap";additional.textContent="Additional guests: "+JSON.stringify(item.additional_guests||[],null,2);
    const notes=document.createElement("textarea");notes.maxLength=1000;notes.rows=2;notes.placeholder="Staff notes (optional)";
    const actions=document.createElement("div");actions.className="actions";
    const approve=document.createElement("button");approve.className="btn";approve.textContent="Verify & check in";
    const reject=document.createElement("button");reject.className="btn secondary";reject.textContent="Reject registration";
    const act=async decision=>{approve.disabled=true;reject.disabled=true;try{await invoke({action:"staff_review",hotel_id:hotelId,submission_id:item.id,decision,staff_notes:notes.value.trim()});notice(decision==="approve"?"Identity verified. Reservation checked in and room status synchronized.":"Registration rejected. Guest can correct and resubmit.","success");await refresh();}catch(e){notice(e.message||"Review failed.","error");approve.disabled=false;reject.disabled=false;}};
    approve.addEventListener("click",()=>void act("approve"));reject.addEventListener("click",()=>void act("reject"));
    card.append(h,details,address,id,doc,additional,notes,actions);actions.append(approve,reject);$("list").append(card);
   }
   notice(data.submissions.length+" pending registration(s) loaded. Verify the document before approving check-in.","success");
  }catch(e){notice(e.message||"Unable to load check-in reviews.","error");}
  finally{$("refresh").disabled=false;}
 };
 $("refresh").addEventListener("click",refresh);void refresh();
})();