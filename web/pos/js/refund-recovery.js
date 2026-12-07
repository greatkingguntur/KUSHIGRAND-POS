const isPlainObject=value=>Boolean(value)&&typeof value==="object"&&!Array.isArray(value);
export function savePendingRefund(storage,key,pending){
 const paymentTransactionId=typeof pending?.paymentTransactionId==="string"?pending.paymentTransactionId.trim():"";
 const reason=typeof pending?.reason==="string"?pending.reason.trim():"";
 const idempotencyKey=pending?.idempotencyKey;
 if(!storage||typeof storage.setItem!=="function"||!isPlainObject(pending)||
  !paymentTransactionId||paymentTransactionId.length>128||
  typeof idempotencyKey!=="string"||!/^[A-Za-z0-9:_-]{16,128}$/.test(idempotencyKey)||
  !Number.isSafeInteger(pending.amountPaise)||pending.amountPaise<1||
  !reason||reason.length>500){
  throw new Error("Pending refund details are invalid.");
 }
 storage.setItem(key,JSON.stringify({...pending,paymentTransactionId,reason}));
}
export function clearPendingRefund(storage,key){try{storage?.removeItem?.(key);}catch{}}
export function readPendingRefund(storage,key,expectedPaymentTransactionId){
 let value;try{value=JSON.parse(storage?.getItem?.(key)||"null");}catch{clearPendingRefund(storage,key);return null;}
 if(!isPlainObject(value)||typeof expectedPaymentTransactionId!=="string"||value.paymentTransactionId!==expectedPaymentTransactionId||typeof value.paymentTransactionId!=="string"||
  typeof value.idempotencyKey!=="string"||
  !/^[A-Za-z0-9:_-]{16,128}$/.test(value.idempotencyKey)||
  !Number.isSafeInteger(value.amountPaise)||value.amountPaise<1||
  typeof value.reason!=="string"||!value.reason.trim()||value.reason.length>500){
  clearPendingRefund(storage,key);return null;
 }
 return value;
}
