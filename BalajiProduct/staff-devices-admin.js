(() => {
  "use strict";
  const root = document.querySelector('[data-pos-workspace="master"]');
  const section = document.querySelector("#staff-devices");
  if (!root || !section) return;
  const cfg = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const client = cfg.url && cfg.anonKey && window.supabase?.createClient
    ? window.supabase.createClient(cfg.url, cfg.anonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
      }) : null;
  const $ = selector => section.querySelector(selector);
  const invitationList = $('[data-more-invitation-list]');
  const terminalList = $('[data-more-terminal-list]');
  const message = $('[data-device-admin-message]');
  let restaurantId = null;
  let currentRole = null;
  let busy = false;
  const esc = value => String(value ?? "").replace(/[&<>"']/g, c =>
    ({ "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" }[c]));
  const say = (value, kind = "info") => {
    message.textContent = value;
    message.dataset.error = kind === "error" ? "true" : "false";
    message.hidden = !value;
  };
  async function invoke(name, body) {
    const { data, error } = await client.functions.invoke(name, { body: { restaurant_id: restaurantId, ...body } });
    if (error) {
      let detail = error.message || "Edge Function request failed";
      try {
        const response = error.context;
        if (response && typeof response.clone === "function") {
          const payload = await response.clone().json();
          if (payload?.error) detail = String(payload.error);
          else if (payload?.message) detail = String(payload.message);
          if (payload?.database_error?.message) detail += ": " + payload.database_error.message;
          if (payload?.database_error?.code) detail += " (" + payload.database_error.code + ")";
        }
      } catch {}
      throw new Error(name + ": " + detail);
    }
    if (data?.error) throw new Error(name + ": " + data.error);
    return data || {};
  }
  function formatDate(value) {
    if (!value) return "—";
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? "—" : date.toLocaleString("en-IN");
  }
  async function loadInvitations() {
    invitationList.innerHTML = '<tr><td colspan="5">Loading invitations…</td></tr>';
    const data = await invoke("invite-staff", { action: "list" });
    const rows = data.invitations || [];
    invitationList.innerHTML = rows.length ? rows.map(row =>
      '<tr data-invitation-row="' + esc(row.id) + '">' +
      '<td>' + esc(row.email) + '</td><td>' + esc(row.role) + '</td><td>' + esc(row.status) + '</td>' +
      '<td>' + esc(formatDate(row.expires_at)) + '</td><td>' +
      (row.status === "pending" ? '<button type="button" data-delete-invitation="' + esc(row.id) + '" aria-label="Permanently delete invitation" title="Permanently delete invitation and history" style="padding:5px 10px;background:#a52828;color:white">X</button>' : row.status === "accepted" && row.accepted_by && currentRole === "owner" ? '<button type="button" data-remove-staff="' + esc(row.accepted_by) + '" aria-label="Remove registered staff member" title="Remove staff access from this restaurant" style="padding:5px 10px;background:#a52828;color:white">Remove</button>' : "—") +
      '</td></tr>').join("") : '<tr><td colspan="5">No staff invitations found.</td></tr>';
  }
  async function loadTerminals() {
    terminalList.innerHTML = '<tr><td colspan="8">Loading terminals…</td></tr>';
    const data = await invoke("manage-device-credential", { action: "list" });
    const rows = data.devices || [];
    terminalList.innerHTML = rows.length ? rows.map(device =>
      '<tr data-terminal-row="' + esc(device.id) + '">' +
      '<td>' + esc(device.display_name) + '</td><td>' + esc(device.app_role) + '</td>' +
      '<td>' + esc(device.platform) + '</td><td>' + esc(device.app_version || '—') + '</td>' +
      '<td>' + esc(device.status === 'active' && device.last_seen_at && Date.now() - new Date(device.last_seen_at).getTime() <= 5 * 60 * 1000 ? 'Online' : device.status === 'active' ? 'Offline' : device.status) + '</td>' +
      '<td>' + esc(device.status) + '</td><td>' + esc(formatDate(device.last_seen_at)) + '</td><td>' +
      (device.status === "active" ? '<button type="button" data-rotate="'+esc(device.id)+'">Rotate credential</button>' : "") +
      (device.status !== "revoked" ? '<button type="button" data-delete-terminal="' + esc(device.id) + '" aria-label="Permanently delete terminal" title="Permanently delete terminal and history" style="padding:5px 10px;background:#a52828;color:white">−</button>' : "—") +
      '</td></tr>').join("") : '<tr><td colspan="8">No registered terminals found.</td></tr>';
  }
  async function loadEnterpriseHealth() {
    const target = section.querySelector("[data-enterprise-health]");
    if (!target || !restaurantId) return;
    target.textContent = "Loading device and sync health…";
    const { data, error } = await client.rpc("get_enterprise_health_snapshot", {
      p_restaurant_id: restaurantId
    });
    if (error) throw error;
    const summary = data?.device_summary || {};
    const sync = data?.sync || {};
    const number = value => Number.isFinite(Number(value)) ? Number(value) : 0;
    target.innerHTML =
      '<div class="grid" style="grid-template-columns:repeat(auto-fit,minmax(135px,1fr));gap:10px">' +
      '<div class="tile"><strong>' + number(summary.total) + '</strong><br><span>Registered devices</span></div>' +
      '<div class="tile"><strong>' + number(summary.online) + '</strong><br><span>Online devices</span></div>' +
      '<div class="tile"><strong>' + number(summary.offline) + '</strong><br><span>Offline devices</span></div>' +
      '<div class="tile"><strong>' + number(sync.failed) + '</strong><br><span>Failed sync batches</span></div>' +
      '<div class="tile"><strong>' + number(data.open_conflicts) + '</strong><br><span>Open conflicts</span></div>' +
      '<div class="tile"><strong>' + number(data.audit_events_last_24h) + '</strong><br><span>Audit events (24h)</span></div>' +
      '</div><p class="muted">Sync received: ' + esc(formatDate(sync.last_received_at)) +
      ' · Last processed: ' + esc(formatDate(sync.last_processed_at)) + '</p>';
  }
  async function refresh() {
    if (!client || !restaurantId || busy) return;
    busy = true;
    say("");
    try {
      const results = await Promise.allSettled([loadInvitations(), loadTerminals(), loadEnterpriseHealth()]);
      const failures = results.filter(result => result.status === "rejected");
      if (failures.length) say("Some lists could not load: " + failures.map(result => result.reason?.message || "Unknown error").join(" | "), "error");
    } finally { busy = false; }
  }
  async function initialize() {
    if (!client) { say("Account services are not configured.", "error"); return; }
    const { data, error } = await client.auth.getSession();
    if (error || !data.session) { say("Please sign in again to manage staff and terminals.", "error"); return; }
    const membership = await client.from("restaurant_memberships")
      .select("restaurant_id,role").eq("user_id", data.session.user.id).eq("status", "active")
      .eq("restaurant_id",root.dataset.restaurantId).in("role", ["owner", "manager"]).maybeSingle();
    if (membership.error || !membership.data) {
      say("Only an active restaurant owner or manager can manage staff invitations and POS terminals.", "error");
      return;
    }
    restaurantId = membership.data.restaurant_id;
    currentRole = membership.data.role;
    await refresh();
  }
  $('[data-more-invite-form]').addEventListener("submit", async event => {
    event.preventDefault();
    if (!restaurantId) return say("Restaurant access is not ready. Refresh the page.", "error");
    const form = event.currentTarget;
    const button = form.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const values = Object.fromEntries(new FormData(form).entries());
      await invoke("invite-staff", { email: values.email.trim().toLowerCase(), role: values.role, permissions: {} });
      form.reset();
      say("Invitation sent successfully.", "success");
      await loadInvitations();
    } catch (error) { say("Invitation failed: " + (error.message || "Unknown error"), "error"); }
    finally { button.disabled = false; }
  });
  invitationList.addEventListener("click", async event => {
    const removeButton = event.target.closest("[data-remove-staff]");
    if (removeButton && restaurantId) {
      const row = removeButton.closest("tr");
      const email = row?.cells[0]?.textContent || "this staff member";
      if (!window.confirm("Remove " + email + " from this restaurant? Their access will be revoked immediately. Their Google/Funtastik login and historical orders, attendance and payroll records will remain. This cannot be undone.")) return;
      removeButton.disabled = true;
      try {
        const { error } = await client.rpc("delete_restaurant_staff_membership", {
          p_restaurant_id: restaurantId,
          p_user_id: removeButton.dataset.removeStaff
        });
        if (error) throw error;
        say("Staff access removed. Their login and historical records were retained.", "success");
        await loadInvitations();
      } catch (error) {
        say("Could not remove staff member: " + (error.message || "Unknown error"), "error");
        removeButton.disabled = false;
      }
      return;
    }
    const button = event.target.closest("[data-delete-invitation]");
    if (!button || !restaurantId) return;
    const row = button.closest("tr");
    const email = row?.cells[0]?.textContent || "this invitation";
    if (!window.confirm("PERMANENTLY DELETE the pending invitation for " + email + "? Its invitation record and related audit history will be deleted. This cannot be undone.")) return;
    button.disabled = true;
    try {
      await invoke("invite-staff", { action: "delete", invitation_id: button.dataset.deleteInvitation });
      say("Invitation and its history permanently deleted.", "success");
      await loadInvitations();
    } catch (error) { say("Could not permanently delete invitation: " + (error.message || "Unknown error"), "error"); button.disabled = false; }
  });
  terminalList.addEventListener("click", async event => {
    const rotate=event.target.closest("button[data-rotate]");
    if(rotate && restaurantId && confirm("Invalidate this terminal credential now? The replacement is shown once.")){
      rotate.disabled=true;
      try {
        const result=await invoke("manage-device-credential",{action:"rotate",device_id:rotate.dataset.rotate});
        if(!result.token)throw Error("No credential returned");
        const dialog=document.createElement("dialog");
        const output=document.createElement("textarea");
        output.readOnly=true;output.value=result.token;
        const close=document.createElement("button");
        close.textContent="Done";close.onclick=()=>dialog.close();
        dialog.append("Transfer this credential securely. It disappears in 60 seconds.",output,close);
        dialog.onclose=()=>{output.value="";dialog.remove();};
        document.body.append(dialog);dialog.showModal();
        setTimeout(()=>dialog.close(),60000);
      }catch(e){say(e.message,"error");}finally{rotate.disabled=false;}
      return;
    }
    const button = event.target.closest("[data-delete-terminal]");
    if (!button || !restaurantId) return;
    const row = button.closest("tr");
    const name = row?.cells[0]?.textContent || "this terminal";
    if (!window.confirm("PERMANENTLY DELETE " + name + "? The terminal, cloud credentials, sync receipts, audit records and related device history will be deleted. This cannot be undone.")) return;
    button.disabled = true;
    try {
      await invoke("manage-device-credential", { action: "delete", device_id: button.dataset.deleteTerminal });
      say("Terminal and its associated history permanently deleted.", "success");
      await loadTerminals();
    } catch (error) { say("Could not permanently delete terminal: " + (error.message || "Unknown error"), "error"); button.disabled = false; }
  });
  $('[data-more-device-refresh]').addEventListener("click", refresh);
  const start=()=>{if(root.dataset.restaurantId)initialize().catch(error=>say(error.message,"error"));};
  document.addEventListener("funtastik:workspace-ready",start);
  start();
})();
