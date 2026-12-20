import { staffDeletionError, businessBlockers } from "./policy.ts";
Deno.test("permanent deletion excludes owners, unrelated and multi-restaurant accounts", () => {
  const member = {role:"server",restaurant_id:"A"};
  for (const rows of [[], [{...member,role:"owner"}], [{...member,restaurant_id:"B"}],
    [member,{...member,restaurant_id:"B"}]]) {
    if (!staffDeletionError(rows,"A")) throw Error("Expected deletion refusal");
  }
  if (staffDeletionError([member],"A")) throw Error("Single restaurant member");
});
Deno.test("retain business history and unexpected restrictive references", () => {
  const link={table_schema:"public",table_name:"restaurant_memberships",column_name:"user_id",matching_rows:1};
  const protectedRows=[{...link,matching_rows:2},{...link,table_name:"orders"},{...link,table_schema:"other"}];
  if (JSON.stringify(businessBlockers([link,...protectedRows]))!==JSON.stringify(protectedRows)) throw Error("Unexpected blockers");
});
