const METHODS=new Set(["cash","upi","card","other"]);
export function analyzePaymentBreakdown(payments,expectedTotalPaise){
 if(!Array.isArray(payments)||payments.length<1||payments.length>10)return {valid:false,error:"Add between one and ten payment methods.",onlinePayment:null,totalPaise:0};
 let totalPaise=0;const online=[];
 for(const payment of payments){
  if(!payment||!METHODS.has(payment.method))return {valid:false,error:"Choose a supported payment method.",onlinePayment:null,totalPaise};
  if(!Number.isSafeInteger(payment.amount_paise)||payment.amount_paise<=0)return {valid:false,error:"Every payment amount must be a positive whole number of paise.",onlinePayment:null,totalPaise};
  totalPaise+=payment.amount_paise;
  if(payment.method==="upi"||payment.method==="card")online.push(payment);
 }
 if(!Number.isSafeInteger(totalPaise))return {valid:false,error:"Payment total is too large.",onlinePayment:null,totalPaise};
 if(online.length>1)return {valid:false,error:"Use only one online gateway method per checkout.",onlinePayment:null,totalPaise};
 if(online.length===1&&online[0].amount_paise<100)return {valid:false,error:"Razorpay online payment must be at least ₹1.00.",onlinePayment:null,totalPaise};
 if(expectedTotalPaise!==undefined&&totalPaise!==expectedTotalPaise)return {valid:false,error:"Payment total must exactly match the bill total.",onlinePayment:online[0]||null,totalPaise};
 return {valid:true,error:"",onlinePayment:online[0]||null,totalPaise};
}

export function nextPaymentMethod(payments){
 return Array.isArray(payments)&&payments.some(payment=>payment&&["upi","card"].includes(payment.method))?"cash":"upi";
}

export function requiresGatewayCheckout(payments){return Array.isArray(payments)&&payments.some(payment=>payment&&["upi","card"].includes(payment.method));}
