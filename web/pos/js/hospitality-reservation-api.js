const ACTIONS = new Set(["availability","list","create","update","cancel","check_in","check_out","extend_stay"]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function validateReservationPeriod(checkIn, checkOut) {
  const start = Date.parse(checkIn);
  const end = Date.parse(checkOut);
  if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) {
    throw new Error("Checkout must be later than check-in.");
  }
  return { check_in_at: new Date(start).toISOString(), check_out_at: new Date(end).toISOString() };
}

export function normalizeReservationPayload(payload) {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) throw new Error("Invalid reservation request.");
  const action = String(payload.action || "");
  if (!ACTIONS.has(action)) throw new Error("Unsupported reservation action.");
  if (!UUID.test(String(payload.restaurant_id || ""))) throw new Error("Select a valid restaurant.");
  if (["availability","create","update"].includes(action)) {
    if (!UUID.test(String(payload.room_id || ""))) throw new Error("Select a valid room.");
    Object.assign(payload, validateReservationPeriod(payload.check_in_at, payload.check_out_at));
  }
  if (action === "create") {
    if (!Array.isArray(payload.guest_ids) || payload.guest_ids.length < 1 || payload.guest_ids.length > 50 ||
        !payload.guest_ids.every((id) => UUID.test(id)) || !UUID.test(String(payload.primary_guest_id || "")) ||
        !payload.guest_ids.includes(payload.primary_guest_id)) {
      throw new Error("Choose at least one guest and a primary guest from that list.");
    }
    if (new Set(payload.guest_ids).size !== payload.guest_ids.length) throw new Error("A guest can only be added once.");
    const advance = payload.advance_amount_paise == null ? 0 : Number(payload.advance_amount_paise);
    if (!Number.isSafeInteger(advance) || advance < 0) throw new Error("Enter a valid advance amount.");
    if (advance > 0 && !["cash","upi","card"].includes(payload.advance_payment_mode)) {
      throw new Error("Choose cash, UPI or card for an advance payment collected at the venue.");
    }
  }
  if (["update","cancel","check_in"].includes(action) && !UUID.test(String(payload.reservation_id || ""))) {
    throw new Error("Select a valid reservation.");
  }
  if (["check_out","extend_stay"].includes(action) && !UUID.test(String(payload.stay_id || ""))) throw new Error("Select a valid active stay.");
  if (action === "extend_stay" && (typeof payload.expected_check_out_at !== "string" || !Number.isFinite(Date.parse(payload.expected_check_out_at)))) throw new Error("Enter a valid expected checkout time.");
  if (action === "check_in" && payload.actual_check_in_at != null && !Number.isFinite(Date.parse(payload.actual_check_in_at))) throw new Error("Enter a valid check-in time.");
  if (action === "check_out" && payload.actual_check_out_at != null && !Number.isFinite(Date.parse(payload.actual_check_out_at))) throw new Error("Enter a valid check-out time.");
  return { ...payload };
}

const MESSAGES = Object.freeze({
  authentication_required: "Sign in again to manage reservations.",
  hospitality_entitlement_inactive: "Hospitality Management is not active for this restaurant.",
  owner_or_manager_required: "Only an owner or manager can manage reservations.",
  room_already_reserved: "This room has already been booked for part of that time. Refresh availability and choose another room or time.",
  room_unavailable: "This room is not available for the selected period.",
  guest_not_found_or_inactive: "One or more selected guests are unavailable.",
  reservation_not_modifiable: "This reservation can no longer be modified.",
  reservation_not_cancellable: "This reservation can no longer be cancelled.",
  reservation_not_checkin_eligible: "Only a confirmed reservation can be checked in.",
  room_not_checkin_eligible: "The assigned room is not available for check-in.",
  room_capacity_exceeded: "The guest count exceeds this room capacity.",
  stay_already_checked_out: "This stay has already been checked out.",
  stay_not_found: "The guest stay could not be found. Refresh reservations and try again.",
  stay_not_active: "Only an active checked-in stay can be extended.",
  checkout_must_be_later: "The new checkout must be later than the current expected checkout.",
  room_unavailable_for_extension: "The room is already reserved during the requested extension. Choose an earlier checkout time.",
});

export async function callHospitalityReservations({ client, restaurantId, action, ...fields }) {
  if (!client || !restaurantId) throw new Error("An authenticated restaurant context is required.");
  const payload = normalizeReservationPayload({ restaurant_id: restaurantId, action, ...fields });
  const { data: { session }, error: sessionError } = await client.auth.getSession();
  if (sessionError) throw sessionError;
  if (!session?.access_token) throw new Error("Sign in again to manage reservations.");
  const { data, error } = await client.functions.invoke("hospitality-room-reservations", { body: payload });
  if (error) {
    const response = error.context;
    let code = "";
    try {
      if (response && typeof response.json === "function") code = (await response.json()).error || "";
    } catch { /* use the generic error below */ }
    throw new Error(MESSAGES[code] || error.message || "Reservation request failed.");
  }
  if (!data || typeof data !== "object") throw new Error("The reservation service returned an invalid response.");
  return data;
}
