(()=>{"use strict";
const root=document.querySelector("[data-pr6-reservations]"),cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
if(!root)return;
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=v=>"₹"+(Number(v||0)/100).toLocaleString("en-IN",{minimumFractionDigits:2,maximumFractionDigits:2});
let rid="",role="",tables=[],reservations=[],waitlist=[];
function say(message,bad=false){const n=$("[data-pr6-message]");n.hidden=!message;n.textContent=message||"";n.dataset.error=String(bad);}
function requireManager(){if(!["owner","manager","server","cashier"].includes(role))throw Error("Your restaurant role cannot manage reservations.");}
function localDateTime(d){const x=new Date(d.getTime()-d.getTimezoneOffset()*60000);return x.toISOString().slice(0,16);}
function options(rows,selected=""){return rows.map(x=>'<option value="'+esc(x.id)+'" '+(x.id===selected?"selected":"")+'>'+esc(x.name)+'</option>').join("");}
async function rpc(name,args){const {data,error}=await db.rpc(name,args);if(error)throw error;return data;}
function render(){root.innerHTML=`
<p class="notice" data-pr6-message role="status" aria-live="polite" hidden></p>
<div class="grid">
<section class="panel"><h3>Create reservation / walk-in</h3><form data-pr6-create>
<label>Guest name<input name="guest_name" maxlength="120" required></label><label>Phone<input name="guest_phone" maxlength="25" required></label><label>Email<input name="guest_email" type="email" maxlength="254"></label>
<div class="grid"><label>Party size<input name="party_size" type="number" min="1" max="50" value="2" required></label><label>Duration (minutes)<input name="duration" type="number" min="15" max="720" step="15" value="90" required></label></div>
<label>Date &amp; time<input name="reservation_at" type="datetime-local" required></label><label>Table<select name="table_id" required><option value="">Select available table</option></select></label>
<label>Notes<textarea name="notes" maxlength="1000"></textarea></label>
<div class="grid"><label>Deposit (₹)<input name="deposit" type="number" min="0" step=".01" value="0"></label><label>Payment mode<select name="deposit_mode"><option value="">No deposit</option><option value="cash">Cash</option><option value="upi">UPI</option><option value="card">Card</option><option value="online">Online</option></select></label></div>
<label>Entry type<select name="source"><option value="staff">Reservation</option><option value="walk_in">Walk-in</option></select></label>
<button type="button" data-pr6-availability>Check table availability</button> <button type="submit">Save reservation</button>
</form></section>
<section class="panel"><h3>Digital waitlist</h3><form data-pr6-waitlist><label>Guest name<input name="guest_name" maxlength="120" required></label><label>Phone<input name="guest_phone" maxlength="25" required></label><div class="grid"><label>Party size<input name="party_size" type="number" min="1" max="50" value="2" required></label><label>Estimated wait (minutes)<input name="wait" type="number" min="0" max="1440" value="20" required></label></div><label>Notes<input name="notes" maxlength="500"></label><button>Add to waitlist</button></form><h4>Current queue</h4><div class="table-scroll"><table><thead><tr><th>Position</th><th>Guest</th><th>Party</th><th>Wait</th><th>Status</th></tr></thead><tbody data-pr6-waitlist-rows></tbody></table></div></section>
</div>
<section class="panel"><div class="row" style="justify-content:space-between;align-items:center"><h3>Reservation calendar &amp; operations</h3><button type="button" data-pr6-refresh>Refresh</button></div>
<div class="grid"><label>Calendar date<input type="date" data-pr6-date></label><label>Status<select data-pr6-status><option value="">All active / completed</option><option value="booked">Booked</option><option value="seated">Seated</option><option value="completed">Completed</option><option value="cancelled">Cancelled</option><option value="no_show">No-show</option></select></label></div>
<div data-pr6-calendar class="grid"></div>
<div class="table-scroll"><table><thead><tr><th>Time</th><th>Reference</th><th>Guest</th><th>Party</th><th>Table</th><th>Deposit</th><th>Status</th><th>Actions</th></tr></thead><tbody data-pr6-rows></tbody></table></div>
<p class="muted">Table allocation is validated against seating capacity and overlapping bookings. Confirmation/reminder messaging requires a configured messaging provider; this workspace records reservation state and deposit collection.</p>
</section>`;
const form=$("[data-pr6-create]");form.elements.reservation_at.value=localDateTime(new Date(Date.now()+3600000));$("[data-pr6-date]").value=new Date().toLocaleDateString("en-CA",{timeZone:"Asia/Kolkata"});
}
async function loadContext(){
 if(!db)throw Error("Supabase configuration is unavailable.");
 const {data:{user},error:uerr}=await db.auth.getUser();if(uerr)throw uerr;if(!user)throw Error("Sign in to manage restaurant reservations.");
 const {data:members,error:merr}=await db.from("restaurant_memberships").select("restaurant_id,role,created_at").eq("user_id",user.id).eq("status","active");
 if(merr)throw merr;if(!members?.length)throw Error("No restaurant membership was found.");
 const chosen=FuntastikAccess.selected(user.id,members);
 if(!chosen)throw Error("Choose your restaurant first.");rid=chosen.restaurant_id;role=chosen.role;requireManager();
 const {data:ts,error:terr}=await db.from("dining_tables").select("id,name,seating_capacity,operational_status").eq("restaurant_id",rid).order("name");
 if(terr)throw terr;tables=ts||[];
}
async function checkAvailability(){
 const f=$("[data-pr6-create]"),at=new Date(f.elements.reservation_at.value),duration=Number(f.elements.duration.value),party=Number(f.elements.party_size.value);
 if(!Number.isFinite(at.valueOf())||at<new Date(Date.now()-300000))throw Error("Choose a valid future date and time.");
 const rows=await rpc("restaurant_reservation_availability",{p_restaurant_id:rid,p_reservation_at:at.toISOString(),p_duration_minutes:duration,p_party_size:party});
 const select=f.elements.table_id,previous=select.value;select.innerHTML='<option value="">Select available table</option>'+options((rows||[]).map(x=>({id:x.table_id,name:x.table_name+" · "+x.seating_capacity+" seats"})),previous);
 say(rows?.length?rows.length+" table(s) available for this party.":"No table fits this party and time. Add the guest to the waitlist instead.",!rows?.length);
}
async function loadReservations(){
 const date=$("[data-pr6-date]").value,status=$("[data-pr6-status]").value;
 let q=db.from("dining_table_reservations").select("id,booking_reference,guest_name,guest_phone,party_size,reservation_at,duration_minutes,status,deposit_amount_paise,source,notes,dining_table_reservation_assignments(table_id,dining_tables(name))").eq("restaurant_id",rid).gte("reservation_at",new Date(date+"T00:00:00").toISOString()).lt("reservation_at",new Date(date+"T00:00:00").getTime()+86400000?new Date(new Date(date+"T00:00:00").getTime()+86400000).toISOString():new Date().toISOString()).order("reservation_at");
 if(status)q=q.eq("status",status);
 const {data,error}=await q.limit(500);if(error)throw error;reservations=data||[];
 const rows=reservations.map(r=>{const table=(r.dining_table_reservation_assignments||[]).map(a=>a.dining_tables?.name).filter(Boolean).join(", ")||"—";return '<tr><td>'+new Date(r.reservation_at).toLocaleTimeString("en-IN",{hour:"2-digit",minute:"2-digit"})+'</td><td>'+esc(r.booking_reference)+'</td><td>'+esc(r.guest_name)+'<br><small>'+esc(r.guest_phone)+'</small></td><td>'+r.party_size+'</td><td>'+esc(table)+'</td><td>'+money(r.deposit_amount_paise)+'</td><td>'+esc(r.status)+'</td><td>'+(r.status==="booked"?'<button type="button" data-pr6-action="seated" data-id="'+r.id+'">Seat</button> <button type="button" data-pr6-action="cancelled" data-id="'+r.id+'">Cancel</button> <button type="button" data-pr6-action="no_show" data-id="'+r.id+'">No-show</button>':'—')+(r.status==="seated"?' <button type="button" data-pr6-action="completed" data-id="'+r.id+'">Complete</button>':'')+'</td></tr>';}).join("");
 $("[data-pr6-rows]").innerHTML=rows||'<tr><td colspan="8">No reservations for this date.</td></tr>';
 const buckets={};reservations.forEach(r=>{const h=new Date(r.reservation_at).getHours();buckets[h]=(buckets[h]||0)+1;});
 $("[data-pr6-calendar]").innerHTML=Array.from({length:14},(_,i)=>i+8).map(h=>'<article class="panel"><strong>'+String(h).padStart(2,"0")+':00</strong><div>'+ (buckets[h]||0)+' booking(s)</div></article>').join("");
}
async function loadWaitlist(){
 const {data,error}=await db.from("dining_table_waitlist").select("id,guest_name,guest_phone,party_size,quoted_wait_minutes,status,position_number,created_at").eq("restaurant_id",rid).in("status",["waiting","notified"]).order("position_number").limit(100);
 if(error)throw error;waitlist=data||[];
 $("[data-pr6-waitlist-rows]").innerHTML=waitlist.map(w=>'<tr><td>'+w.position_number+'</td><td>'+esc(w.guest_name)+'<br><small>'+esc(w.guest_phone)+'</small></td><td>'+w.party_size+'</td><td>'+w.quoted_wait_minutes+' min</td><td>'+esc(w.status)+'</td></tr>').join("")||'<tr><td colspan="5">Waitlist is empty.</td></tr>';
}
async function refresh(){await Promise.all([loadReservations(),loadWaitlist()]);}
root.addEventListener("click",async e=>{
 const availability=e.target.closest("[data-pr6-availability]");if(availability){availability.disabled=true;try{await checkAvailability();}catch(err){say(err.message,true);}finally{availability.disabled=false;}return;}
 if(e.target.closest("[data-pr6-refresh]")){try{await refresh();say("Reservations refreshed.");}catch(err){say(err.message,true);}return;}
 const action=e.target.closest("[data-pr6-action]");if(action){action.disabled=true;try{await rpc("update_restaurant_reservation_status",{p_restaurant_id:rid,p_reservation_id:action.dataset.id,p_status:action.dataset.pr6Action,p_reason:action.dataset.pr6Action==="cancelled"?"Cancelled by staff":null});await refresh();say("Reservation updated.");}catch(err){say(err.message,true);}finally{action.disabled=false;}}
});
root.addEventListener("submit",async e=>{
 if(e.target.matches("[data-pr6-create]")){e.preventDefault();const f=e.target,b=f.querySelector('button[type="submit"]');b.disabled=true;try{const v=Object.fromEntries(new FormData(f));const deposit=Math.round(Number(v.deposit||0)*100);const result=await rpc("create_restaurant_reservation",{p_restaurant_id:rid,p_guest_name:v.guest_name,p_guest_phone:v.guest_phone,p_guest_email:v.guest_email||null,p_party_size:Number(v.party_size),p_reservation_at:new Date(v.reservation_at).toISOString(),p_duration_minutes:Number(v.duration),p_table_id:v.table_id,p_notes:v.notes||"",p_deposit_amount_paise:deposit,p_deposit_payment_mode:v.deposit_mode||null,p_source:v.source});say("Reservation "+result[0].booking_reference+" saved.");f.reset();f.elements.reservation_at.value=localDateTime(new Date(Date.now()+3600000));await refresh();}catch(err){say(err.message,true);}finally{b.disabled=false;}}
 if(e.target.matches("[data-pr6-waitlist]")){e.preventDefault();const f=e.target,b=f.querySelector("button");b.disabled=true;try{const v=Object.fromEntries(new FormData(f));const result=await rpc("add_restaurant_waitlist",{p_restaurant_id:rid,p_guest_name:v.guest_name,p_guest_phone:v.guest_phone,p_party_size:Number(v.party_size),p_quoted_wait_minutes:Number(v.wait),p_notes:v.notes||""});say("Added to waitlist at position "+result[0].position_number+".");f.reset();await loadWaitlist();}catch(err){say(err.message,true);}finally{b.disabled=false;}}
});
$("[data-pr6-date]").addEventListener("change",()=>loadReservations().catch(e=>say(e.message,true)));
$("[data-pr6-status]").addEventListener("change",()=>loadReservations().catch(e=>say(e.message,true)));
(async()=>{try{render();await loadContext();await refresh();}catch(e){say(e.message||"Unable to load reservations.",true);}})();
})();