import test from "node:test";import assert from "node:assert/strict";
import {calculateHospitalityTax,formatInvoiceNumber,invoiceBalance} from "../js/hospitality-invoice-policy.js";
test("GST can be disabled without changing taxable amount",()=>assert.deepEqual(calculateHospitalityTax(10001,1800,"intra_state",false),{cgstPaise:0,sgstPaise:0,igstPaise:0,totalTaxPaise:0,totalPaise:10001}));
test("intra-state GST splits odd paise without losing a paisa",()=>assert.deepEqual(calculateHospitalityTax(10003,1800),{cgstPaise:900,sgstPaise:901,igstPaise:0,totalTaxPaise:1801,totalPaise:11804}));
test("inter-state GST is represented as IGST",()=>assert.deepEqual(calculateHospitalityTax(10000,500,"inter_state"),{cgstPaise:0,sgstPaise:0,igstPaise:500,totalTaxPaise:500,totalPaise:10500}));
test("invoice numbers are stable and sequence-ready",()=>assert.equal(formatInvoiceNumber("HOTEL",2026,7),"HOTEL-2026-000007"));
test("invoice balances reject overpayments",()=>{assert.equal(invoiceBalance(10000,2500),7500);assert.throws(()=>invoiceBalance(10000,10001));});
