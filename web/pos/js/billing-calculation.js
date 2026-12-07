export function calculateBillingTotal(items,discountPaise,taxMode,taxRate){
 if(!Array.isArray(items))return {valid:false,error:"Bill items are unavailable."};
 const subtotalPaise=Math.round(items.filter(item=>item&&item.status!=="cancelled").reduce((sum,item)=>sum+Number(item.quantity)*Number(item.unit_price_paise),0));
 if(!Number.isSafeInteger(subtotalPaise)||subtotalPaise<=0||subtotalPaise>100000000)return {valid:false,error:"Order has no billable items or exceeds the checkout limit."};
 if(!Number.isSafeInteger(discountPaise)||discountPaise<0||discountPaise>subtotalPaise)return {valid:false,error:"Check the discount amount."};
 if(!["none","cgst_sgst","igst"].includes(taxMode)||!Number.isFinite(taxRate)||taxRate<0||taxRate>100||(taxMode==="none"&&taxRate!==0))return {valid:false,error:"Check the GST mode and rate."};
 const taxablePaise=subtotalPaise-discountPaise;const taxPaise=taxMode==="none"?0:Math.round(taxablePaise*taxRate/100);const totalPaise=taxablePaise+taxPaise;
 if(!Number.isSafeInteger(totalPaise))return {valid:false,error:"Bill total is outside the supported range."};
 return {valid:true,error:"",subtotalPaise,discountPaise,taxPaise,totalPaise};
}
