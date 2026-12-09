import { normalizeGuestNotes } from "./hospitality-guest-notes-policy.js";
import { normalizeGuestStayHistory } from "./hospitality-guest-history-policy.js";

const make = (tag, text, className) => {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
};
const field = (label, control) => {
  const wrapper = make("label", undefined, "field");
  wrapper.append(make("span", label), control);
  return wrapper;
};
const control = (type, value = "") => {
  const node = document.createElement("input");
  node.type = type;
  node.value = value;
  return node;
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export async function mountHospitalityGuestsEntry({ client, restaurant }) {
  if (!client || !UUID.test(String(restaurant?.id || ""))) {
    throw new Error("Guest Management requires an authenticated restaurant.");
  }
  if (!["owner", "manager"].includes(restaurant.role)) return () => {};
  const master = document.querySelector("#masterWorkspace");
  const grid = master?.querySelector(".workspace-grid");
  if (!grid) throw new Error("Master POS workspace is unavailable.");

  const tileCard = make("div", undefined, "workspace");
  const tile = make("button", "Open Guest Management", "secondary");
  tile.type = "button";
  tile.style.width = "100%";
  tile.style.textAlign = "left";
  tileCard.append(make("strong", "Hospitality · Guests"), make("span", "Guest profiles and contact details"), tile);
  grid.append(tileCard);

  const section = make("section");
  section.id = "hospitalityGuestsWorkspace";
  section.className = "card hidden";
  const header = make("div", undefined, "row between");
  const title = make("div");
  title.append(make("div", "HOSPITALITY MANAGEMENT", "eyebrow"), make("h1", restaurant.name + " · Guest Management"), make("p", "Maintain guest contact profiles for reservations and future stays."));
  const back = make("button", "Back to Master POS", "secondary");
  back.type = "button";
  header.append(title, back);
  section.append(header);
  const notice = make("div", "Loading guest profiles…", "notice");
  notice.setAttribute("aria-live", "polite");
  section.append(notice);

  const toolbar = make("div", undefined, "row");
  const search = control("search");
  search.placeholder = "Search name, mobile or email";
  search.maxLength = 100;
  const refresh = make("button", "Refresh", "secondary");
  refresh.type = "button";
  toolbar.append(field("Find a guest", search), refresh);
  section.append(toolbar);

  const formCard = make("div", undefined, "workspace");
  formCard.append(make("h2", "Add a guest"));
  const form = document.createElement("form");
  const name = control("text"); name.required = true; name.maxLength = 160; name.autocomplete = "name";
  const mobile = control("tel"); mobile.maxLength = 25; mobile.autocomplete = "tel"; mobile.placeholder = "+91…";
  const email = control("email"); email.maxLength = 254; email.autocomplete = "email";
  const address = document.createElement("textarea"); address.maxLength = 1000; address.rows = 2; address.placeholder = "Guest address (optional)";
  const notes = document.createElement("textarea"); notes.maxLength = 1000; notes.rows = 2; notes.placeholder = "Preferences or important guest notes (optional)";
  const submit = make("button", "Create guest profile"); submit.type = "submit";
  const cancel = make("button", "Cancel edit", "secondary"); cancel.type = "button"; cancel.classList.add("hidden");
  form.append(field("Full name", name), field("Mobile number", mobile), field("Email", email), field("Address", address), field("Guest notes", notes), submit, cancel);
  formCard.append(form);
  section.append(formCard);

  const listTitle = make("div", undefined, "row between");
  listTitle.append(make("h2", "Guest directory"), make("span", "", "muted"));
  const list = make("div");
  section.append(listTitle, list);
  master.after(section);

  const state = { guests: [], editingId: null, loading: false, disposed: false };
  const setNotice = (text, kind = "notice") => { notice.className = kind; notice.textContent = text; };
  const invoke = async (action, values = {}) => {
    const { data, error } = await client.functions.invoke("hospitality-guest-management", {
      body: { restaurant_id: restaurant.id, action, ...values },
    });
    if (error) {
      let code = "";
      try { code = (await error.context?.json?.())?.error || ""; } catch { /* generic response */ }
      const messages = {
        owner_or_manager_required: "Only an owner or manager can manage guest profiles.",
        hospitality_entitlement_inactive: "Hospitality Management is not active for this restaurant.",
        invalid_guest_fields: "Check the guest name, mobile number, email and address.",
        guest_not_found: "This guest profile is no longer available. Refresh the list.",
      };
      throw new Error(messages[code] || error.message || "Guest request failed.");
    }
    if (!data || data.error) throw new Error(data?.error || "Guest service returned no data.");
    return data;
  };
  const reset = () => {
    state.editingId = null;
    form.reset();
    submit.textContent = "Create guest profile";
    cancel.classList.add("hidden");
    formCard.querySelector("h2").textContent = "Add a guest";
  };
  const render = () => {
    list.replaceChildren();
    const term = search.value.trim().toLowerCase();
    const guests = state.guests.filter((guest) =>
      !term || [guest.full_name, guest.mobile_number, guest.email].some((value) => String(value || "").toLowerCase().includes(term))
    );
    listTitle.lastChild.textContent = guests.length + " of " + state.guests.length + " guests";
    if (!guests.length) {
      list.append(make("div", state.guests.length ? "No guests match your search." : "No guest profiles yet. Add your first guest above.", "notice"));
      return;
    }
    for (const guest of guests) {
      const card = make("article", undefined, "restaurant");
      const details = make("div");
      details.append(make("strong", guest.full_name));
      if (guest.mobile_number) details.append(make("div", guest.mobile_number, "muted"));
      if (guest.email) details.append(make("div", guest.email, "muted"));
      if (guest.address) details.append(make("div", guest.address, "muted"));
      if (guest.notes) details.append(make("div", "Notes: " + guest.notes, "muted"));
      const actions = make("div", undefined, "row");
      const edit = make("button", "Edit", "secondary"); edit.type = "button";
      edit.addEventListener("click", () => {
        state.editingId = guest.id;
        name.value = guest.full_name || "";
        mobile.value = guest.mobile_number || "";
        email.value = guest.email || "";
        address.value = guest.address || "";
        notes.value = guest.notes || "";
        submit.textContent = "Save guest changes";
        cancel.classList.remove("hidden");
        formCard.querySelector("h2").textContent = "Edit guest profile";
        formCard.scrollIntoView({ behavior: "smooth", block: "start" });
      });
      const deactivate = make("button", "Deactivate", "secondary"); deactivate.type = "button";
      deactivate.addEventListener("click", async () => {
        if (!window.confirm("Deactivate guest profile for " + guest.full_name + "? Existing reservation history is retained.")) return;
        deactivate.disabled = true;
        try { await invoke("deactivate", { guest_id: guest.id }); setNotice("Guest profile deactivated. Historical records are retained.", "success"); await load(); }
        catch (error) { setNotice(error.message || "Unable to deactivate guest.", "error"); }
        finally { deactivate.disabled = false; }
      });
      const history = make("button", "Stay history", "secondary"); history.type = "button";
      const historyPanel = make("div"); historyPanel.className = "hidden";
      history.addEventListener("click", async () => {
        if (!historyPanel.classList.contains("hidden")) { historyPanel.classList.add("hidden"); return; }
        history.disabled = true; historyPanel.replaceChildren(make("div", "Loading stay history…", "muted")); historyPanel.classList.remove("hidden");
        try {
          const result = await invoke("stay_history", { guest_id: guest.id }); historyPanel.replaceChildren();
          const stays = normalizeGuestStayHistory(result.stays);
          if (!stays.length) historyPanel.append(make("div", "No completed or active stays found for this guest.", "muted"));
          for (const stay of stays) {
            const reservation = stay.reservation || {}, row = make("div", undefined, "restaurant");
            const checkedIn = new Date(stay.actual_check_in_at).toLocaleString();
            const checkedOut = stay.actual_check_out_at ? new Date(stay.actual_check_out_at).toLocaleString() : "Still checked in";
            row.append(make("strong", "Room " + (stay.room_number || "—") + " · " + (stay.status === "active" ? "Active stay" : "Checked out") + (stay.is_primary_guest ? " · Primary guest" : " · Additional guest")));
            row.append(make("div", "Booking " + (reservation.booking_reference || "—"), "muted"), make("div", "Check-in: " + checkedIn, "muted"), make("div", "Expected checkout: " + new Date(stay.expected_check_out_at).toLocaleString(), "muted"), make("div", "Actual checkout: " + checkedOut, "muted"));
            historyPanel.append(row);
          }
        } catch (error) { historyPanel.replaceChildren(make("div", error.message || "Unable to load guest stay history.", "error")); }
        finally { history.disabled = false; }
      });
      actions.append(edit, deactivate, history); card.append(details, actions, historyPanel); list.append(card);
    }
  };
  const load = async () => {
    if (state.loading || state.disposed) return;
    state.loading = true;
    setNotice("Loading guest profiles…");
    try {
      const result = await invoke("list", { search: search.value.trim() });
      state.guests = Array.isArray(result.guests) ? result.guests : [];
      render();
      setNotice("Guest directory is up to date.", "success");
    } catch (error) { setNotice(error.message || "Unable to load guest profiles.", "error"); }
    finally { state.loading = false; }
  };
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!form.reportValidity()) return;
    submit.disabled = true;
    try {
      const values = {
        full_name: name.value.trim(),
        mobile_number: mobile.value.trim() || null,
        email: email.value.trim() || null,
        address: address.value.trim() || null,
        notes: normalizeGuestNotes(notes.value),
      };
      if (state.editingId) await invoke("update", { guest_id: state.editingId, ...values });
      else await invoke("create", values);
      setNotice(state.editingId ? "Guest profile updated." : "Guest profile created.", "success");
      reset();
      await load();
    } catch (error) { setNotice(error.message || "Unable to save guest profile.", "error"); }
    finally { submit.disabled = false; }
  });
  cancel.addEventListener("click", reset);
  refresh.addEventListener("click", load);
  let searchTimer = null;
  search.addEventListener("input", () => {
    window.clearTimeout(searchTimer);
    searchTimer = window.setTimeout(load, 250);
  });
  tile.addEventListener("click", async () => { section.classList.remove("hidden"); master.classList.add("hidden"); await load(); });
  back.addEventListener("click", () => { section.classList.add("hidden"); master.classList.remove("hidden"); });
  await load();
  return () => {
    state.disposed = true;
    window.clearTimeout(searchTimer);
    tileCard.remove();
    section.remove();
  };
}
