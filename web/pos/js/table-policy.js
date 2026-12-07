const STATUSES=new Set(["available","occupied","reserved","inactive"]);
export function validateDiningTable(table){
 const name=String(table?.name||"").trim(),section=String(table?.section||"Main").trim();
 const capacity=Number(table?.capacity),status=table?.status??"available",sort=table?.sort_order??0;
 if(!name||name.length>80)return "Table name must be between 1 and 80 characters.";
 if(section.length>80)return "Table section must be 80 characters or fewer.";
 if(!Number.isInteger(capacity)||capacity<1||capacity>100)return "Table capacity must be between 1 and 100.";
 if(!STATUSES.has(status))return "Choose a valid table status.";
 if(!Number.isSafeInteger(sort)||sort<0||sort>1000000)return "Table sort order is invalid.";
 return "";
}
