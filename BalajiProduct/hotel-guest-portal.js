(() => {
  'use strict';
  const config = window.FUNTASTIK_SUPABASE_CONFIG;
  const client = window.supabase?.createClient?.(config?.url, config?.anonKey);
  const $ = id => document.getElementById(id);
  const params = new URLSearchParams(location.search);
  const slug = (params.get('property') || '').trim();
  let property = null, rooms = [], allRooms = [], selectedRoom = null, searchArgs = null;
  const today = new Date();
  const iso = d => { const x = new Date(d); return new Date(x.getTime()-x.getTimezoneOffset()*60000).toISOString().slice(0,10); };
  const addDays = (d,n) => { const x = new Date(d); x.setDate(x.getDate()+n); return x; };
  const money = v => new Intl.NumberFormat('en-IN',{style:'currency',currency:property?.currency||'INR',maximumFractionDigits:0}).format(Number(v||0));
  const esc = v => String(v ?? '').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const notice = (message,type='') => { $('notice').textContent=message; $('notice').className='notice '+type; };
  const rpc = async (name,args) => {
    if(!client) throw new Error('The booking service is not configured.');
    const {data,error}=await client.rpc(name,args);
    if(error) throw new Error(error.message||'Request failed');
    return data;
  };
  const defaultDates = () => {
    $('checkIn').min=iso(today); $('checkIn').value=iso(addDays(today,1));
    $('checkOut').min=iso(addDays(today,2)); $('checkOut').value=iso(addDays(today,2));
  };
  const updateCheckoutMin = () => {
    const d=$('checkIn').value;
    $('checkOut').min=iso(addDays(new Date(d+'T00:00:00'),1));
    if(!$('checkOut').value || $('checkOut').value <= d) $('checkOut').value=$('checkOut').min;
  };
  const showProperty = p => {
    const checkinLink=$('digitalCheckinLink');if(checkinLink)checkinLink.href='hotel-guest-checkin.html?property='+encodeURIComponent(slug);
    property=p;
    $('propertyName').textContent=p.name||'Discover your next stay';
    const logo=$('propertyLogo');
    if(typeof p.logo_path==='string'&&/^https:\/\//i.test(p.logo_path)){logo.src=p.logo_path;logo.classList.remove('hidden');}else{logo.classList.add('hidden');}
    $('propertyDescription').textContent=p.description||'Explore comfortable rooms, check live availability and book directly with the hotel.';
    $('propertyAddress').textContent=p.address||'';
    $('footerContact').textContent=[p.phone,p.email].filter(Boolean).join(' · ')||p.name||'Funtastik Guest Portal';
    const gallery=Array.isArray(p.gallery)?p.gallery:[];
    $('heroImage').src=gallery.find(x=>typeof x==='string'&&/^https:\/\//i.test(x))||'assets/hotel-guest-portal-cover.jpg';
    $('heroImage').onerror=()=>{$('heroImage').style.display='none';};
    document.title=(p.name||'Hotel')+' | Guest Portal';
  };
  const renderRooms = () => {
    const host=$('rooms');
    if(!rooms.length){host.innerHTML='<div class="empty">No rooms are available for these dates and guest count. Try other dates or guest numbers.</div>';return;}
    host.innerHTML=rooms.map(r=>{
      const images=Array.isArray(r.images)?r.images:[];
      const image=images.find(x=>typeof x==='string'&&/^https:\/\//i.test(x));
      const facilities=(Array.isArray(r.facilities)?r.facilities:[]).slice(0,5);
      const rate=Number(r.nightly_rate||0), count=Number(r.available_rooms||0);
      return '<article class="room">'+(image?'<img src="'+esc(image)+'" alt="'+esc(r.name)+'" loading="lazy">':'<div style="height:190px;background:linear-gradient(135deg,#e9e1ff,#dcecff);display:grid;place-items:center;font-size:42px">⌂</div>')+
      '<div class="room-body"><h3>'+esc(r.name)+'</h3><p>'+esc(r.description||'Comfortable accommodation with thoughtful facilities.')+'</p><div class="chips">'+facilities.map(x=>'<span class="chip">'+esc(typeof x==='string'?x:x.name||'')+'</span>').join('')+'<span class="chip">Up to '+esc(r.capacity)+' guests</span></div><div class="room-foot"><div class="price">'+money(rate)+' <small>/ night · '+count+' available</small></div><button class="btn" data-book="'+esc(r.id)+'" '+(count<1?'disabled':'')+'>Book now</button></div></div></article>';
    }).join('');
    host.querySelectorAll('[data-book]').forEach(btn=>btn.addEventListener('click',()=>openBooking(rooms.find(r=>r.id===btn.dataset.book))));
  };
  const search = async () => {
    try{
      updateCheckoutMin();
      const checkIn=$('checkIn').value,checkOut=$('checkOut').value,guests=Number($('guests').value);
      if(!checkIn||!checkOut||checkOut<=checkIn) throw new Error('Choose a valid check-in and check-out date.');
      notice('Checking live availability…');
      const data=await rpc('hotel_guest_portal_catalogue',{p_slug:slug,p_check_in:checkIn,p_check_out:checkOut,p_guests:guests,p_room_type_id:null});
      showProperty(data.property||{});
      allRooms=Array.isArray(data.rooms)?data.rooms:[];
      searchArgs={checkIn,checkOut,guests};
      const current=$('roomType').value;
      $('roomType').innerHTML='<option value="">All room types</option>'+allRooms.map(r=>'<option value="'+esc(r.id)+'">'+esc(r.name)+'</option>').join('');
      $('roomType').value=current;
      rooms=current?allRooms.filter(r=>r.id===current):allRooms;
      renderRooms(); notice('Availability updated directly from Hotel POS. Final availability is rechecked when you confirm a booking.','success');
    }catch(e){rooms=[];renderRooms();notice(e.message||'Could not load availability.','error');}
  };
  const openBooking = room => {
    if(!room||!searchArgs)return;
    selectedRoom=room;
    $('selectedRoom').textContent=room.name+' · '+searchArgs.checkIn+' to '+searchArgs.checkOut+' · '+searchArgs.guests+' guests';
    $('bookingNotice').className='notice hidden';$('bookingResult').classList.add('hidden');
    $('confirmBooking').disabled=false;$('confirmBooking').textContent='Confirm booking';
    $('bookingModal').classList.add('open');$('guestName').focus();
  };
  const confirmBooking = async () => {
    const name=$('guestName').value.trim(),mobile=$('guestMobile').value.trim(),email=$('guestEmail').value.trim();
    if(!name||!mobile||!email){$('bookingNotice').textContent='Enter your name, mobile number and email.';$('bookingNotice').className='notice error';return;}
    const requestKey='hotel-booking-request-'+slug;
    let requestId=sessionStorage.getItem(requestKey);
    if(!requestId){requestId=crypto.randomUUID();sessionStorage.setItem(requestKey,requestId);}
    $('confirmBooking').disabled=true;$('confirmBooking').textContent='Confirming…';
    try{
      const result=await rpc('hotel_guest_portal_book',{
        p_slug:slug,p_room_type_id:selectedRoom.id,p_check_in:searchArgs.checkIn,p_check_out:searchArgs.checkOut,
        p_adults:Math.min(searchArgs.guests,selectedRoom.max_adults||searchArgs.guests),
        p_children:Math.max(0,searchArgs.guests-Math.min(searchArgs.guests,selectedRoom.max_adults||searchArgs.guests)),
        p_full_name:name,p_mobile:mobile,p_email:email,p_special_requests:$('guestRequests').value.trim()||null,p_request_id:requestId
      });
      sessionStorage.removeItem(requestKey);
      let delivery={email:"unavailable",sms:"unavailable"};
      try{
        const sent=await client.functions.invoke('hotel-guest-credentials',{body:{property:slug,booking_reference:result.booking_reference,access_code:result.access_code}});
        if(!sent.error&&sent.data){delivery=sent.data.delivery||delivery;}
      }catch(_deliveryError){/* Booking remains confirmed; credentials stay visible below as a fallback. */}
      const emailMessage=delivery.email==="sent"?"Booking credentials sent to your email.":delivery.email==="not_configured"?"Email delivery is not configured yet.":"Email delivery could not be confirmed.";
      const smsMessage=delivery.sms==="sent"?"Login details sent by SMS.":delivery.sms==="not_configured"?"SMS delivery is not configured yet.":"SMS delivery could not be confirmed.";
      $('bookingResult').innerHTML='<strong>Booking confirmed</strong><p>Your reservation is recorded in the Hotel POS.</p><p>Reference: <code>'+esc(result.booking_reference)+'</code></p><p>Private access code: <code>'+esc(result.access_code)+'</code></p><p><strong>Guest login details</strong></p><p>'+esc(emailMessage)+' '+esc(smsMessage)+'</p><p>Keep these details to manage your booking, check in and view your folio.</p><p>Room: '+esc(result.room_type)+' · '+esc(result.room_number)+'<br>Total: '+money(result.total_amount)+'</p><p>No online payment is required or available. Please pay the hotel directly during your stay or at checkout.</p>';
      $('bookingResult').insertAdjacentHTML('beforeend','<p><a class="btn" href="hotel-guest-checkin.html?property='+encodeURIComponent(slug)+'&reference='+encodeURIComponent(result.booking_reference)+'">Continue to digital check-in</a></p>');
      $('bookingResult').classList.remove('hidden');$('bookingNotice').className='notice success';$('bookingNotice').textContent='Reservation confirmed successfully.';
      $('confirmBooking').textContent='Confirmed';
      await search();
    }catch(e){
      $('bookingNotice').textContent=e.message.includes('no_rooms_available')||e.message.includes('23P01')?'That room was just booked. Please search again for the latest availability.':e.message;
      $('bookingNotice').className='notice error';$('confirmBooking').disabled=false;$('confirmBooking').textContent='Try again';
    }
  };
  const lookup = async () => {
    $('lookupResult').textContent='Looking up booking…';
    try{
      const result=await rpc('hotel_guest_portal_lookup',{p_slug:slug,p_booking_reference:$('lookupReference').value.trim(),p_access_code:$('lookupCode').value.trim()});
      $('lookupResult').innerHTML='<div class="booking-result"><strong>'+esc(result.booking_reference)+'</strong><p>Status: '+esc(result.status)+'</p><p>'+esc(result.check_in)+' → '+esc(result.check_out)+'</p><p>Guests: '+esc(Number(result.adults)+Number(result.children))+' · Total: '+money(result.total_amount)+'</p>'+(result.status==='confirmed'&&result.check_in>iso(today)?'<div class="form"><div class="field"><label>NEW CHECK-IN</label><input type="date" id="modifyCheckIn" value="'+esc(result.check_in)+'" min="'+iso(today)+'"></div><div class="field"><label>NEW CHECK-OUT</label><input type="date" id="modifyCheckOut" value="'+esc(result.check_out)+'" min="'+esc(result.check_out)+'"></div></div><div class="actions"><button class="btn secondary" id="modifyOwnBooking">Update dates</button><button class="btn secondary" id="cancelOwnBooking">Cancel reservation</button></div>':'')+'</div>';
      $('cancelOwnBooking')?.addEventListener('click',cancelBooking);
      $('modifyOwnBooking')?.addEventListener('click',modifyBooking);
      $('modifyCheckIn')?.addEventListener('change',()=>{const d=$('modifyCheckIn').value;$('modifyCheckOut').min=iso(addDays(new Date(d+'T00:00:00'),1));if($('modifyCheckOut').value<=d)$('modifyCheckOut').value=$('modifyCheckOut').min;});
    }catch(e){$('lookupResult').innerHTML='<div class="notice error">Booking could not be verified. Check the reference and access code.</div>';}
  };
  const modifyBooking = async () => {
    const checkIn=$('modifyCheckIn').value,checkOut=$('modifyCheckOut').value;
    if(!checkIn||!checkOut||checkOut<=checkIn){$('lookupResult').insertAdjacentHTML('beforeend','<div class="notice error">Choose a valid date range.</div>');return;}
    try{
      const result=await rpc('hotel_guest_portal_modify',{p_slug:slug,p_booking_reference:$('lookupReference').value.trim(),p_access_code:$('lookupCode').value.trim(),p_check_in:checkIn,p_check_out:checkOut});
      $('lookupResult').innerHTML='<div class="notice success">Reservation '+esc(result.booking_reference)+' updated: '+esc(result.check_in)+' → '+esc(result.check_out)+'.</div>';
      await search();
    }catch(e){$('lookupResult').insertAdjacentHTML('beforeend','<div class="notice error">Dates could not be changed. The selected room may no longer be available.</div>');}
  };
  const cancelBooking = async () => {
    if(!confirm('Cancel this reservation? This action cannot be undone.'))return;
    try{
      const result=await rpc('hotel_guest_portal_cancel',{p_slug:slug,p_booking_reference:$('lookupReference').value.trim(),p_access_code:$('lookupCode').value.trim(),p_reason:'Cancelled by guest through the Guest Portal'});
      $('lookupResult').innerHTML='<div class="notice success">Reservation '+esc(result.booking_reference)+' has been cancelled.</div>';
      await search();
    }catch(e){$('lookupResult').innerHTML='<div class="notice error">This reservation can no longer be cancelled online. Please contact the hotel.</div>';}
  };
  const init = async () => {
    defaultDates();$('checkIn').addEventListener('change',updateCheckoutMin);
    $('searchRooms').addEventListener('click',search);$('roomType').addEventListener('change',search);
    $('confirmBooking').addEventListener('click',confirmBooking);
    $('closeBooking').addEventListener('click',()=>$('bookingModal').classList.remove('open'));
    $('lookupBooking').addEventListener('click',lookup);
    if(!slug){notice('This hotel booking link is incomplete. Please open the property-specific booking link.','error');return;}
    if(!client){notice('The booking service is unavailable. Please try again later.','error');return;}
    await search();
  };
  init();
})();