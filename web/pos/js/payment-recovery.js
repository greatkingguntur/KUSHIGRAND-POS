const isPlainObject=value=>Boolean(value)&&typeof value==="object"&&!Array.isArray(value);
const MAX_PENDING_AGE_MS=24*60*60*1000;
const MAX_CLOCK_SKEW_MS=5*60*1000;
export function savePendingCheckout(storage,key,pending){
 if(!storage||typeof storage.setItem!=="function"||!isPlainObject(pending))throw new Error("Pending payment storage is unavailable.");
 const validId=value=>typeof value==="string"&&value.length>0&&value.length<=128;
 if(!validId(pending.restaurantId)||!validId(pending.orderId)||typeof pending.checkoutKey!=="string"||!/^[A-Za-z0-9:_-]{16,128}$/.test(pending.checkoutKey)||
  !Number.isSafeInteger(pending.onlineAmount)||pending.onlineAmount<100||
  !Array.isArray(pending.payments)||pending.payments.length<1||pending.payments.length>10||
  !Number.isSafeInteger(pending.discountPaise)||pending.discountPaise<0||
  !["none","cgst_sgst","igst"].includes(pending.taxMode)||!Number.isFinite(pending.taxRate)||pending.taxRate<0||pending.taxRate>100||
  pending.taxMode==="none"&&pending.taxRate!==0||
  pending.createdAt!==undefined&&!Number.isSafeInteger(pending.createdAt))throw new Error("Pending checkout details are invalid.");
 const amounts=pending.payments.map(payment=>payment?.amount_paise);
 if(!pending.payments.every(payment=>payment&&["cash","upi","card","other"].includes(payment.method)&&Number.isSafeInteger(payment.amount_paise)&&payment.amount_paise>0))throw new Error("Pending checkout payment rows are invalid.");
 const online=pending.payments.filter(payment=>["upi","card"].includes(payment.method));
 const totalPaise=amounts.reduce((sum,amount)=>sum+amount,0);
 if(!Number.isSafeInteger(totalPaise)||totalPaise<100||pending.totalPaise!==undefined&&pending.totalPaise!==totalPaise||
  online.length!==1||online[0].amount_paise!==pending.onlineAmount)throw new Error("Pending checkout payment totals are invalid.");
 const createdAt=pending.createdAt??Date.now();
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
  !Number.isFinite(value.taxRate)||value.taxRate<0||value.taxRate>100||
  value.taxMode==="none"&&value.taxRate!==0){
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
