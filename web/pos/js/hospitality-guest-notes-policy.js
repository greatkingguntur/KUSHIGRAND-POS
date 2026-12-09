export function normalizeGuestNotes(value) {
  if (value == null) return null;
  if (typeof value !== "string") throw new Error("Guest notes must be text.");
  const normalized = value.trim();
  if (normalized.length > 1000) throw new Error("Guest notes must be 1,000 characters or fewer.");
  return normalized || null;
}
