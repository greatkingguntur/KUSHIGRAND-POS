export function calculateBillingTotal(items,discountPaise,taxMode,taxRate,serviceChargePaise=0){
 if(!Number.isSafeInteger(serviceChargePaise)||serviceChargePaise<0)return {valid:false,error:"Check the service charge."};
 if(!Array.isArray(items))return {valid:false,error:"Bill items are unavailable."};
 const billable=items.filter(item=>item&&item.status!=="cancelled");
 if(!billable.length)return {valid:false,error:"Order has no billable items or exceeds the checkout limit."};
 for(const item of billable){const quantity=Number(item.quantity),price=Number(item.unit_price_paise);if(!Number.isFinite(quantity)||quantity<=0||!Number.isSafeInteger(price)||price<0)return {valid:false,error:"Order contains an invalid item quantity or price."};}
 const subtotalPaise=billable.reduce((sum,item)=>sum+Math.round(Number(item.quantity)*Number(item.unit_price_paise)),0);
 if(!Number.isSafeInteger(subtotalPaise)||subtotalPaise<=0||subtotalPaise>100000000)return {valid:false,error:"Order has no billable items or exceeds the checkout limit."};
 if(!Number.isSafeInteger(discountPaise)||discountPaise<0||discountPaise>subtotalPaise)return {valid:false,error:"Check the discount amount."};
 if(!["none","cgst_sgst","igst"].includes(taxMode)||!Number.isFinite(taxRate)||taxRate<0||taxRate>100||(taxMode==="none"&&taxRate!==0))return {valid:false,error:"Check the GST mode and rate."};
 const taxablePaise=subtotalPaise-discountPaise;const taxPaise=taxMode==="none"?0:Math.round(taxablePaise*taxRate/100);const cgstPaise=taxMode==="cgst_sgst"?Math.floor(taxPaise/2):0;const sgstPaise=taxMode==="cgst_sgst"?taxPaise-cgstPaise:0;const igstPaise=taxMode==="igst"?taxPaise:0;const totalPaise=taxablePaise+taxPaise+serviceChargePaise;
 if(!Number.isSafeInteger(totalPaise))return {valid:false,error:"Bill total is outside the supported range."};
 return {valid:true,error:"",subtotalPaise,discountPaise,taxPaise,cgstPaise,sgstPaise,igstPaise,totalPaise};
}
