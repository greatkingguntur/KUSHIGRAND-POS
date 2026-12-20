import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { allocateGstPaise,calculateOutstandingPaise,calculateTaxPaise,reconcileDoubleEntry,roundRatioHalfUp } from "../js/financial-certification.js";
const fixture=JSON.parse(await readFile(new URL("../../../../test/fixtures/financial-certification.json",import.meta.url)));
test("shared financial fixtures use integer paise and deterministic half-up rounding",()=>{for(const c of fixture.rounding){assert.equal(roundRatioHalfUp(c.numerator,c.denominator),c.expectedPaise,c.name);}});
test("shared GST fixtures cover inclusive/exclusive and CGST/SGST/IGST",()=>{for(const c of fixture.gst){assert.equal(calculateTaxPaise(c),c.taxPaise,c.name);assert.deepEqual(allocateGstPaise(c.taxPaise,c.supplyType),c.components,c.name);}});
test("shared payment fixtures reconcile partial payments and refunds",()=>{for(const c of fixture.settlement){assert.deepEqual(calculateOutstandingPaise(c.totalPaise,c.capturedPaise,c.refundedPaise),c.expected,c.name);}});
test("double-entry journal must balance exactly to the paise",()=>{assert.equal(reconcileDoubleEntry([{debitPaise:1250,creditPaise:0},{debitPaise:0,creditPaise:1250}]).valid,true);assert.equal(reconcileDoubleEntry([{debitPaise:1250,creditPaise:0},{debitPaise:0,creditPaise:1249}]).valid,false);});
