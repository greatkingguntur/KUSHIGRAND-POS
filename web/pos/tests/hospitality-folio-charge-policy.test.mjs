import test from "node:test";import assert from "node:assert/strict";
import {validateFolioCharge,folioBalance,validateAdditionalFolioCharge} from "../js/hospitality-folio-charge-policy.js";
test("folio charges normalize valid amounts and sources",()=>{assert.deepEqual(validateFolioCharge({description:"  Room tariff ",amountPaise:"125000",source:"room"}),{description:"Room tariff",amountPaise:125000,source:"room"});for(const x of [{description:"",amountPaise:1,source:"room"},{description:"Food",amountPaise:-1,source:"restaurant"},{description:"Food",amountPaise:1.5,source:"restaurant"},{description:"Food",amountPaise:1,source:"website_payment"}])assert.throws(()=>validateFolioCharge(x));});
test("folio balance sums charges and payments using integer paise",()=>{assert.equal(folioBalance([{amountPaise:10000},{amountPaise:2500}],[{amountPaise:5000}]),7500);assert.equal(folioBalance([],[]),0);assert.throws(()=>folioBalance([{amountPaise:Number.MAX_SAFE_INTEGER},{amountPaise:1}],[]));});
test("validates laundry and additional service charges",()=>{
 assert.deepEqual(validateAdditionalFolioCharge({type:"laundry",description:" Laundry ",quantity:2,unitAmountPaise:1250}),{type:"laundry",description:"Laundry",quantity:2,unitAmountPaise:1250,amountPaise:2500});
 assert.throws(()=>validateAdditionalFolioCharge({type:"room_tariff",description:"Room",quantity:1,unitAmountPaise:100}));
 assert.throws(()=>validateAdditionalFolioCharge({type:"other",description:"",quantity:1,unitAmountPaise:100}));
 assert.throws(()=>validateAdditionalFolioCharge({type:"other",description:"Service",quantity:0,unitAmountPaise:100}));
 assert.throws(()=>validateAdditionalFolioCharge({type:"other",description:"Service",quantity:1,unitAmountPaise:0}));
});
