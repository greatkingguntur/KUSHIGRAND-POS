const METHODS=new Set(["cash","upi","card","bank_transfer"]);
export function buildSplitPayments(rows){
 if(!Array.isArray(rows)||rows.length<1||rows.length>4)throw new Error("Enter one to four payment methods.");
 const seen=new Set();
 return rows.map(row=>{
  const amount=Number(row.amountPaise);
  const method=String(row.method||"");
  const key=String(row.idempotencyKey||"");
  if(!Number.isSafeInteger(amount)||amount<=0)throw new Error("Each payment must be a positive whole-paise amount.");
  if(!METHODS.has(method))throw new Error("Choose cash, UPI, card or bank transfer.");
  if(!/^[0-9a-f-]{36}$/i.test(key)||seen.has(key))throw new Error("Each split payment needs a unique idempotency key.");
  seen.add(key);
  const reference=String(row.reference||"").trim();
  if(reference.length>120)throw new Error("Payment reference must be 120 characters or fewer.");
  return {amount_paise:amount,payment_method:method,idempotency_key:key,reference:reference||null};
 });
}
export function validateDiscount(amountPaise,reason){
 const amount=Number(amountPaise),note=String(reason||"").trim();
 if(!Number.isSafeInteger(amount)||amount<0)throw new Error("Discount must be a non-negative whole-paise amount.");
 if(amount>0&& (note.length<3||note.length>240))throw new Error("A discount reason of 3 to 240 characters is required.");
 return {amountPaise:amount,reason:amount?note:null};
}
export function calculateSettlement(totalPaise,paidPaise,payments){
 if(!Number.isSafeInteger(totalPaise)||totalPaise<0||!Number.isSafeInteger(paidPaise)||paidPaise<0||paidPaise>totalPaise)throw new Error("Invalid folio balance.");
 const amount=payments.reduce((sum,p)=>sum+p.amount_paise,0);
 if(!Number.isSafeInteger(amount)||amount>totalPaise-paidPaise)throw new Error("Split payments exceed the outstanding balance.");
 const paid=paidPaise+amount;
 return {paidPaise:paid,balancePaise:totalPaise-paid,settled:paid===totalPaise};
}
