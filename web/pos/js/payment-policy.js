const METHODS=new Set(["cash","upi","card","other"]);
export function analyzePaymentBreakdown(payments,expectedTotalPaise){
 if(!Array.isArray(payments)||payments.length<1||payments.length>10)return {valid:false,error:"Add between one and ten accepted payment methods.",onlinePayment:null,totalPaise:0};
 let totalPaise=0;
 for(const payment of payments){
  if(!payment||!METHODS.has(payment.method))return {valid:false,error:"Choose cash, UPI, card or other.",onlinePayment:null,totalPaise};
  if(!Number.isSafeInteger(payment.amount_paise)||payment.amount_paise<=0)return {valid:false,error:"Every accepted amount must be a positive whole number of paise.",onlinePayment:null,totalPaise};
  totalPaise+=payment.amount_paise;
 }
 if(!Number.isSafeInteger(totalPaise))return {valid:false,error:"Payment total is too large.",onlinePayment:null,totalPaise};
 if(expectedTotalPaise!==undefined&&totalPaise!==expectedTotalPaise)return {valid:false,error:"Accepted payment total must exactly match the bill total.",onlinePayment:null,totalPaise};
 return {valid:true,error:"",onlinePayment:null,totalPaise};
}
export function nextPaymentMethod(payments){
 return Array.isArray(payments)&&payments.every(payment=>payment?.method==="cash")?"upi":"cash";
}
export function requiresGatewayCheckout(){return false;}
