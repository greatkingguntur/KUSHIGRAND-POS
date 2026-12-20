import test from "node:test";
import assert from "node:assert/strict";
import { calculateBillingTotal } from "../js/billing-calculation.js";
test("matches database aggregate rounding and excludes cancelled items",()=>{const result=calculateBillingTotal([{quantity:0.333,unit_price_paise:101,status:"pending"},{quantity:0.333,unit_price_paise:101,status:"pending"},{quantity:1,unit_price_paise:500,status:"cancelled"}],0,"none",0);assert.equal(result.valid,true);assert.equal(result.subtotalPaise,68);assert.equal(result.totalPaise,68);});
test("applies discount before GST",()=>{const result=calculateBillingTotal([{quantity:1,unit_price_paise:10000,status:"pending"}],1000,"igst",18);assert.deepEqual(result,{valid:true,error:"",subtotalPaise:10000,discountPaise:1000,taxPaise:1620,cgstPaise:0,sgstPaise:0,igstPaise:1620,totalPaise:10620});});
test("rejects nonzero GST rate when tax mode is none and invalid discounts",()=>{assert.equal(calculateBillingTotal([{quantity:1,unit_price_paise:1000}],0,"none",18).valid,false);assert.equal(calculateBillingTotal([{quantity:1,unit_price_paise:1000}],1001,"igst",5).valid,false);});

test("rejects invalid quantities and non-integer or negative item prices",()=>{
 assert.equal(calculateBillingTotal([{quantity:0,unit_price_paise:100}],0,"none",0).valid,false);
 assert.equal(calculateBillingTotal([{quantity:-1,unit_price_paise:100}],0,"none",0).valid,false);
 assert.equal(calculateBillingTotal([{quantity:Infinity,unit_price_paise:100}],0,"none",0).valid,false);
 assert.equal(calculateBillingTotal([{quantity:1.5,unit_price_paise:100}],0,"none",0).valid,true);
 assert.equal(calculateBillingTotal([{quantity:1,unit_price_paise:-1}],0,"none",0).valid,false);
 assert.equal(calculateBillingTotal([{quantity:1,unit_price_paise:100.5}],0,"none",0).valid,false);
});
test("ignores cancelled lines even if their snapshots are malformed",()=>{
 const result=calculateBillingTotal([{quantity:1,unit_price_paise:100,status:"pending"},{quantity:-1,unit_price_paise:-1,status:"cancelled"}],0,"none",0);
 assert.equal(result.valid,true);assert.equal(result.subtotalPaise,100);
});

test("splits CGST and SGST without losing an odd paise",()=>{const result=calculateBillingTotal([{quantity:1,unit_price_paise:101}],0,"cgst_sgst",5);assert.equal(result.valid,true);assert.equal(result.taxPaise,5);assert.equal(result.cgstPaise,2);assert.equal(result.sgstPaise,3);assert.equal(result.igstPaise,0);});
test("keeps IGST as one component and no components when tax is disabled",()=>{const igst=calculateBillingTotal([{quantity:1,unit_price_paise:1000}],0,"igst",18);assert.equal(igst.igstPaise,180);assert.equal(igst.cgstPaise,0);assert.equal(igst.sgstPaise,0);const none=calculateBillingTotal([{quantity:1,unit_price_paise:1000}],0,"none",0);assert.equal(none.taxPaise,0);assert.equal(none.cgstPaise,0);assert.equal(none.sgstPaise,0);assert.equal(none.igstPaise,0);});

test("service charge is added once after discount and GST",()=>{
 const items=[{quantity:1,unit_price_paise:10000}];
 assert.equal(calculateBillingTotal(items,1000,"igst",18,500).totalPaise,11120);
 assert.equal(calculateBillingTotal(items,0,"none",0,-1).valid,false);
});

test("rounds each billable line before aggregating, matching Android paise arithmetic",()=>{\n const result=calculateBillingTotal([{quantity:0.333,unit_price_paise:101},{quantity:0.333,unit_price_paise:101}],0,"none",0);\n assert.equal(result.valid,true);\n assert.equal(result.subtotalPaise,68);\n});\n