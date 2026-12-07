import { test, expect } from "@playwright/test";
async function mockSupabase(page,{verified=true,oauth=false,persisted=false}={}){
 await page.route("https://esm.sh/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"export function createClient(){return window.__fakeSupabaseClient;}"}));
 await page.addInitScript(({verified,oauth,persisted})=>{
  const user={id:"user-1",email:"owner@example.com",email_confirmed_at:verified?"2026-12-07T00:00:00Z":null};
  const session={access_token:"test-access-token",user};
  const membership={restaurant_id:"restaurant-1",role:"owner",status:"active",restaurants:{id:"restaurant-1",name:"Demo Restaurant",status:"active"}};
  const query={select(){return this;},eq(){return this;},order(){return this;},limit(){return this;},then(resolve){resolve({data:[membership],error:null});}};
  window.__fakeSupabaseClient={
   auth:{
    getSession:async()=>({data:{session:persisted?session:null},error:null}),
    signInWithPassword:async()=>({data:{session},error:null}),
    getUser:async()=>({data:{user},error:null}),
    signInWithOAuth:async({options})=>{window.__oauthRedirect=options.redirectTo;return {error:null};},
    signOut:async()=>{window.__signOutCalls=(window.__signOutCalls||0)+1;return {error:null};},
    onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}})
   },
   from:()=>query,
   rpc:async()=>({data:true,error:null})
  };
 },{verified,oauth,persisted});
}
async function connectWebPos(page){
 // CI serves the same public Supabase config file as production. Startup should
 // consume it automatically and show login; the manual setup form is only a fallback.
 await expect(page.locator("#login")).toBeVisible();
}
test("Web POS displays the restaurant selector after verified login",async({page})=>{
 await mockSupabase(page,{verified:true});
 await page.goto("/web/pos/index.html");
 await connectWebPos(page);
 await page.locator("#email").fill("owner@example.com");
 await page.locator("#password").fill("correct-password");
 await page.locator("#loginButton").click();
 await expect(page.locator("#restaurants")).toBeVisible();
 await expect(page.getByText("Demo Restaurant")).toBeVisible();
});
test("Web POS rejects an unverified email session",async({page})=>{
 await mockSupabase(page,{verified:false});
 await page.goto("/web/pos/index.html");
 await connectWebPos(page);
 await page.locator("#email").fill("owner@example.com");
 await page.locator("#password").fill("unverified-password");
 await page.locator("#loginButton").click();
 await expect(page.locator("#loginMessage")).toContainText("Verify your email");
 await expect(page.locator("#restaurants")).toBeHidden();
});
test("Google OAuth returns to the current Web POS URL",async({page})=>{
 await mockSupabase(page,{verified:true});
 await page.goto("/web/pos/index.html");
 await connectWebPos(page);
 await page.locator("#googleLogin").click();
 const redirect=await page.evaluate(()=>window.__oauthRedirect);
 expect(redirect).toBe(page.url());
});

test("Web POS restores a verified persistent Supabase session without asking for login",async({page})=>{
 await mockSupabase(page,{verified:true,persisted:true});
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>localStorage.setItem("funtastik.webpos.supabase.v1",JSON.stringify({url:"https://test.supabase.co",key:"test-publishable-key"})));
 await page.reload();
 await expect(page.locator("#setup")).toBeHidden({ timeout: 5000 }).catch(async error=>{ const diagnostic=await page.locator("#setupMessage").innerText(); throw new Error(`Persistent-login startup left setup visible. Setup message: ${diagnostic||"(empty)"}. ${error.message}`); });
 await expect(page.locator("#login")).toBeHidden();
 await expect(page.locator("#restaurants")).toBeVisible();
 await expect(page.getByText("Demo Restaurant")).toBeVisible();
});

test("Web POS signs out an unverified persisted session before showing login",async({page})=>{
 await mockSupabase(page,{verified:false,persisted:true});
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>localStorage.setItem("funtastik.webpos.supabase.v1",JSON.stringify({url:"https://test.supabase.co",key:"test-publishable-key"})));
 await page.reload();
 await expect(page.locator("#login")).toBeVisible();
 await expect(page.locator("#restaurants")).toBeHidden();
 await expect.poll(()=>page.evaluate(()=>window.__signOutCalls||0)).toBe(1);
});
