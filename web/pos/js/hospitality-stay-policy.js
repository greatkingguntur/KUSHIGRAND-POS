export function validateStayTimes(a,b){const s=Date.parse(a),e=Date.parse(b);if(!Number.isFinite(s)||!Number.isFinite(e)||e<=s)throw new Error("Checkout must be later than check-in.");return {checkIn:new Date(s).toISOString(),checkOut:new Date(e).toISOString()};}export const canCheckIn=(r,m)=>["confirmed","pending"].includes(r)&&["available","reserved"].includes(m);export const canCheckOut=(s,r)=>s==="checked_in"&&r==="occupied";
export function validateActualCheckoutTime(actual, checkIn, expectedCheckOut) {
  const actualMs = Date.parse(actual), checkInMs = Date.parse(checkIn), expectedMs = Date.parse(expectedCheckOut);
  if (!Number.isFinite(actualMs) || !Number.isFinite(checkInMs) || !Number.isFinite(expectedMs) || actualMs < checkInMs) {
    throw new Error("Actual checkout must be a valid time at or after check-in.");
  }
  return {
    actualCheckout: new Date(actualMs).toISOString(),
    classification: actualMs < expectedMs ? "early" : actualMs > expectedMs ? "late" : "on_time",
  };
}
