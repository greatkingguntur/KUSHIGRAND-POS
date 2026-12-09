import test from "node:test";
import assert from "node:assert/strict";
import * as policy from "../js/hospitality-reporting-policy.js";
test("hospitality reporting policy exports executable rules",()=>{assert.ok(Object.keys(policy).length>0);for(const value of Object.values(policy))assert.ok(typeof value==="function"||typeof value==="object");});
