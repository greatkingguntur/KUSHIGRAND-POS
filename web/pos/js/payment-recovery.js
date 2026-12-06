const isPlainObject=value=>Boolean(value)&&typeof value==="object"&&!Array.isArray(value);
export function savePendingCheckout(storage,key,pending){
 if(!storage||typeof storage.setItem!=="function"||!isPlainObject(pending))throw new Error("Pending payment storage is unavailable.");
 storage.setItem(key,JSON.stringify(pending));
}
export function clearPendingCheckout(storage,key){try{storage?.removeItem?.(key);}catch{}}
export function readPendingCheckout(storage,key,restaurantId){
 let value;try{value=JSON.parse(storage?.getItem?.(key)||"null");}catch{clearPendingCheckout(storage,key);return null;}
 if(!isPlainObject(value)||value.restaurantId&&value.restaurantId!==restaurantId||
  typeof value.checkoutKey!=="string"||!/^[A-Za-z0-9:_-]{16,128}$/.test(value.checkoutKey)||
  typeof value.orderId!=="string"||!value.orderId||
  !Number.isSafeInteger(value.onlineAmount)||value.onlineAmount<100||
  !Array.isArray(value.payments)||value.payments.length<1||value.payments.length>10||
  !Number.isSafeInteger(value.discountPaise)||value.discountPaise<0||
  !["none","cgst_sgst","igst"].includes(value.taxMode)||
  !Number.isFinite(value.taxRate)||value.taxRate<0||value.taxRate>100){
  clearPendingCheckout(storage,key);return null;
 }
 const online=value.payments.filter(p=>p&&["upi","card"].includes(p.method));
 const total=value.payments.reduce((sum,p)=>sum+(Number.isSafeInteger(p?.amount_paise)&&p.amount_paise>0?p.amount_paise:NaN),0);
 if(!Number.isSafeInteger(total)||online.length!==1||online[0].amount_paise!==value.onlineAmount||
  !value.payments.every(p=>p&&["cash","upi","card","other"].includes(p.method)&&Number.isSafeInteger(p.amount_paise)&&p.amount_paise>0)){
  clearPendingCheckout(storage,key);return null;
 }
 return value;
}
