import test from "node:test";
import assert from "node:assert/strict";
import { isVerifiedSession, workspaceRolesForRole, isValidSupabaseConfig } from "../js/auth-policy.js";

test("only verified authenticated sessions can enter Web POS",()=>{
 assert.equal(isVerifiedSession(null),false);
 assert.equal(isVerifiedSession({user:{id:"u1"}}),false);
 assert.equal(isVerifiedSession({user:{id:"u1",email_confirmed_at:""}}),false);
 assert.equal(isVerifiedSession({user:{id:"u1",email_confirmed_at:"2026-12-07T00:00:00Z"}}),true);
});
test("workspace access policy follows restaurant roles",()=>{
 assert.deepEqual(workspaceRolesForRole("owner"),["master","billing","waiter","kitchen"]);
 assert.deepEqual(workspaceRolesForRole("manager"),["master","billing","waiter","kitchen"]);
 assert.deepEqual(workspaceRolesForRole("cashier"),["billing"]);
 assert.deepEqual(workspaceRolesForRole("server"),["waiter"]);
 assert.deepEqual(workspaceRolesForRole("kitchen"),["kitchen"]);
 assert.deepEqual(workspaceRolesForRole("unknown"),[]);
 const roles=workspaceRolesForRole("owner");roles.pop();
 assert.equal(workspaceRolesForRole("owner").length,4);
});
test("Supabase browser config requires HTTPS project host and public key",()=>{
 assert.equal(isValidSupabaseConfig({url:"https://fviuwzfjaajlcpmucoct.supabase.co",key:"sb_publishable_test"}),true);
 assert.equal(isValidSupabaseConfig({url:"http://fviuwzfjaajlcpmucoct.supabase.co",key:"anon"}),false);
 assert.equal(isValidSupabaseConfig({url:"https://evil.example",key:"anon"}),false);
 assert.equal(isValidSupabaseConfig({url:"https://fviuwzfjaajlcpmucoct.supabase.co",key:""}),false);
});

test("browser Supabase config rejects service-role and secret keys",()=>{
 const serviceRoleJwt="x."+Buffer.from(JSON.stringify({role:"service_role"})).toString("base64url")+".x";
 const anonJwt="x."+Buffer.from(JSON.stringify({role:"anon"})).toString("base64url")+".x";
 const url="https://fviuwzfjaajlcpmucoct.supabase.co";
 assert.equal(isValidSupabaseConfig({url,key:serviceRoleJwt}),false);
 assert.equal(isValidSupabaseConfig({url,key:"sb_secret_do_not_expose"}),false);
 assert.equal(isValidSupabaseConfig({url,key:anonJwt}),true);
 assert.equal(isValidSupabaseConfig({url,key:"sb_publishable_test"}),true);
});

test("legacy service roles normalize and unknown roles cannot open workspaces",()=>{
 assert.deepEqual(workspaceRolesForRole(" Waiter "),["waiter"]);
 assert.deepEqual(workspaceRolesForRole("__proto__"),[]);
 assert.deepEqual(workspaceRolesForRole("constructor"),[]);
});
