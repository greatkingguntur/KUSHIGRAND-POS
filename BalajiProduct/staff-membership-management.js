(function () {
  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const client = config.url && config.anonKey && window.supabase?.createClient
    ? window.supabase.createClient(config.url, config.anonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
      }) : null;
  const select = document.querySelector("#restaurant_id");
  const root = document.querySelector("[data-staff-management]");
  const list = root?.querySelector("[data-staff-list]");
  const message = root?.querySelector("[data-staff-list-message]");
  if (!client || !select || !root || !list) return;
  let loading = false;
  const say = (value, kind = "info") => {
    message.textContent = value;
    message.dataset.kind = kind;
    message.hidden = !value;
  };
  const escapeHtml = value => String(value ?? "").replace(/[&<>"']/g, c =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  async function loadStaff() {
    if (loading || !select.value) return;
    loading = true;
    list.textContent = "Loading staff…";
    say("");
    try {
      const { data, error } = await client.rpc("list_restaurant_staff_memberships", {
        p_restaurant_id: select.value
      });
      if (error) throw error;
      const rows = data || [];
      if (!rows.length) {
        list.innerHTML = '<p class="hint">No staff memberships found for this restaurant.</p>';
        return;
      }
      list.innerHTML = rows.map(row => {
        const active = row.status === "active";
        const label = active ? "Active" : row.status === "suspended" ? "Deactivated" : escapeHtml(row.status);
        return '<article class="staff-member-row" style="display:flex;gap:12px;align-items:center;justify-content:space-between;flex-wrap:wrap;padding:12px 0;border-bottom:1px solid #d9dee8">' +
          '<div><strong>' + escapeHtml(row.email || row.user_id) + '</strong><div class="hint">' +
          escapeHtml(row.role) + ' · ' + label + '</div></div>' +
          '<div style="display:flex;gap:8px;flex-wrap:wrap">' +
          (active ? '<button type="button" data-action="role" data-user="'+escapeHtml(row.user_id)+'">Change role</button>' : '') +
          (active
            ? '<button type="button" data-action="deactivate" data-user="' + escapeHtml(row.user_id) + '">Deactivate</button>'
            : '<button type="button" data-action="reactivate" data-user="' + escapeHtml(row.user_id) + '">Reactivate</button>') +
          '<button type="button" data-action="delete" data-user="' + escapeHtml(row.user_id) + '" style="background:#a52828;color:white">Remove from Restaurant</button>' +
          '<button type="button" data-action="permanent-delete" data-user="' + escapeHtml(row.user_id) + '" style="background:#741b1b;color:white">Permanently Delete Login</button>' +
          '</div></article>';
      }).join("");
    } catch (error) {
      list.textContent = "Could not load staff: " + (error.message || "Unknown error");
    } finally {
      loading = false;
    }
  }
  list.addEventListener("click", async event => {
    const button = event.target.closest("button[data-action]");
    if (!button || button.disabled) return;
    const action = button.dataset.action;
    const userId = button.dataset.user;
    const row = button.closest(".staff-member-row");
    const email = row?.querySelector("strong")?.textContent || "this staff member";
    if(action==="role"){
      const role=window.prompt("Assign manager, cashier, server or kitchen. Custom grants will reset and device credentials will be revoked.");
      if(!role)return;
      if(!["manager","cashier","server","kitchen"].includes(role))return say("Invalid role","error");
      const {error}=await client.rpc("set_pos_staff_role",{p_restaurant_id:select.value,p_user_id:userId,p_role:role});
      if(error)return say(error.message,"error");
      await loadStaff();return;
    }
    const remove = action === "delete";
    const permanentDelete = action === "permanent-delete";
    const prompt = permanentDelete
      ? "PERMANENTLY DELETE the Funtastik login for " + email + "? This removes their Auth account everywhere, not just this restaurant. This is irreversible. Business, order, payment, payroll and audit history will be preserved where database relationships permit. The operation is blocked if they own a restaurant, belong to another restaurant, or have restrictive historical references."
      : remove
        ? "Remove " + email + " from this restaurant? Their Funtastik login and historical records will remain."
        : action === "deactivate"
          ? "Deactivate " + email + "? They will immediately lose access to this restaurant."
          : "Reactivate " + email + "? They will regain access according to their role.";
    if (!window.confirm(prompt)) return;
    button.disabled = true;
    try {
      if (permanentDelete) {
        const { data, error } = await client.functions.invoke("delete-staff-auth-user", {
          body: {
            restaurant_id: select.value,
            user_id: userId,
            confirmation: "DELETE_LOGIN_PERMANENTLY"
          }
        });
        if (error) throw error;
        if (data?.error) {
          const detail = Array.isArray(data.blockers)
            ? " Blocking records: " + data.blockers.map(item => item.table_name + "." + item.column_name + " (" + item.matching_rows + ")").join(", ")
            : "";
          throw new Error((data.message || data.error) + detail);
        }
      } else {
        const { error } = await client.rpc(
          remove ? "delete_restaurant_staff_membership" : "set_restaurant_staff_membership_status",
          remove
            ? { p_restaurant_id: select.value, p_user_id: userId }
            : { p_restaurant_id: select.value, p_user_id: userId, p_status: action === "deactivate" ? "suspended" : "active" }
        );
        if (error) throw error;
      }
      say(permanentDelete
        ? "Staff login permanently deleted. Restaurant access was removed and business history was preserved."
        : remove
          ? "Staff membership removed. Historical records and the user's login were retained."
          : action === "deactivate" ? "Staff access deactivated." : "Staff access reactivated.", "success");
      await loadStaff();
    } catch (error) {
      say(error.message || "Unable to update staff access.", "error");
      button.disabled = false;
    }
  });
  select.addEventListener("change", loadStaff);
  const observer = new MutationObserver(() => {
    if (select.options.length && select.value) loadStaff();
  });
  observer.observe(select, { childList: true });
  if (select.options.length && select.value) loadStaff();
})();
