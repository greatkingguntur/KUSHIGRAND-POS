import test from "node:test";
import assert from "node:assert/strict";
import * as policy from "../js/hospitality-folio-charge-policy.js";
test("hospitality folio-charge policy exports executable rules",()=>{assert.ok(Object.keys(policy).length>0);for(const value of Object.values(policy))assert.ok(typeof value==="function"||typeof value==="object");});
