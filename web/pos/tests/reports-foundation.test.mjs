import test from "node:test";
import assert from "node:assert/strict";
import * as core from "../../../BalajiProduct/reports-core.mjs";

test("default report range is local-date inclusive",()=>{
  assert.deepEqual(core.defaultRange(new Date(2026,11,10,12),30),{from:"2026-11-11",to:"2026-12-10"});
});
test("report range rejects reversed, invalid and overlong dates",()=>{
  assert.throws(()=>core.validateRange("2026-12-10","2026-12-01"),/on or after/);
  assert.throws(()=>core.validateRange("2026-02-30","2026-03-01"),/valid report/);
  assert.throws(()=>core.validateRange("2024-12-31","2026-01-01"),/366 days/);
});
test("daily summary totals paid orders and collected paise",()=>{
  assert.deepEqual(core.summarizeDaily([{paid_orders:2,collected_paise:12500},{paid_orders:3,collected_paise:7500}]),{days:2,orders:5,collectedPaise:20000});
});
test("paise formatting uses INR currency",()=>assert.equal(core.formatPaise(123456),"₹1,234.56"));
test("CSV escapes quotes and protects formula injection",()=>{
  assert.equal(core.csvCell("=1+1"),'"'+"'=1+1"+'"');
  assert.equal(core.csvCell("  +SUM(A1:A2)"),'"'+"'  +SUM(A1:A2)"+'"');
  assert.equal(core.csvCell('Guest "A"'),'"Guest ""A"""');
});
test("CSV export maps declared columns and uses CRLF rows",()=>{
  const expected='"Item","Paise"'+String.fromCharCode(13,10)+'"Coffee","500"';
  assert.equal(core.toCsv([{name:"Coffee",amount:500}],[{label:"Item",key:"name"},{label:"Paise",key:"amount"}]),expected);
});
test("items sort by gross sales descending without mutating source",()=>{
  const rows=[{item_name:"Tea",gross_sales_paise:100},{item_name:"Meal",gross_sales_paise:900}];
  assert.deepEqual(core.sortItems(rows).map(x=>x.item_name),["Meal","Tea"]);
  assert.equal(rows[0].item_name,"Tea");
});
