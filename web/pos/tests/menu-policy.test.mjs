import test from "node:test";
import assert from "node:assert/strict";
import { validateMenuCategory, validateMenuItem } from "../js/menu-policy.js";
test("validates trimmed category names and sort order",()=>{assert.equal(validateMenuCategory({name:"  Snacks  "}),"");assert.notEqual(validateMenuCategory({name:" "}),"");assert.notEqual(validateMenuCategory({name:"x".repeat(121)}),"");assert.notEqual(validateMenuCategory({name:"Snacks",sort_order:-1}),"");});
test("validates menu item text, integer paise price and metadata bounds",()=>{assert.equal(validateMenuItem({name:"Tea",price_paise:1500}),"");assert.notEqual(validateMenuItem({name:"",price_paise:100}),"");assert.notEqual(validateMenuItem({name:"Tea",price_paise:1.5}),"");assert.notEqual(validateMenuItem({name:"Tea",price_paise:2147483648}),"");assert.notEqual(validateMenuItem({name:"Tea",price_paise:100,description:"x".repeat(2001)}),"");});
