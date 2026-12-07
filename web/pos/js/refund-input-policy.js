export function parseRefundAmount(value,remainingPaise){
 if(typeof value!=="string"||!/^\d{1,8}(?:\.\d{1,2})?$/.test(value.trim()))return {valid:false,error:"Enter a refund amount with up to two decimal places."};
 const [whole,fraction=""]=value.trim().split(".");
 const amountPaise=Number(whole)*100+Number((fraction+"00").slice(0,2));
 if(!Number.isSafeInteger(remainingPaise)||remainingPaise<0)return {valid:false,error:"The remaining refundable balance is unavailable."};
 if(!Number.isSafeInteger(amountPaise)||amountPaise<1)return {valid:false,error:"Refund amount must be greater than ₹0.00."};
 if(amountPaise>remainingPaise)return {valid:false,error:"Refund amount exceeds the remaining refundable balance of ₹"+(remainingPaise/100).toFixed(2)+"."};
 return {valid:true,amountPaise};
}
export function normalizeRefundReason(value){
 if(typeof value!=="string")return {valid:false,error:"Refund reason is required."};
 const reason=value.trim();
 if(!reason)return {valid:false,error:"Refund reason is required."};
 if(reason.length>500)return {valid:false,error:"Refund reason must be 500 characters or fewer."};
 return {valid:true,reason};
}
