const STATUS_LABELS = Object.freeze({
  available: "Available",
  reserved: "Reserved",
  occupied: "Occupied",
  cleaning: "Cleaning",
  maintenance: "Maintenance",
  checkout_pending: "Checkout pending",
});
const UUID = /^[0-9a-f]{8}-[0-9a-f]{3}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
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
const input = (type, value = "") => {
  const node = document.createElement("input");
  node.type = type;
  node.value = value;
  return node;
};
const money = (paise) => "₹" + (Number(paise || 0) / 100).toFixed(2);

export async function mountHospitalityRoomsEntry({ client, restaurant }) {
  if (!client || !UUID.test(String(restaurant?.id || ""))) {
    throw new Error("Room Management requires an authenticated restaurant.");
  }
  if (!["owner", "manager"].includes(restaurant.role)) return () => {};
  const master = document.querySelector("#masterWorkspace");
  const grid = master?.querySelector(".workspace-grid");
  if (!grid) throw new Error("Master POS workspace is unavailable.");

  const tileCard = make("div", undefined, "workspace");
  const tile = make("button", "Open Room Management", "secondary");
  tile.type = "button";
  tile.style.width = "100%";
  tile.style.textAlign = "left";
  tileCard.append(make("strong", "Hospitality · Rooms"), make("span", "Room inventory, floor layout and housekeeping status"), tile);
  grid.append(tileCard);

  const section = make("section");
  section.id = "hospitalityRoomsWorkspace";
  section.className = "card hidden";
  const header = make("div", undefined, "row between");
  const heading = make("div");
  heading.append(make("div", "HOSPITALITY MANAGEMENT", "eyebrow"), make("h1", restaurant.name + " · Room Management"), make("p", "Create rooms, configure capacity and tariffs, and maintain live room status."));
  const back = make("button", "Back to Master POS", "secondary");
  back.type = "button";
  header.append(heading, back);
  section.append(header);
  const notice = make("div", "Loading room inventory…", "notice");
  notice.setAttribute("aria-live", "polite");
  section.append(notice);

  const toolbar = make("div", undefined, "row");
  const floorFilter = document.createElement("select");
  floorFilter.append(new Option("All floors", ""));
  const statusFilter = document.createElement("select");
  statusFilter.append(new Option("All statuses", ""));
  for (const [value, label] of Object.entries(STATUS_LABELS)) statusFilter.append(new Option(label, value));
  const search = input("search");
  search.placeholder = "Search room number or name";
  search.maxLength = 80;
  toolbar.append(field("Floor", floorFilter), field("Status", statusFilter), field("Search", search));
  const refresh = make("button", "Refresh", "secondary");
  refresh.type = "button";
  toolbar.append(refresh);
  section.append(toolbar);

  const formCard = make("div", undefined, "workspace");
  formCard.append(make("h2", "Add a room"));
  const form = document.createElement("form");
  const roomNumber = input("text"); roomNumber.required = true; roomNumber.maxLength = 20; roomNumber.autocomplete = "off";
  const roomName = input("text"); roomName.maxLength = 80; roomName.placeholder = "Optional room label";
  const floor = input("number", "0"); floor.min = "-5"; floor.max = "250"; floor.step = "1"; floor.required = true;
  const capacity = input("number", "2"); capacity.min = "1"; capacity.max = "50"; capacity.step = "1"; capacity.required = true;
  const tariff = input("number", "0"); tariff.min = "0"; tariff.step = "0.01"; tariff.required = true;
  const tariffBasis = document.createElement("select");
  for (const [value, label] of [["per_night", "Per night"], ["per_day", "Per day"], ["per_hour", "Per hour"]]) tariffBasis.append(new Option(label, value));
  const amenities = input("text"); amenities.maxLength = 500; amenities.placeholder = "Wi-Fi, AC, TV (comma separated)";
  const submit = make("button", "Save room");
  submit.type = "submit";
  const cancelEdit = make("button", "Cancel edit", "secondary");
  cancelEdit.type = "button";
  cancelEdit.classList.add("hidden");
  form.append(
    field("Room number", roomNumber), field("Room name", roomName), field("Floor number", floor),
    field("Guest capacity", capacity), field("Tariff (₹)", tariff), field("Tariff basis", tariffBasis),
    field("Facilities / amenities", amenities), submit, cancelEdit
  );
  formCard.append(form);
  section.append(formCard);

  const gridTitle = make("div", undefined, "row between");
  gridTitle.append(make("h2", "Room inventory"), make("span", "", "muted"));
  const roomGrid = make("div");
  roomGrid.style.display = "grid";
  roomGrid.style.gridTemplateColumns = "repeat(auto-fill,minmax(210px,1fr))";
  roomGrid.style.gap = "12px";
  section.append(gridTitle, roomGrid);
  master.after(section);

  const state = { rooms: [], editingId: null, disposed: false, loading: false };
  const setNotice = (text, kind = "notice") => { notice.className = kind; notice.textContent = text; };
  const invoke = async (action, values = {}) => {
    const { data, error } = await client.functions.invoke("hospitality-room-management", {
      body: { restaurant_id: restaurant.id, action, ...values },
    });
    if (error) {
      let code = "";
      try { code = (await error.context?.json?.())?.error || ""; } catch { /* generic response */ }
      const messages = {
        room_number_already_exists: "That room number is already used in this restaurant.",
        room_has_active_assignment: "A reserved or occupied room cannot be deactivated.",
        room_must_be_available_before_delete: "Complete guest checkout, finish housekeeping, and set the room to Available before deleting it.",
        room_has_active_stay: "This room still has an active guest stay. Complete checkout before deleting it.",
        room_has_active_reservation: "This room has a pending, confirmed or checked-in reservation. Complete or cancel the reservation before deleting it.",
        invalid_room_status_transition: "That room status change is not allowed.",
        owner_or_manager_required: "Only an owner or manager can manage rooms.",
        hospitality_entitlement_inactive: "Hospitality Management is not active for this restaurant.",
      };
      throw new Error(messages[code] || error.message || "Room request failed.");
    }
    if (!data || data.error) throw new Error(data?.error || "Room service returned no data.");
    return data;
  };
  const resetForm = () => {
    state.editingId = null;
    form.reset();
    floor.value = "0"; capacity.value = "2"; tariff.value = "0"; tariffBasis.value = "per_night";
    submit.textContent = "Save room";
    cancelEdit.classList.add("hidden");
    formCard.querySelector("h2").textContent = "Add a room";
  };
  const startEdit = (room) => {
    state.editingId = room.id;
    roomNumber.value = room.room_number || "";
    roomName.value = room.room_name || "";
    floor.value = String(room.floor_number ?? 0);
    capacity.value = String(room.capacity ?? 2);
    tariff.value = (Number(room.tariff_paise || 0) / 100).toFixed(2);
    tariffBasis.value = room.tariff_basis || "per_night";
    amenities.value = Array.isArray(room.amenities) ? room.amenities.join(", ") : "";
    submit.textContent = "Save changes";
    cancelEdit.classList.remove("hidden");
    formCard.querySelector("h2").textContent = "Edit room " + room.room_number;
    formCard.scrollIntoView({ behavior: "smooth", block: "start" });
  };
  const render = () => {
    const floorValue = floorFilter.value;
    const statusValue = statusFilter.value;
    const term = search.value.trim().toLowerCase();
    const rooms = state.rooms.filter((room) =>
      (!floorValue || String(room.floor_number) === floorValue) &&
      (!statusValue || room.status === statusValue) &&
      (!term || (room.room_number + " " + (room.room_name || "")).toLowerCase().includes(term))
    );
    roomGrid.replaceChildren();
    gridTitle.lastChild.textContent = rooms.length + " of " + state.rooms.length + " rooms";
    if (!rooms.length) {
      roomGrid.append(make("div", state.rooms.length ? "No rooms match these filters." : "No rooms configured yet. Add your first room above.", "notice"));
      return;
    }
    for (const room of rooms) {
      const card = make("article", undefined, "workspace");
      card.style.borderLeft = "4px solid " + (room.status === "available" ? "#27845f" : room.status === "occupied" ? "#b45d36" : "#9b8b42");
      card.append(make("div", "Room " + room.room_number, "eyebrow"));
      card.append(make("h2", room.room_name || "Floor " + room.floor_number));
      card.append(make("div", STATUS_LABELS[room.status] || room.status, "tag"));
      card.append(make("p", room.capacity + " guests · " + money(room.tariff_paise) + " " + String(room.tariff_basis || "per_night").replaceAll("_", " ")));
      if (room.amenities?.length) card.append(make("div", room.amenities.join(" · "), "muted"));
      const actions = make("div", undefined, "row");
      const edit = make("button", "Edit", "secondary"); edit.type = "button"; edit.addEventListener("click", () => startEdit(room));
      const status = document.createElement("select");
      for (const [value, label] of Object.entries(STATUS_LABELS)) status.append(new Option(label, value));
      status.value = room.status;
      status.setAttribute("aria-label", "Status for room " + room.room_number);
      status.addEventListener("change", async () => {
        status.disabled = true;
        try { await invoke("set_status", { room_id: room.id, status: status.value }); setNotice("Room " + room.room_number + " status updated.", "success"); await load(); }
        catch (error) { setNotice(error.message, "error"); status.value = room.status; }
        finally { status.disabled = false; }
      });
      const canDelete = ["available", "maintenance"].includes(room.status);
      const remove = make("button", "Delete", "secondary");
      remove.type = "button";
      remove.disabled = !canDelete;
      remove.title = canDelete
        ? "Remove this room from active inventory. Historical records will be retained."
        : "Complete checkout, housekeeping and set the room to Available before deleting.";
      remove.addEventListener("click", async () => {
        if (!canDelete) {
          setNotice("Room " + room.room_number + " cannot be deleted while " + (STATUS_LABELS[room.status] || room.status) + ". Complete checkout, finish cleaning, and set it to Available first.", "error");
          return;
        }
        if (!window.confirm("Delete room " + room.room_number + " from active inventory? Historical reservations and guest records will be retained. This cannot be undone from this screen.")) return;
        remove.disabled = true;
        try {
          await invoke("deactivate", { room_id: room.id });
          if (state.editingId === room.id) resetForm();
          setNotice("Room " + room.room_number + " deleted from active inventory. Historical records are retained.", "success");
          await load();
        } catch (error) { setNotice(error.message, "error"); }
        finally { remove.disabled = false; }
      });
      actions.append(edit, status, remove);
      card.append(actions);
      roomGrid.append(card);
    }
  };
  const load = async () => {
    if (state.loading || state.disposed) return;
    state.loading = true;
    setNotice("Loading room inventory…");
    try {
      const result = await invoke("list");
      state.rooms = Array.isArray(result.rooms) ? result.rooms : [];
      const floors = [...new Set(state.rooms.map((room) => Number(room.floor_number)))].sort((a, b) => a - b);
      const previous = floorFilter.value;
      floorFilter.replaceChildren(new Option("All floors", ""));
      for (const value of floors) floorFilter.append(new Option(value < 0 ? "Basement " + Math.abs(value) : "Floor " + value, String(value)));
      floorFilter.value = floors.includes(Number(previous)) ? previous : "";
      render();
      setNotice("Room inventory is up to date.", "success");
    } catch (error) { setNotice(error.message || "Unable to load rooms.", "error"); }
    finally { state.loading = false; }
  };
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!form.reportValidity()) return;
    submit.disabled = true;
    try {
      const values = {
        room_number: roomNumber.value.trim(), room_name: roomName.value.trim(),
        floor_number: Number(floor.value), capacity: Number(capacity.value),
        tariff_paise: Math.round(Number(tariff.value) * 100), tariff_basis: tariffBasis.value,
        amenities: amenities.value.split(",").map((item) => item.trim()).filter(Boolean).slice(0, 40),
      };
      if (state.editingId) await invoke("update", { room_id: state.editingId, ...values });
      else await invoke("create", values);
      setNotice(state.editingId ? "Room details updated." : "Room created.", "success");
      resetForm();
      await load();
    } catch (error) { setNotice(error.message || "Unable to save room.", "error"); }
    finally { submit.disabled = false; }
  });
  cancelEdit.addEventListener("click", resetForm);
  refresh.addEventListener("click", load);
  floorFilter.addEventListener("change", render);
  statusFilter.addEventListener("change", render);
  search.addEventListener("input", render);
  tile.addEventListener("click", async () => { section.classList.remove("hidden"); master.classList.add("hidden"); await load(); });
  back.addEventListener("click", () => { section.classList.add("hidden"); master.classList.remove("hidden"); });
  await load();
  return () => {
    state.disposed = true;
    tileCard.remove();
    section.remove();
  };
}
