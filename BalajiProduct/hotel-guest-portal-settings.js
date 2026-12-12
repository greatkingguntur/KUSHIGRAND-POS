(() => {
 'use strict';
 const config=window.FUNTASTIK_SUPABASE_CONFIG, client=window.supabase?.createClient?.(config?.url,config?.anonKey);
 const $=id=>document.getElementById(id);let properties=[],rooms=[];
 const notice=(m,error=false)=>{$('notice').textContent=m;$('notice').style.color=error?'#a13b4b':'#52647b';};
 const validUrls=text=>text.split('\n').map(x=>x.trim()).filter(Boolean).map(x=>{const u=new URL(x);if(u.protocol!=='https:')throw new Error('Only HTTPS image URLs are accepted.');return u.href;});
 const selected=()=>properties.find(p=>p.id===$('property').value);
 const link=()=>{const p=selected();$('openPortal').href='hotel-guest-portal.html?property='+encodeURIComponent(p?.public_booking_slug||'');};
 const loadRooms=async()=>{
  const p=selected();if(!p)return;
  const {data,error}=await client.from('hotel_room_types').select('id,name,description,public_image_urls,public_facilities').eq('hotel_id',p.id).eq('is_active',true).order('sort_order').order('name');
  if(error)throw error;rooms=data||[];
  $('roomTypes').innerHTML=rooms.map((r,i)=>'<div class="room"><div><strong>'+String(r.name).replace(/[&<>"']/g,'')+'</strong><div class="muted">'+String(r.description||'').replace(/[&<>"']/g,'')+'</div></div><div><div class="field"><label>PHOTO URLS</label><textarea data-images="'+i+'">'+(r.public_image_urls||[]).join('\n')+'</textarea></div><div class="field"><label>FACILITIES (ONE PER LINE)</label><textarea data-facilities="'+i+'">'+(r.public_facilities||[]).join('\n')+'</textarea></div></div></div>').join('')||'<p class="muted">No active room types found. Create room types in Hotel POS first.</p>';
 };
 const load=async()=>{
  if(!client)throw new Error('Supabase browser configuration is missing.');
  const {data:{session}}=await client.auth.getSession();if(!session){notice('Please sign in to Hotel POS first, then reopen Guest Portal Settings.',true);return;}
  const {data,error}=await client.from('hotel_properties').select('id,display_name,public_booking_slug,public_booking_enabled,public_gallery_urls,settings,logo_path').order('display_name');
  if(error)throw error;properties=data||[];
  if(!properties.length){notice('No hotel properties are available for this account.',true);return;}
  $('property').innerHTML=properties.map(p=>'<option value="'+p.id+'">'+p.display_name.replace(/[&<>"']/g,'')+'</option>').join('');
  $('settings').classList.remove('hidden');render();
 };
 const render=async()=>{
  const p=selected();if(!p)return;
  $('slug').value=p.public_booking_slug||'';$('enabled').checked=!!p.public_booking_enabled;$('logoUrl').value=typeof p.logo_path==='string'&&/^https:\/\//i.test(p.logo_path)?p.logo_path:'';
  $('gallery').value=(p.public_gallery_urls||[]).join('\n');$('cancelHours').value=Number(p.settings?.guest_portal?.free_cancellation_hours??24);link();await loadRooms();
 };
 $('property').addEventListener('change',()=>render().catch(e=>notice(e.message,true)));
 $('save').addEventListener('click',async()=>{
  try{const p=selected();if(!p)return;const slug=$('slug').value.trim().toLowerCase();
   if(!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug))throw new Error('Use a URL-friendly slug with lowercase letters, numbers and hyphens.');
   const gallery=validUrls($('gallery').value);
   const logoUrl=$('logoUrl').value.trim();if(logoUrl&&new URL(logoUrl).protocol!=='https:')throw new Error('Hotel logo must use an HTTPS URL.');
   const hours=Number($('cancelHours').value);if(!Number.isInteger(hours)||hours<0||hours>720)throw new Error('Cancellation cutoff must be between 0 and 720 hours.');const settings={...(p.settings||{}),guest_portal:{...(p.settings?.guest_portal||{}),free_cancellation_hours:hours}};const {error}=await client.from('hotel_properties').update({public_booking_slug:slug,public_booking_enabled:$('enabled').checked,public_gallery_urls:gallery,logo_path:logoUrl||p.logo_path||null,settings}).eq('id',p.id);
   if(error)throw error;p.public_booking_slug=slug;p.public_booking_enabled=$('enabled').checked;p.public_gallery_urls=gallery;p.logo_path=logoUrl||p.logo_path||null;p.settings=settings;link();
   notice('Guest Portal property settings saved. Share the link shown beside the button.');
  }catch(e){notice(e.message,true);}
 });
 $('saveRooms').addEventListener('click',async()=>{
  try{
   for(let i=0;i<rooms.length;i++){
    const images=validUrls(document.querySelector('[data-images="'+i+'"]').value);
    const facilities=document.querySelector('[data-facilities="'+i+'"]').value.split('\n').map(x=>x.trim()).filter(Boolean).slice(0,30);
    const {error}=await client.from('hotel_room_types').update({public_image_urls:images,public_facilities:facilities}).eq('hotel_id',selected().id).eq('id',rooms[i].id);
    if(error)throw error;
   }
   notice('Room photos and facilities saved successfully.');
  }catch(e){notice(e.message,true);}
 });
 load().catch(e=>notice(e.message,true));
})();