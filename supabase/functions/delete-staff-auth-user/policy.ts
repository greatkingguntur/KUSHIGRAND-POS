// This test is applied only after verifying the actor is an active owner.
export function staffDeletionError(rows: {role:string;restaurant_id:string}[], restaurant:string) {
  if (!rows.length) return "staff_membership_not_found";
  if (rows.some(row => row.role.toLowerCase() === "owner")) return "owner_accounts_cannot_be_deleted_from_staff_management";
  if (rows.length !== 1 || rows[0].restaurant_id !== restaurant)
    return "staff_has_other_restaurant_memberships_remove_those_first";
  return null;
}

// One explicitly selected membership is removed by this operation. Every
// other restrictive reference, including multiple memberships, blocks it.
export function businessBlockers(rows: unknown) {
  if (!Array.isArray(rows)) throw new Error("Invalid deletion preflight");
  return rows.filter(row => !(row.table_schema === "public" &&
    row.table_name === "restaurant_memberships" && row.column_name === "user_id" &&
    row.matching_rows === 1));
}
