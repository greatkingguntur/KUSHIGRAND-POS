/// Integer-paise financial primitives shared by Flutter billing workflows.
int? roundRatioHalfUpPaise(int numerator,int denominator){
 if(numerator<0||denominator<=0)return null;
 return numerator~/denominator+((numerator%denominator)*2>=denominator?1:0);
}
int? calculateTaxPaise({required int basePaise,required int rateBasisPoints,required bool taxInclusive}){
 if(basePaise<0||rateBasisPoints<0||rateBasisPoints>100000)return null;
 return roundRatioHalfUpPaise(basePaise*rateBasisPoints,taxInclusive?10000+rateBasisPoints:10000);
}
({int cgstPaise,int sgstPaise,int igstPaise})? allocateGstPaise(int taxPaise,String supplyType){
 if(taxPaise<0)return null;
 if(supplyType=='inter_state')return (cgstPaise:0,sgstPaise:0,igstPaise:taxPaise);
 if(supplyType!='intra_state')return null;
 final cgst=taxPaise~/2;
 return (cgstPaise:cgst,sgstPaise:taxPaise-cgst,igstPaise:0);
}
({int netCapturedPaise,int outstandingPaise,int overpaidPaise})? calculateOutstandingPaise(int totalPaise,int capturedPaise,{int refundedPaise=0}){
 if(totalPaise<0||capturedPaise<0||refundedPaise<0||refundedPaise>capturedPaise)return null;
 final net=capturedPaise-refundedPaise;
 return (netCapturedPaise:net,outstandingPaise:(totalPaise-net).clamp(0,totalPaise),overpaidPaise:(net-totalPaise).clamp(0,net));
}
bool isBalancedJournalPaise({required int debitsPaise,required int creditsPaise})=>debitsPaise>0&&creditsPaise>0&&debitsPaise==creditsPaise;
