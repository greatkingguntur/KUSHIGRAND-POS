(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const qty=v=>(Number(v||0)/1000).toFixed(3).replace(/\.000$/,"");
function mount(){
 const restaurantId=root.dataset.restaurantId;if(!client||!restaurantId)return;
 const section=document.querySelector('#recipes');if(!section||section.querySelector('[data-pr2-inventory]'))return;
 const panel=document.createElement('section');panel.className='panel';panel.dataset.pr2Inventory='';
 panel.innerHTML=`
 <h2>Inventory automation</h2><p class="muted">Ingredient receiving with expiry lots, wastage, physical counts, store transfers and inventory valuation.</p>
 <p class="notice" data-pr2-message role="status" aria-live="polite"></p>
 <div class="grid">
 <form data-pr2-receive data-admin-only><h3>Receive ingredient purchase</h3>
 <label>Supplier<select name="supplier" required></select></label><label>Ingredient<select name="ingredient" required></select></label>
 <label>Invoice number<input name="invoice" maxlength="80" required></label><label>Quantity received<input name="quantity" type="number" min=".001" step=".001" required></label>
 <label>Unit cost (₹)<input name="cost" type="number" min="0" step=".01" required></label><label>Lot number<input name="lot" maxlength="100"></label>
 <label>Expiry date<input name="expiry" type="date"></label><button type="submit">Receive ingredient stock</button></form>
 <form data-pr2-waste data-admin-only><h3>Record wastage / spoilage</h3><label>Ingredient<select name="ingredient" required></select></label>
 <label>Quantity wasted<input name="quantity" type="number" min=".001" step=".001" required></label><label>Reason<input name="reason" maxlength="500" required></label><button type="submit">Record wastage</button></form>
 <form data-pr2-count data-admin-only><h3>Physical stock count</h3><label>Ingredient<select name="ingredient" required></select></label>
 <label>Counted quantity<input name="quantity" type="number" min="0" step=".001" required></label><label>Reason<input name="reason" maxlength="500" value="Physical stock count" required></label><button type="submit">Post stock count</button></form>
 <form data-pr2-location data-admin-only><h3>Add store / outlet location</h3><label>Location name<input name="name" maxlength="100" required></label>
 <label>Type<select name="type"><option value="store">Store</option><option value="kitchen">Kitchen</option><option value="outlet">Outlet</option><option value="warehouse">Warehouse</option></select></label><button type="submit">Add location</button></form>
 <form data-pr2-transfer data-admin-only><h3>Transfer between locations</h3><label>Ingredient<select name="ingredient" required></select></label>
 <label>From location<select name="from" required></select></label><label>To location<select name="to" required></select></label>
 <label>Quantity<input name="quantity" type="number" min=".001" step=".001" required></label><label>Reason<input name="reason" maxlength="500" value="Inter-store transfer" required></label><button type="submit">Record transfer</button></form>
 </div>
 <h3>Inventory valuation & low-stock alerts</h3><div class="table-scroll"><table><thead><tr><th>Ingredient</th><th>Stock</th><th>Low threshold</th><th>Latest unit cost</th><th>Estimated value</th><th>Status</th></tr></thead><tbody data-pr2-status><tr><td colspan="6">Loading…</td></tr></tbody></table></div>
 <h3>Expiry alerts (next 30 days)</h3><div class="table-scroll"><table><thead><tr><th>Ingredient</th><th>Lot</th><th>Remaining</th><th>Expires</th><th>Alert</th></tr></thead><tbody data-pr2-expiry><tr><td colspan="5">Loading…</td></tr></tbody></table></div>`;
 section.append(panel);
 const $=q=>panel.querySelector(q),say=(msg,bad=false)=>{const e=$('[data-pr2-message]');e.textContent=msg;e.dataset.error=bad?'true':'false';};
 const milli=v=>{const n=Math.round(Number(v)*1000);if(!Number.isSafeInteger(n)||n<0)throw Error('Enter a valid non-negative quantity.');return n;};
 const paise=v=>{const n=Math.round(Number(v)*100);if(!Number.isSafeInteger(n)||n<0)throw Error('Enter a valid non-negative cost.');return n;};
 const opts=rows=>rows.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join('');
 async function load(){
  const [ings,sup,loc,status,expiry]=await Promise.all([
   client.from('ingredients').select('id,name,unit_code').eq('restaurant_id',restaurantId).eq('is_active',true).order('name'),
   client.from('suppliers').select('id,name').eq('restaurant_id',restaurantId).eq('is_active',true).order('name'),
   client.from('inventory_locations').select('id,name').eq('restaurant_id',restaurantId).eq('is_active',true).order('name'),
   client.from('inventory_ingredient_status').select('*').eq('restaurant_id',restaurantId).order('name'),
   client.from('inventory_expiry_alerts').select('*').eq('restaurant_id',restaurantId).order('expires_at')
  ]);
  for(const r of [ings,sup,loc,status,expiry])if(r.error)throw r.error;
  const ingredients=ings.data||[],locations=loc.data||[];
  panel.querySelectorAll('[data-pr2-receive] select[name=ingredient],[data-pr2-waste] select,[data-pr2-count] select,[data-pr2-transfer] select[name=ingredient]').forEach(e=>e.innerHTML=opts(ingredients));
  $('[data-pr2-receive] select[name=supplier]').innerHTML=opts(sup.data||[]);
  $('[data-pr2-transfer] select[name=from]').innerHTML=opts(locations);
  $('[data-pr2-transfer] select[name=to]').innerHTML=opts(locations);
  $('[data-pr2-status]').innerHTML=(status.data||[]).map(x=>'<tr><td>'+esc(x.name)+'</td><td>'+qty(x.stock_quantity_milli)+' '+esc(x.unit_code)+'</td><td>'+qty(x.low_stock_threshold_milli)+'</td><td>₹'+(Number(x.latest_unit_cost_paise||0)/100).toFixed(2)+'</td><td>₹'+Number(x.estimated_value_rupees||0).toFixed(2)+'</td><td>'+(x.is_low_stock?'LOW STOCK':'OK')+'</td></tr>').join('')||'<tr><td colspan="6">No ingredients configured.</td></tr>';
  $('[data-pr2-expiry]').innerHTML=(expiry.data||[]).map(x=>'<tr><td>'+esc(x.ingredient_name)+'</td><td>'+esc(x.lot_number||'—')+'</td><td>'+qty(x.quantity_remaining_milli)+'</td><td>'+esc(x.expires_at)+'</td><td>'+esc(x.alert_status)+'</td></tr>').join('')||'<tr><td colspan="5">No lots expiring in the next 30 days.</td></tr>';
 }
 async function submit(selector,fn){$(selector).addEventListener('submit',async e=>{e.preventDefault();try{await fn(new FormData(e.currentTarget));e.currentTarget.reset();await load();}catch(err){say(err.message||String(err),true);}});}
 const rpc=async(name,args)=>{const {data,error}=await client.rpc(name,args);if(error)throw error;return data;};
 submit('[data-pr2-receive]',async fd=>{const data=await rpc('receive_ingredient_purchase',{p_restaurant_id:restaurantId,p_supplier_id:fd.get('supplier'),p_ingredient_id:fd.get('ingredient'),p_invoice_number:String(fd.get('invoice')).trim(),p_quantity_milli:milli(fd.get('quantity')),p_unit_cost_paise:paise(fd.get('cost')),p_expires_at:fd.get('expiry')||null,p_lot_number:fd.get('lot')||null,p_idempotency_key:crypto.randomUUID()});say('Ingredient receipt posted. Lot: '+data);});
 submit('[data-pr2-waste]',async fd=>{const data=await rpc('record_ingredient_wastage',{p_restaurant_id:restaurantId,p_ingredient_id:fd.get('ingredient'),p_quantity_milli:milli(fd.get('quantity')),p_reason:String(fd.get('reason')).trim(),p_idempotency_key:crypto.randomUUID()});say('Wastage recorded. Remaining stock: '+qty(data));});
 submit('[data-pr2-count]',async fd=>{const data=await rpc('post_ingredient_stock_count',{p_restaurant_id:restaurantId,p_ingredient_id:fd.get('ingredient'),p_counted_quantity_milli:milli(fd.get('quantity')),p_reason:String(fd.get('reason')).trim(),p_idempotency_key:crypto.randomUUID()});say('Physical count posted. Stock reconciled to '+qty(data));});
 submit('[data-pr2-location]',async fd=>{const {error}=await client.from('inventory_locations').insert({restaurant_id:restaurantId,name:String(fd.get('name')).trim(),location_type:fd.get('type')});if(error)throw error;say('Inventory location created.');});
 submit('[data-pr2-transfer]',async fd=>{const data=await rpc('transfer_ingredient_stock',{p_restaurant_id:restaurantId,p_ingredient_id:fd.get('ingredient'),p_from_location_id:fd.get('from'),p_to_location_id:fd.get('to'),p_quantity_milli:milli(fd.get('quantity')),p_reason:String(fd.get('reason')).trim(),p_idempotency_key:crypto.randomUUID()});say('Transfer ledger recorded: '+data);});
 load().catch(e=>say(e.message,true));
 }
 document.addEventListener('funtastik:workspace-ready',mount);if(root.dataset.restaurantId)mount();
})();