import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.8";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const providers = new Set(["booking_com", "expedia", "agoda"]);
const modes = new Set(["mock", "sandbox", "live"]);
const encoder = new TextEncoder();
const toBase64 = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes));
const fromBase64 = (value: string) => Uint8Array.from(atob(value), c => c.charCodeAt(0));

async function encryptCredentials(value: Record<string, unknown>) {
  const secret = Deno.env.get("INTEGRATION_CREDENTIALS_ENCRYPTION_KEY");
  if (!secret) throw new Error("Credential encryption is not configured on the server.");
  const raw = fromBase64(secret);
  if (raw.length !== 32) throw new Error("Credential encryption key must be a base64-encoded 32-byte key.");
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const plaintext = encoder.encode(JSON.stringify(value));
  const encrypted = await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, plaintext);
  return { ciphertext: toBase64(new Uint8Array(encrypted)), nonce: toBase64(nonce), key_version: "v1" };
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed." }, 405);
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return json({ error: "Server configuration is incomplete." }, 500);
  const authorization = req.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return json({ error: "Authentication required." }, 401);

  const userClient = createClient(url, anonKey, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false } });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) return json({ error: "Authentication required." }, 401);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body." }, 400); }
  const restaurantId = String(body.restaurant_id || "");
  const action = String(body.action || "");
  if (!/^[0-9a-f-]{36}$/i.test(restaurantId)) return json({ error: "A valid restaurant is required." }, 400);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: property, error: propertyError } = await admin.from("hotel_properties")
    .select("id,display_name").eq("restaurant_id", restaurantId).eq("is_active", true).maybeSingle();
  if (propertyError || !property) return json({ error: "Hotel property not found for this restaurant." }, 404);
  const { data: allowed, error: permissionError } = await userClient.rpc("has_hotel_admin_access", { p_hotel_id: property.id });
  if (permissionError || allowed !== true) return json({ error: "Only an active hotel owner or manager can manage channel connections." }, 403);

  const log = async (provider: string, connectionId: string | null, eventType: string, status: string, message: string, details: Record<string, unknown> = {}) => {
    await admin.from("integration_sync_logs").insert({
      hotel_id: property.id, connection_id: connectionId, provider, event_type: eventType,
      status, message, details, actor_user_id: authData.user.id,
    });
  };

  try {
    if (action === "sync_event") {
      const connectionId=String(body.connection_id||"");
      const eventId=String(body.event_id||"").trim();
      const eventType=String(body.event_type||"");
      const payload=body.payload;
      if(!connectionId||!eventId||!["reservation.created","reservation.modified","reservation.cancelled"].includes(eventType)||!payload||typeof payload!=="object"||Array.isArray(payload))
        return json({error:"Provide a channel, unique event ID, supported reservation event type and normalized reservation payload."},400);
      const {data:connection,error:connectionError}=await admin.from("hotel_channel_connections")
        .select("id,provider,connection_mode").eq("hotel_id",property.id).eq("id",connectionId).maybeSingle();
      if(connectionError) throw connectionError;
      if(!connection) return json({error:"Channel connection not found for this hotel."},404);
      if(connection.connection_mode==="live") return json({error:"Live provider payloads must arrive through the verified provider webhook adapter. Manual import is limited to mock and sandbox connections."},400);
      const {data,error}=await admin.rpc("hotel_process_channel_reservation_event",{
        p_connection_id:connectionId,p_provider_event_id:eventId,p_event_type:eventType,p_payload:payload,p_actor_user_id:authData.user.id
      });
      if(error) throw error;
      return json({result:data});
    }

    if (action === "retry_event") {
      const eventId=String(body.event_id||"");
      if(!eventId) return json({error:"Choose a failed synchronization event."},400);
      const {data:event,error:eventError}=await admin.from("integration_webhook_events")
        .select("id,connection_id,provider_event_id,event_type,payload,status")
        .eq("hotel_id",property.id).eq("id",eventId).maybeSingle();
      if(eventError) throw eventError;
      if(!event) return json({error:"Synchronization event not found for this hotel."},404);
      if(event.status==="processed") return json({result:{ok:true,duplicate:true,event_id:event.id},message:"This event has already been processed."});
      const {data,error}=await admin.rpc("hotel_process_channel_reservation_event",{
        p_connection_id:event.connection_id,p_provider_event_id:event.provider_event_id,p_event_type:event.event_type,
        p_payload:event.payload,p_actor_user_id:authData.user.id
      });
      if(error) throw error;
      return json({result:data});
    }

    if (action === "sync_history") {
      const [events,jobs,notifications]=await Promise.all([
        admin.from("integration_webhook_events").select("id,connection_id,provider,provider_event_id,event_type,status,attempts,last_error,received_at,processed_at").eq("hotel_id",property.id).order("received_at",{ascending:false}).limit(100),
        admin.from("integration_sync_jobs").select("id,event_id,connection_id,status,attempts,next_attempt_at,last_error,updated_at").eq("hotel_id",property.id).order("updated_at",{ascending:false}).limit(100),
        admin.from("hotel_channel_notifications").select("id,reservation_id,event_id,audience,notification_type,title,message,read_at,created_at").eq("hotel_id",property.id).order("created_at",{ascending:false}).limit(50)
      ]);
      for(const result of [events,jobs,notifications]) if(result.error) throw result.error;
      return json({events:events.data||[],jobs:jobs.data||[],notifications:notifications.data||[]});
    }

    if (action === "rate_queue") {
      const {data,error}=await admin.from("hotel_channel_rate_jobs")
        .select("id,connection_id,tariff_id,stay_date,status,attempts,next_attempt_at,last_error,updated_at")
        .eq("hotel_id",property.id).in("status",["queued","processing","retry","dead_letter","blocked"])
        .order("updated_at",{ascending:false}).limit(200);
      if(error) throw error;
      return json({jobs:data||[]});
    }

    if (action === "retry_rate") {
      const jobId=String(body.job_id||"");
      if(!jobId) return json({error:"Choose a rate publication job."},400);
      const {data,error}=await admin.from("hotel_channel_rate_jobs")
        .update({status:"queued",attempts:0,next_attempt_at:new Date().toISOString(),last_error:null,updated_at:new Date().toISOString()})
        .eq("hotel_id",property.id).eq("id",jobId).in("status",["retry","dead_letter","blocked"])
        .select("id,status").maybeSingle();
      if(error) throw error;
      if(!data) return json({error:"Only retryable, blocked or dead-letter rate jobs can be requeued."},409);
      return json({job:data,message:"Rate publication requeued. Delivery is still pending a certified provider adapter."});
    }

    if (action === "activate_live") {
      const connectionId=String(body.connection_id||"");
      if(!connectionId) return json({error:"Choose a channel connection."},400);
      const {data:connection,error:connectionError}=await admin.from("hotel_channel_connections")
        .select("provider").eq("hotel_id",property.id).eq("id",connectionId).maybeSingle();
      if(connectionError) throw connectionError;
      if(!connection) return json({error:"Channel connection not found for this hotel."},404);
      const {data,error}=await admin.rpc("hotel_channel_activate_live_connection",{p_connection_id:connectionId});
      if(error) throw error;
      await log(connection.provider,connectionId,"live_activation","pending","Live activation gate passed. A provider health check is still required.",{result:data});
      return json({result:data});
    }

    if (action === "revenue_intelligence") {
      const from=String(body.from_date||new Date(Date.now()-29*86400000).toISOString().slice(0,10));
      const to=String(body.to_date||new Date().toISOString().slice(0,10));
      const validDate=(value:string)=>/^\d{4}-\d{2}-\d{2}$/.test(value)&&!Number.isNaN(Date.parse(value+"T00:00:00Z"));
      if(!validDate(from)||!validDate(to)||to<from||Math.round((Date.parse(to+"T00:00:00Z")-Date.parse(from+"T00:00:00Z"))/86400000)>365)
        return json({error:"Choose a valid revenue report range of up to 366 days."},400);
      const {data,error}=await admin.rpc("hotel_channel_revenue_intelligence",{
        p_hotel_id:property.id,p_from_date:from,p_to_date:to
      });
      if(error) throw error;
      await log("internal",null,"revenue_intelligence_viewed","success","Hotel revenue intelligence report generated.",{from_date:from,to_date:to});
      return json({report:data});
    }

    if (action === "reconcile_inventory") {
      const start=String(body.start_date||new Date().toISOString().slice(0,10));
      const days=Math.max(1,Math.min(366,Number(body.days||90)));
      const {data,error}=await admin.rpc("hotel_reconcile_inventory",{p_hotel_id:property.id,p_start_date:start,p_days:days});
      if(error) throw error;
      await log("internal",null,"inventory_reconciliation","success","Inventory reconciliation completed.",{start_date:start,days,result:data});
      return json({result:data});
    }

    if (action === "inventory_conflicts") {
      const {data,error}=await admin.from("hotel_inventory_conflicts")
        .select("id,room_type_id,stay_date,conflict_type,reserved_units,capacity_units,details,status,detected_at")
        .eq("hotel_id",property.id).in("status",["open","investigating"]).order("stay_date").limit(250);
      if(error) throw error;
      return json({conflicts:data||[]});
    }

    if (action === "availability_queue") {
      const {data,error}=await admin.from("hotel_channel_availability_jobs")
        .select("id,connection_id,room_type_id,stay_date,status,attempts,next_attempt_at,last_error,updated_at")
        .eq("hotel_id",property.id).in("status",["queued","processing","retry","dead_letter"])
        .order("updated_at",{ascending:false}).limit(150);
      if(error) throw error;
      return json({jobs:data||[]});
    }

    if (action === "retry_availability") {
      const jobId=String(body.job_id||"");
      if(!jobId) return json({error:"Choose an availability job to retry."},400);
      const {data,error}=await admin.from("hotel_channel_availability_jobs")
        .update({status:"queued",attempts:0,next_attempt_at:new Date().toISOString(),last_error:null,updated_at:new Date().toISOString()})
        .eq("hotel_id",property.id).eq("id",jobId).in("status",["retry","dead_letter"]).select("id,status").maybeSingle();
      if(error) throw error;
      if(!data) return json({error:"Only retryable or dead-letter jobs can be requeued."},409);
      return json({job:data,message:"Availability update requeued. A configured worker must deliver it to the provider."});
    }

    if (action === "resolve_conflict") {
      const conflictId=String(body.conflict_id||"");
      if(!conflictId) return json({error:"Choose an inventory conflict."},400);
      const {data,error}=await admin.from("hotel_inventory_conflicts")
        .update({status:"resolved",resolved_at:new Date().toISOString(),resolved_by:authData.user.id})
        .eq("hotel_id",property.id).eq("id",conflictId).in("status",["open","investigating"])
        .select("id,status").maybeSingle();
      if(error) throw error;
      if(!data) return json({error:"Inventory conflict was not found or is already closed."},409);
      return json({conflict:data});
    }

    if (action === "list") {
      const [connections, mappings, logs, roomTypes, tariffs, rateMappings, authorizations, providerRuns, rateJobs] = await Promise.all([
        admin.from("hotel_channel_connections").select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at,metadata,created_at,updated_at").eq("hotel_id", property.id).order("provider"),
        admin.from("hotel_channel_room_mappings").select("id,connection_id,room_type_id,external_room_type_id,external_room_type_name,updated_at").eq("hotel_id", property.id),
        admin.from("integration_sync_logs").select("id,connection_id,provider,event_type,status,message,created_at").eq("hotel_id", property.id).order("created_at", { ascending: false }).limit(50),
        admin.from("hotel_room_types").select("id,name,code,base_occupancy,max_adults,max_children").eq("hotel_id", property.id).eq("is_active", true).order("name"),
        admin.from("hotel_tariffs").select("id,room_type_id,name,code,rate_plan,base_rate,extra_adult_rate,extra_child_rate,is_refundable,minimum_stay_nights,maximum_stay_nights,closed_to_arrival,closed_to_departure,valid_from,valid_to,days_of_week").eq("hotel_id", property.id).eq("is_active", true).order("name"),
        admin.from("hotel_channel_rate_mappings").select("id,connection_id,tariff_id,external_rate_plan_id,external_rate_plan_name").eq("hotel_id", property.id),
        admin.from("hotel_channel_provider_authorizations").select("connection_id,provider,authorization_status,sandbox_status,provider_account_reference,authorized_scopes,authorized_at,authorization_expires_at,last_sandbox_test_at,last_sandbox_error,adapter_version").eq("hotel_id", property.id),
        admin.from("hotel_channel_provider_sync_runs").select("id,connection_id,provider,operation,execution_mode,status,error_category,error_code,error_message,provider_request_id,started_at,completed_at").eq("hotel_id", property.id).order("started_at", {ascending:false}).limit(100),
        admin.from("hotel_channel_rate_jobs").select("id,connection_id,tariff_id,stay_date,status,attempts,next_attempt_at,last_error,updated_at").eq("hotel_id", property.id).order("updated_at", {ascending:false}).limit(150),
      ]);
      for (const result of [connections,mappings,logs,roomTypes,tariffs,rateMappings,authorizations,providerRuns,rateJobs]) if (result.error) throw result.error;
      return json({ property, connections: connections.data || [], mappings: mappings.data || [], logs: logs.data || [], room_types: roomTypes.data || [], tariffs: tariffs.data || [], rate_mappings: rateMappings.data || [], authorizations: authorizations.data || [], provider_runs: providerRuns.data || [], rate_jobs: rateJobs.data || [] });
    }

    if (action === "save_connection") {
      const provider = String(body.provider || "");
      const mode = String(body.connection_mode || "mock");
      if (!providers.has(provider) || !modes.has(mode)) return json({ error: "Unsupported provider or connection mode." }, 400);
      if (mode === "live") return json({ error: "Live mode cannot be selected directly. Complete provider authorization and sandbox certification, then use the server-side live activation workflow." }, 403);
      const connectionId = typeof body.connection_id === "string" ? body.connection_id : null;
      const encryptedCredentials = body.credentials && typeof body.credentials === "object" && !Array.isArray(body.credentials)
        ? await encryptCredentials(body.credentials as Record<string, unknown>) : null;
      const values = {
        hotel_id: property.id, provider, connection_mode: mode,
        external_property_id: String(body.external_property_id || "").trim() || null,
        status: "pending", last_error: null, created_by: authData.user.id, updated_at: new Date().toISOString(),
      };
      let saved;
      if (connectionId) {
        const { data: existing } = await admin.from("hotel_channel_connections").select("id").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle();
        if (!existing) return json({ error: "Channel connection not found." }, 404);
        const { data, error } = await admin.from("hotel_channel_connections").update(values).eq("id", connectionId).eq("hotel_id", property.id).select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at").single();
        if (error) throw error; saved = data;
      } else {
        const { data, error } = await admin.from("hotel_channel_connections").upsert(values, { onConflict: "hotel_id,provider" }).select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at").single();
        if (error) throw error; saved = data;
      }
      if (encryptedCredentials) {
        const { error } = await admin.from("integration_credentials").upsert({
          hotel_id: property.id, connection_id: saved.id, ...encryptedCredentials, updated_at: new Date().toISOString(),
        }, { onConflict: "connection_id" });
        if (error) throw error;
      }
      await log(provider, saved.id, "connection_saved", "pending", "Channel connection settings saved.");
      return json({ connection: saved });
    }

    if (action === "save_mapping") {
      const connectionId = String(body.connection_id || "");
      const roomTypeId = String(body.room_type_id || "");
      const externalId = String(body.external_room_type_id || "").trim();
      if (!connectionId || !roomTypeId || !externalId) return json({ error: "Choose a connection, Funtastik room type and external room type ID." }, 400);
      const [{ data: connection }, { data: roomType }] = await Promise.all([
        admin.from("hotel_channel_connections").select("id,provider").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle(),
        admin.from("hotel_room_types").select("id").eq("id", roomTypeId).eq("hotel_id", property.id).maybeSingle(),
      ]);
      if (!connection || !roomType) return json({ error: "The selected channel or room type does not belong to this hotel." }, 403);
      const { data, error } = await admin.from("hotel_channel_room_mappings").upsert({
        hotel_id: property.id, connection_id: connectionId, room_type_id: roomTypeId,
        external_room_type_id: externalId, external_room_type_name: String(body.external_room_type_name || "").trim() || null,
        updated_at: new Date().toISOString(),
      }, { onConflict: "connection_id,room_type_id" }).select("id,connection_id,room_type_id,external_room_type_id,external_room_type_name").single();
      if (error) throw error;
      await log(connection.provider, connectionId, "room_mapping_saved", "success", "Room type mapping saved.");
      return json({ mapping: data });
    }

    if (action === "calendar") {
      const start = String(body.start_date || "");
      const end = String(body.end_date || "");
      const connectionId = String(body.connection_id || "");
      const validDate = (value: string) => /^\d{4}-\d{2}-\d{2}$/.test(value) && !Number.isNaN(Date.parse(value + "T00:00:00Z"));
      if (!validDate(start) || !validDate(end) || end < start) return json({ error: "Choose a valid calendar date range." }, 400);
      const span = Math.round((Date.parse(end + "T00:00:00Z") - Date.parse(start + "T00:00:00Z")) / 86400000) + 1;
      if (span > 62) return json({ error: "Calendar views are limited to 62 days at a time." }, 400);
      const { data: connection, error: connectionError } = await admin.from("hotel_channel_connections")
        .select("id,provider").eq("hotel_id", property.id).eq("id", connectionId).maybeSingle();
      if (connectionError) throw connectionError;
      if (!connection) return json({ error: "Choose a channel connection for this inventory calendar." }, 400);
      const endExclusive = new Date(Date.parse(end + "T00:00:00Z") + 86400000).toISOString().slice(0,10);
      const [rooms, reservations, allocations, inventory, rates, tariffs] = await Promise.all([
        admin.from("hotel_rooms").select("id,room_number,room_type_id,operational_status,housekeeping_status,is_active").eq("hotel_id", property.id).eq("is_active", true),
        admin.from("hotel_reservations").select("id,room_id,room_type_id,status,check_in_date,check_out_date,rooms_count").eq("hotel_id", property.id).in("status", ["pending","confirmed","checked_in"]).lt("check_in_date", endExclusive).gt("check_out_date", start),
        admin.from("hotel_reservation_room_allocations").select("id,reservation_id,room_id,check_in_date,check_out_date").eq("hotel_id", property.id).eq("is_active", true).lt("check_in_date", endExclusive).gt("check_out_date", start),
        admin.from("hotel_channel_inventory").select("id,room_type_id,scope_type,scope_id,room_id,stay_date,allotment,stop_sell,status_override,minimum_stay_nights,maximum_stay_nights,closed_to_arrival,closed_to_departure").eq("hotel_id", property.id).eq("connection_id", connectionId).gte("stay_date", start).lte("stay_date", end),
        admin.from("hotel_rate_calendar").select("id,tariff_id,stay_date,nightly_rate,extra_adult_rate,extra_child_rate,is_refundable,minimum_stay_nights,maximum_stay_nights,closed_to_arrival,closed_to_departure,season_label").eq("hotel_id", property.id).gte("stay_date", start).lte("stay_date", end),
        admin.from("hotel_tariffs").select("id,room_type_id,name,rate_plan,base_rate,extra_adult_rate,extra_child_rate,is_refundable,minimum_stay_nights,maximum_stay_nights,closed_to_arrival,closed_to_departure,valid_from,valid_to,days_of_week").eq("hotel_id", property.id).eq("is_active", true),
      ]);
      for (const result of [rooms,reservations,allocations,inventory,rates,tariffs]) if (result.error) throw result.error;
      const reservationById = new Map((reservations.data || []).map(r => [r.id,r]));
      const days: Record<string, unknown>[] = [];
      for (let offset=0; offset<span; offset++) {
        const day = new Date(Date.parse(start + "T00:00:00Z") + offset*86400000).toISOString().slice(0,10);
        const dayAllocations = (allocations.data || []).filter(a => a.check_in_date <= day && a.check_out_date > day);
        const dayReservations = (reservations.data || []).filter(r => r.check_in_date <= day && r.check_out_date > day);
        const roomRows = (rooms.data || []).map(room => {
          const reservation = dayReservations.find(r => r.room_id === room.id) ||
            (() => { const a=dayAllocations.find(x=>x.room_id===room.id); return a ? reservationById.get(a.reservation_id) : null; })();
          const override = (inventory.data || []).find(i => i.stay_date===day && i.scope_type==="room" && i.scope_id===room.id);
          let status = "available";
          if (reservation) status = reservation.status==="checked_in" ? "occupied" : "reserved";
          else if (override?.status_override) status = override.status_override;
          else if (override?.stop_sell) status = "blocked";
          else if (room.operational_status==="blocked") status = "blocked";
          else if (["maintenance","cleaning"].includes(room.operational_status) || ["out_of_order","dirty","in_progress"].includes(room.housekeeping_status)) status = "out_of_service";
          return { id:room.id,room_number:room.room_number,room_type_id:room.room_type_id,status };
        });
        const unassignedByType = new Map<string,number>();
        for (const reservation of dayReservations) {
          const assignedRoomIds=new Set(dayAllocations.filter(a=>a.reservation_id===reservation.id).map(a=>a.room_id));
          if(reservation.room_id) assignedRoomIds.add(reservation.room_id);
          const unassigned=Math.max(0,Number(reservation.rooms_count||1)-assignedRoomIds.size);
          if(unassigned) unassignedByType.set(reservation.room_type_id,(unassignedByType.get(reservation.room_type_id)||0)+unassigned);
        }
        const types = (roomRows.reduce((acc: Map<string,any>,room:any) => {
          if (!acc.has(room.room_type_id)) acc.set(room.room_type_id,{room_type_id:room.room_type_id,date:day,total_units:0,available_units:0,reserved_units:0,occupied_units:0,blocked_units:0,out_of_service_units:0,rooms:[]});
          const item=acc.get(room.room_type_id);item.total_units++;item[room.status+"_units"]=(item[room.status+"_units"]||0)+1;item.rooms.push(room);return acc;
        },new Map())).values();
        for (const item of types) {
          const unassigned=unassignedByType.get(item.room_type_id)||0;
          item.available_units=Math.max(0,item.available_units-unassigned);
          const override=(inventory.data||[]).find(i=>i.stay_date===day&&i.scope_type==="room_type"&&i.scope_id===item.room_type_id);
          item.unassigned_reservations=unassigned;
          item.allotment=override?.allotment??null;
          item.stop_sell=Boolean(override?.stop_sell);
          item.minimum_stay_nights=override?.minimum_stay_nights??null;
          item.maximum_stay_nights=override?.maximum_stay_nights??null;
          item.closed_to_arrival=Boolean(override?.closed_to_arrival);
          item.closed_to_departure=Boolean(override?.closed_to_departure);
          item.effective_available= item.stop_sell ? 0 : item.allotment===null ? item.available_units : Math.min(item.available_units,item.allotment);
          item.channel_status=item.stop_sell ? "blocked" : "available";
          days.push(item);
        }
      }
      const overrides = new Map((rates.data||[]).map(rate => [rate.tariff_id+"|"+rate.stay_date,rate]));
      const effectiveRates: Record<string, unknown>[] = [];
      for(let offset=0;offset<span;offset++){
        const day=new Date(Date.parse(start+"T00:00:00Z")+offset*86400000).toISOString().slice(0,10);
        const weekday=new Date(day+"T00:00:00Z").getUTCDay();
        for(const tariff of tariffs.data||[]){
          if(tariff.valid_from&&day<tariff.valid_from || tariff.valid_to&&day>tariff.valid_to) continue;
          if(Array.isArray(tariff.days_of_week)&&!tariff.days_of_week.includes(weekday)) continue;
          const override=overrides.get(tariff.id+"|"+day);
          effectiveRates.push({
            id:override?.id||null,tariff_id:tariff.id,stay_date:day,
            nightly_rate:override?.nightly_rate??tariff.base_rate,
            extra_adult_rate:override?.extra_adult_rate??tariff.extra_adult_rate,
            extra_child_rate:override?.extra_child_rate??tariff.extra_child_rate,
            is_refundable:override?.is_refundable??tariff.is_refundable,
            minimum_stay_nights:override?.minimum_stay_nights??tariff.minimum_stay_nights,
            maximum_stay_nights:override?.maximum_stay_nights??tariff.maximum_stay_nights,
            closed_to_arrival:override?.closed_to_arrival??tariff.closed_to_arrival,
            closed_to_departure:override?.closed_to_departure??tariff.closed_to_departure,
            season_label:override?.season_label??(tariff.rate_plan==="seasonal"?"Seasonal base tariff":null),
            rate_source:override?"calendar_override":"base_tariff"
          });
        }
      }
      return json({ connection, start_date:start, end_date:end, inventory:days, rooms:rooms.data||[], rates:effectiveRates });
    }

    if (action === "bulk_inventory") {
      const connectionId=String(body.connection_id||""), roomTypeId=String(body.room_type_id||"");
      const scopeType=String(body.scope_type||"room_type"), roomId=String(body.room_id||"");
      const start=String(body.start_date||""), end=String(body.end_date||"");
      const validDate=(value:string)=>/^\d{4}-\d{2}-\d{2}$/.test(value)&&!Number.isNaN(Date.parse(value+"T00:00:00Z"));
      if(!providers.has(String(body.provider||"")) && !connectionId) return json({error:"Choose a channel connection."},400);
      if(!validDate(start)||!validDate(end)||end<start) return json({error:"Choose a valid inventory date range."},400);
      const span=Math.round((Date.parse(end+"T00:00:00Z")-Date.parse(start+"T00:00:00Z"))/86400000)+1;
      if(span>365) return json({error:"Bulk inventory updates are limited to 365 days."},400);
      if(!["room_type","room"].includes(scopeType)) return json({error:"Invalid inventory scope."},400);
      const {data:connection}=await admin.from("hotel_channel_connections").select("id,provider").eq("hotel_id",property.id).eq("id",connectionId).maybeSingle();
      const {data:roomType}=await admin.from("hotel_room_types").select("id").eq("hotel_id",property.id).eq("id",roomTypeId).maybeSingle();
      if(!connection||!roomType) return json({error:"Channel and room type must belong to this hotel."},403);
      if(scopeType==="room"){
        const {data:room}=await admin.from("hotel_rooms").select("id,room_type_id").eq("hotel_id",property.id).eq("id",roomId).eq("is_active",true).maybeSingle();
        if(!room||room.room_type_id!==roomTypeId) return json({error:"The selected room does not belong to this room type and hotel."},403);
      }
      const allotment=body.allotment===""||body.allotment===null||body.allotment===undefined?null:Number(body.allotment);
      const minimum=body.minimum_stay_nights===""||body.minimum_stay_nights===null?null:Number(body.minimum_stay_nights);
      const maximum=body.maximum_stay_nights===""||body.maximum_stay_nights===null?null:Number(body.maximum_stay_nights);
      if(allotment!==null&&(!Number.isInteger(allotment)||allotment<0||allotment>10000)) return json({error:"Allotment must be a whole number between 0 and 10,000."},400);
      if(minimum!==null&&(!Number.isInteger(minimum)||minimum<1||minimum>365)) return json({error:"Minimum stay must be between 1 and 365 nights."},400);
      if(maximum!==null&&(!Number.isInteger(maximum)||maximum<1||maximum>365||(minimum!==null&&maximum<minimum))) return json({error:"Maximum stay must be greater than or equal to minimum stay."},400);
      if(body.status_override&&!["blocked","out_of_service"].includes(String(body.status_override))) return json({error:"Invalid room status override."},400);
      const rows=[];
      for(let offset=0;offset<span;offset++){
        const day=new Date(Date.parse(start+"T00:00:00Z")+offset*86400000).toISOString().slice(0,10);
        rows.push({hotel_id:property.id,connection_id:connectionId,room_type_id:roomTypeId,scope_type:scopeType,scope_id:scopeType==="room"?roomId:roomTypeId,room_id:scopeType==="room"?roomId:null,stay_date:day,allotment,stop_sell:Boolean(body.stop_sell),status_override:body.status_override||null,minimum_stay_nights:minimum,maximum_stay_nights:maximum,closed_to_arrival:Boolean(body.closed_to_arrival),closed_to_departure:Boolean(body.closed_to_departure),updated_by:authData.user.id,updated_at:new Date().toISOString()});
      }
      const {error}=await admin.from("hotel_channel_inventory").upsert(rows,{onConflict:"hotel_id,connection_id,room_type_id,scope_type,scope_id,stay_date"});
      if(error) throw error;
      await log(connection.provider,connectionId,"inventory_bulk_updated","success","Channel inventory controls updated.",{room_type_id:roomTypeId,scope_type:scopeType,start_date:start,end_date:end,days:span});
      return json({updated_days:span,message:"Inventory controls saved. Available room counts remain calculated from live hotel rooms and active reservations."});
    }

    if (action === "save_rate_mapping") {
      const connectionId=String(body.connection_id||""),tariffId=String(body.tariff_id||"");
      const externalId=String(body.external_rate_plan_id||"").trim();
      if(!connectionId||!tariffId||!externalId) return json({error:"Choose a channel, rate plan and external rate plan ID."},400);
      const [{data:connection},{data:tariff}] = await Promise.all([
        admin.from("hotel_channel_connections").select("id,provider").eq("hotel_id",property.id).eq("id",connectionId).maybeSingle(),
        admin.from("hotel_tariffs").select("id,room_type_id").eq("hotel_id",property.id).eq("id",tariffId).eq("is_active",true).maybeSingle()
      ]);
      if(!connection||!tariff) return json({error:"Channel or active rate plan not found for this hotel."},403);
      const {data:roomMapping}=await admin.from("hotel_channel_room_mappings").select("id").eq("hotel_id",property.id).eq("connection_id",connectionId).eq("room_type_id",tariff.room_type_id).maybeSingle();
      if(!roomMapping) return json({error:"Map this rate plan's room type to the selected channel before mapping the rate plan."},400);
      const {data,error}=await admin.from("hotel_channel_rate_mappings").upsert({hotel_id:property.id,connection_id:connectionId,tariff_id:tariffId,external_rate_plan_id:externalId,external_rate_plan_name:String(body.external_rate_plan_name||"").trim()||null,updated_at:new Date().toISOString()},{onConflict:"connection_id,tariff_id"}).select("id,connection_id,tariff_id,external_rate_plan_id,external_rate_plan_name").single();
      if(error) throw error;
      await log(connection.provider,connectionId,"rate_mapping_saved","success","Rate plan mapping validated and saved.");
      return json({mapping:data,message:"Rate plan mapping validated against the channel room-type mapping."});
    }

    if (action === "bulk_rates") {
      const connectionId=String(body.connection_id||""),tariffId=String(body.tariff_id||"");
      const start=String(body.start_date||""),end=String(body.end_date||"");
      const validDate=(value:string)=>/^\d{4}-\d{2}-\d{2}$/.test(value)&&!Number.isNaN(Date.parse(value+"T00:00:00Z"));
      if(!validDate(start)||!validDate(end)||end<start) return json({error:"Choose a valid rate date range."},400);
      const span=Math.round((Date.parse(end+"T00:00:00Z")-Date.parse(start+"T00:00:00Z"))/86400000)+1;
      if(span>365) return json({error:"Bulk rate updates are limited to 365 days."},400);
      const {data:connection}=await admin.from("hotel_channel_connections").select("id,provider").eq("hotel_id",property.id).eq("id",connectionId).maybeSingle();
      const {data:tariff}=await admin.from("hotel_tariffs").select("id,room_type_id,base_rate,rate_plan").eq("hotel_id",property.id).eq("id",tariffId).eq("is_active",true).maybeSingle();
      if(!connection||!tariff) return json({error:"Channel or active rate plan not found for this hotel."},403);
      const {data:roomMapping}=await admin.from("hotel_channel_room_mappings").select("id").eq("hotel_id",property.id).eq("connection_id",connectionId).eq("room_type_id",tariff.room_type_id).maybeSingle();
      const {data:rateMapping}=await admin.from("hotel_channel_rate_mappings").select("id").eq("hotel_id",property.id).eq("connection_id",connectionId).eq("tariff_id",tariffId).maybeSingle();
      if(!roomMapping||!rateMapping) return json({error:"Rate publishing validation failed: map the room type and rate plan to this channel first."},400);
      if(tariff.rate_plan==="non_refundable"&&Boolean(body.is_refundable)) return json({error:"A non-refundable base rate plan cannot be published as refundable."},400);
      const rate=Number(body.nightly_rate),extraAdult=Number(body.extra_adult_rate||0),extraChild=Number(body.extra_child_rate||0);
      if(!Number.isFinite(rate)||rate<0||rate>100000000||!Number.isFinite(extraAdult)||extraAdult<0||extraAdult>100000000||!Number.isFinite(extraChild)||extraChild<0||extraChild>100000000) return json({error:"Nightly and extra guest rates must be valid non-negative amounts."},400);
      const minimum=Number(body.minimum_stay_nights||1),maximum=body.maximum_stay_nights===""||body.maximum_stay_nights===null?null:Number(body.maximum_stay_nights);
      if(!Number.isInteger(minimum)||minimum<1||minimum>365||(maximum!==null&&(!Number.isInteger(maximum)||maximum<minimum||maximum>365))) return json({error:"Stay restrictions are invalid. Maximum stay must be at least minimum stay."},400);
      const pattern=String(body.day_pattern||"all");
      if(!["all","weekdays","weekends"].includes(pattern)) return json({error:"Invalid weekday/weekend rate pattern."},400);
      const rows=[];
      for(let offset=0;offset<span;offset++){
        const dayDate=new Date(Date.parse(start+"T00:00:00Z")+offset*86400000),day=dayDate.toISOString().slice(0,10),weekday=dayDate.getUTCDay();
        if(pattern==="weekdays"&&(weekday===0||weekday===6)||pattern==="weekends"&&weekday!==0&&weekday!==6) continue;
        rows.push({hotel_id:property.id,tariff_id:tariffId,stay_date:day,nightly_rate:rate,extra_adult_rate:extraAdult,extra_child_rate:extraChild,is_refundable:Boolean(body.is_refundable),minimum_stay_nights:minimum,maximum_stay_nights:maximum,closed_to_arrival:Boolean(body.closed_to_arrival),closed_to_departure:Boolean(body.closed_to_departure),season_label:String(body.season_label||"").trim()||null,updated_by:authData.user.id,updated_at:new Date().toISOString()});
      }
      if(!rows.length) return json({error:"No dates in the selected range match the weekday/weekend pattern."},400);
      const {error}=await admin.from("hotel_rate_calendar").upsert(rows,{onConflict:"hotel_id,tariff_id,stay_date"});
      if(error) throw error;
      const outboundRows=rows.map((row:any)=>({
        hotel_id:property.id,connection_id:connectionId,tariff_id:tariffId,stay_date:row.stay_date,
        status:"queued",attempts:0,next_attempt_at:new Date().toISOString(),last_error:null,
        payload:{nightly_rate:row.nightly_rate,extra_adult_rate:row.extra_adult_rate,extra_child_rate:row.extra_child_rate,
          is_refundable:row.is_refundable,minimum_stay_nights:row.minimum_stay_nights,
          maximum_stay_nights:row.maximum_stay_nights,closed_to_arrival:row.closed_to_arrival,
          closed_to_departure:row.closed_to_departure}
      }));
      const {error:queueError}=await admin.from("hotel_channel_rate_jobs").upsert(outboundRows,{onConflict:"connection_id,tariff_id,stay_date"});
      if(queueError) throw queueError;
      await log(connection.provider,connectionId,"rate_calendar_updated","pending","Rate calendar saved and outbound OTA rate publication jobs queued. Queueing does not confirm provider delivery.",{tariff_id:tariffId,start_date:start,end_date:end,updated_days:rows.length,day_pattern:pattern,queued_days:outboundRows.length});
      return json({updated_days:rows.length,queued_days:outboundRows.length,message:"Rate calendar saved and outbound publication queued. This does not publish to the OTA yet; provider delivery remains pending until a certified adapter processes the queue."});
    }

    if (action === "test_connection" || action === "reconnect") {
      const connectionId = String(body.connection_id || "");
      const { data: connection, error } = await admin.from("hotel_channel_connections")
        .select("id,provider,connection_mode").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle();
      if (error) throw error;
      if (!connection) return json({ error: "Channel connection not found." }, 404);
      if (action === "reconnect") {
        const { data, error: updateError } = await admin.from("hotel_channel_connections").update({
          status: "pending", last_error: null, updated_at: new Date().toISOString(),
        }).eq("id", connectionId).select("id,status").single();
        if (updateError) throw updateError;
        await log(connection.provider, connectionId, "reconnect_requested", "pending", "Reconnect requested. Provider handshake will run when the authorized adapter is enabled.");
        return json({ connection: data, message: "Reconnect queued. This connection is not represented as live." });
      }
      if (connection.connection_mode !== "mock") {
        const reason = connection.connection_mode === "sandbox"
          ? "Sandbox adapter certification is not yet enabled for this provider. The connection remains pending; no sandbox success is claimed."
          : "Live mode requires verified provider authorization and a passed sandbox certification.";
        await admin.from("hotel_channel_connections").update({ status: "pending", last_error: reason, last_tested_at: new Date().toISOString() }).eq("id", connectionId);
        await log(connection.provider, connectionId, "connection_test", "warning", reason);
        return json({ connection: { id: connectionId, status: "pending", last_error: reason }, message: reason });
      }
      const { data, error: updateError } = await admin.from("hotel_channel_connections").update({
        status: "connected", last_error: null, last_tested_at: new Date().toISOString(), updated_at: new Date().toISOString(),
      }).eq("id", connectionId).select("id,status,last_error,last_tested_at,connection_mode").single();
      if (updateError) throw updateError;
      await log(connection.provider, connectionId, "mock_connection_test", "success", "Mock provider handshake passed. This is a test connection, not a live OTA connection.", { adapter: "mock" });
      return json({ connection: data, message: "Mock provider test passed. No live OTA connection was made." });
    }

    return json({ error: "Unsupported action." }, 400);
  } catch (error) {
    const message = error instanceof Error ? error.message : "Channel Manager request failed.";
    return json({ error: message }, 400);
  }
});
