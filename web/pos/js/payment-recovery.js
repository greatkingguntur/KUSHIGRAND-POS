const isPlainObject=value=>Boolean(value)&&typeof value==="object"&&!Array.isArray(value);
const MAX_PENDING_AGE_MS=24*60*60*1000;
const MAX_CLOCK_SKEW_MS=5*60*1000;
export function savePendingCheckout(storage,key,pending){
 if(!storage||typeof storage.setItem!=="function"||!isPlainObject(pending))throw new Error("Pending payment storage is unavailable.");
 const amounts=Array.isArray(pending.payments)?pending.payments.map(payment=>payment?.amount_paise):[];
 const totalPaise=amounts.reduce((sum,amount)=>sum+(Number.isSafeInteger(amount)&&amount>0?amount:NaN),0);
 if(!Number.isSafeInteger(totalPaise)||totalPaise<100||pending.totalPaise!==undefined&&pending.totalPaise!==totalPaise)throw new Error("Pending checkout payment totals are invalid.");
 const createdAt=Number.isSafeInteger(pending.createdAt)?pending.createdAt:Date.now();
 storage.setItem(key,JSON.stringify({...pending,totalPaise,createdAt}));
}
export function clearPendingCheckout(storage,key){try{storage?.removeItem?.(key);}catch{}}
export function readPendingCheckout(storage,key,restaurantId){
 let value;try{value=JSON.parse(storage?.getItem?.(key)||"null");}catch{clearPendingCheckout(storage,key);return null;}
 const now=Date.now();
 if(!isPlainObject(value)||!Number.isSafeInteger(value.createdAt)||value.createdAt>now+MAX_CLOCK_SKEW_MS||now-value.createdAt>MAX_PENDING_AGE_MS||value.restaurantId!==restaurantId||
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
 if(!Number.isSafeInteger(total)||total<100||!Number.isSafeInteger(value.totalPaise)||value.totalPaise!==total||online.length!==1||online[0].amount_paise!==value.onlineAmount||
  !value.payments.every(p=>p&&["cash","upi","card","other"].includes(p.method)&&Number.isSafeInteger(p.amount_paise)&&p.amount_paise>0)){
  clearPendingCheckout(storage,key);return null;
 }
 return value;
}
