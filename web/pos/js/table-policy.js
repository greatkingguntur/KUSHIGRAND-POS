const STATUSES=new Set(["available","occupied","reserved","inactive"]);
const hasControlCharacters=value=>/[\u0000-\u001f\u007f]/.test(value);
export function validateDiningTable(table){
 const name=String(table?.name??"").trim(),section=String(table?.section??"Main").trim()||"Main";
 const capacity=table?.capacity,status=table?.status??"available",sort=table?.sort_order??0;
 if(!name||name.length>80||hasControlCharacters(name))return "Table name must be between 1 and 80 characters without control characters.";
 if(section.length>80||hasControlCharacters(section))return "Table section must be 80 characters or fewer without control characters.";
 if(typeof capacity!=="number"||!Number.isInteger(capacity)||capacity<1||capacity>100)return "Table capacity must be a whole number between 1 and 100.";
 if(typeof status!=="string"||!STATUSES.has(status))return "Choose a valid table status.";
 if(!Number.isSafeInteger(sort)||sort<0||sort>1000000)return "Table sort order is invalid.";
 return "";
}
