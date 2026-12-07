import test from "node:test";
import assert from "node:assert/strict";
import { validateDiningTable } from "../js/table-policy.js";
test("accepts valid dining table data",()=>{assert.equal(validateDiningTable({name:"T1",section:"Main",capacity:4,status:"available"}),"");});
test("rejects invalid table name, section, capacity, status and sort order",()=>{for(const table of [{name:"",capacity:2},{name:"x".repeat(81),capacity:2},{name:"T1",section:"x".repeat(81),capacity:2},{name:"T1",capacity:0},{name:"T1",capacity:101},{name:"T1",capacity:"4"},{name:"T1",capacity:2,status:"free"},{name:"T1",capacity:2,sort_order:-1}])assert.notEqual(validateDiningTable(table),"");});
test("normalizes a blank section to the default and rejects control characters",()=>{assert.equal(validateDiningTable({name:"T1",section:"  ",capacity:2}),"");assert.notEqual(validateDiningTable({name:"T\n1",capacity:2}),"");assert.notEqual(validateDiningTable({name:"T1",section:"Main\u0000",capacity:2}),"");});
