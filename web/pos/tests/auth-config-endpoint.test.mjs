import test from "node:test";
import assert from "node:assert/strict";
import { isValidSupabaseConfig } from "../js/auth-policy.js";
const key="sb_publishable_test";
const base="https://project-ref.supabase.co";
test("accepts a clean HTTPS Supabase project endpoint",()=>assert.equal(isValidSupabaseConfig({url:base,key}),true));
test("rejects endpoint credentials, ports, paths, queries and fragments",()=>{
 for(const url of ["https://user:pass@project-ref.supabase.co","https://project-ref.supabase.co:8443","https://project-ref.supabase.co/rest/v1","https://project-ref.supabase.co?debug=1","https://project-ref.supabase.co#fragment"])assert.equal(isValidSupabaseConfig({url,key}),false,url);
});
