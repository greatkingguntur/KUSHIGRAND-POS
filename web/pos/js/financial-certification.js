// Canonical integer-paise helpers for financial acceptance tests and browser workflows.
const MAX=Number.MAX_SAFE_INTEGER;
function integer(value){return Number.isSafeInteger(value)&&value>=0;}
export function roundRatioHalfUp(numerator,denominator){
 if(!Number.isSafeInteger(numerator)||numerator<0||!Number.isSafeInteger(denominator)||denominator<=0)return null;
 const q=Math.floor(numerator/denominator),r=numerator%denominator;
 return q+(r>=Math.ceil(denominator/2)?1:0);
}
export function calculateTaxPaise({basePaise,rateBasisPoints,taxInclusive=false}){
 if(!integer(basePaise)||!integer(rateBasisPoints)||rateBasisPoints>100000)return null;
 const denominator=taxInclusive?10000+rateBasisPoints:10000;
 return roundRatioHalfUp(basePaise*rateBasisPoints,denominator);
}
export function allocateGstPaise(taxPaise,supplyType){
 if(!integer(taxPaise)||!['intra_state','inter_state'].includes(supplyType))return null;
 if(supplyType==='inter_state')return {cgstPaise:0,sgstPaise:0,igstPaise:taxPaise};
 const cgstPaise=Math.floor(taxPaise/2);
 return {cgstPaise,sgstPaise:taxPaise-cgstPaise,igstPaise:0};
}
export function calculateOutstandingPaise(totalPaise,capturedPaise,refundedPaise=0){
 if(!integer(totalPaise)||!integer(capturedPaise)||!integer(refundedPaise)||refundedPaise>capturedPaise)return null;
 const netCaptured=capturedPaise-refundedPaise;
 return {netCapturedPaise:netCaptured,outstandingPaise:Math.max(0,totalPaise-netCaptured),overpaidPaise:Math.max(0,netCaptured-totalPaise)};
}
export function reconcileDoubleEntry(lines){
 if(!Array.isArray(lines)||lines.length<2)return {valid:false,debitsPaise:0,creditsPaise:0};
 let debitsPaise=0,creditsPaise=0;
 for(const line of lines){if(!line||!integer(line.debitPaise)||!integer(line.creditPaise)||((line.debitPaise===0)===(line.creditPaise===0)))return {valid:false,debitsPaise,creditsPaise};debitsPaise+=line.debitPaise;creditsPaise+=line.creditPaise;}
 return {valid:Number.isSafeInteger(debitsPaise)&&Number.isSafeInteger(creditsPaise)&&debitsPaise===creditsPaise,debitsPaise,creditsPaise};
}
