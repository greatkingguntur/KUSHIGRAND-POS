export function validateFolioCharge(x){const n=Number(x?.amountPaise);if(!String(x?.description??"").trim()||!Number.isSafeInteger(n)||n<0||!["room","room_service","restaurant","laundry","other"].includes(x.source))throw new Error("Invalid folio charge.");return {description:x.description.trim(),amountPaise:n,source:x.source};}export function folioBalance(a,b){const sum=x=>x.reduce((n,v)=>n+Number(v.amountPaise||0),0);const r=sum(a)-sum(b);if(!Number.isSafeInteger(r))throw new Error("Folio total exceeds safe range.");return r;}
export function validateAdditionalFolioCharge(x){
 const type=x?.type,description=String(x?.description??"").trim(),quantity=Number(x?.quantity),unitAmountPaise=Number(x?.unitAmountPaise);
 if(!["laundry","other"].includes(type)||!description||description.length>240||
  !Number.isFinite(quantity)||quantity<=0||quantity>10000||
  !Number.isSafeInteger(unitAmountPaise)||unitAmountPaise<=0||unitAmountPaise>100000000)
  throw new Error("Invalid additional folio charge.");
 const amountPaise=Math.round(quantity*unitAmountPaise);
 if(!Number.isSafeInteger(amountPaise)||amountPaise<=0||amountPaise>100000000)throw new Error("Folio charge exceeds the supported amount.");
 return {type,description,quantity,unitAmountPaise,amountPaise};
}
