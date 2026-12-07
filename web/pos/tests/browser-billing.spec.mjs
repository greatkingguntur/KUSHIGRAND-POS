import { test, expect } from "@playwright/test";
test("Billing POS verifies Razorpay capture before settling the bill",async({page})=>{
 await page.route("https://esm.sh/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"export function createClient(){return window.__fakeSupabaseClient;}"}));
 await page.route("**/BalajiProduct/supabase-config.js",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.FUNTASTIK_SUPABASE_CONFIG={url:\"https://demo.supabase.co\",anonKey:\"public-test-key\"};"}));
 await page.route("https://checkout.razorpay.com/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.Razorpay=window.Razorpay||class{constructor(options){this.options=options;this.handlers={};window.__razorpay=this;}on(name,handler){this.handlers[name]=handler;}open(){window.__gatewayOpened=true;}};"}));
 await page.addInitScript(()=>{
  const user={id:"owner-1",email:"owner@example.com",email_confirmed_at:"2026-12-07T00:00:00Z"};
  const session={access_token:"test-token",user};
  const membership={restaurant_id:"restaurant-1",role:"owner",status:"active",restaurants:{id:"restaurant-1",name:"Demo Restaurant",status:"active"}};
  const order={id:"order-1",order_number:101,status:"submitted",table_id:"table-1",created_at:"2026-12-07T10:00:00Z",restaurant_order_items:[{id:"line-1",item_name:"Masala Dosa",quantity:1,unit_price_paise:5000,status:"pending"}]};
  window.__checkoutArgs=null;window.__gatewayOpened=false;
  window.Razorpay=class{constructor(options){this.options=options;this.handlers={};window.__razorpay=this;}on(name,handler){this.handlers[name]=handler;}open(){window.__gatewayOpened=true;}};
  const query=table=>({select(){return this;},eq(){return this;},not(){return this;},order(){return this;},limit(){return this;},then(resolve){resolve({data:table==="restaurant_memberships"?[membership]:table==="restaurant_orders"?[order]:[],error:null});}});
  window.__fakeSupabaseClient={
   auth:{getSession:async()=>({data:{session:window.__authSession||null},error:null}),signInWithPassword:async()=>{window.__authSession=session;return {data:{session},error:null};},getUser:async()=>({data:{user},error:null}),signInWithOAuth:async()=>({error:null}),signOut:async()=>({error:null}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}})},
   from:table=>query(table),
   channel:()=>({on(){return this;},subscribe(){return this;}}),
   removeChannel:async()=>({}),
   rpc:async(name,args)=>{if(name==="complete_billing_checkout")window.__checkoutArgs=args;return {data:name==="restaurant_has_app_entitlement"?true:{status:"completed"},error:null};},
   functions:{invoke:async(name,{body})=>({data:body.action==="create_order"?{intent_id:"intent-1",razorpay_order_id:"rp-order-1",amount_paise:body.amount_paise,key_id:"rzp_test_key"}:{status:"captured",intent_id:"intent-1"},error:null})}
  };
 });
 await page.route("**/functions/v1/web-pos-terminal",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({device_id:"device-1",device_token:"x".repeat(64),expires_at:"2026-12-08T00:00:00Z"})}));
 await page.goto("/web/pos/index.html");
 await page.locator("#email").fill("owner@example.com");
 await page.locator("#password").fill("correct-password");
 await page.locator("#loginButton").click();
 await expect(page.locator("#restaurantList button")).toHaveCount(1);
 await page.locator("#restaurantList button").click();
 await page.locator("#workspaceRole").selectOption("billing");
 await page.locator("#enrollButton").click();
 const bill=page.locator("#billingWorkspace");
 await expect(bill).toBeVisible();
 await bill.getByRole("button",{name:"#101 · submitted"}).click();
 const selects=bill.locator("select");
 await selects.nth(0).selectOption("cgst_sgst");
 await bill.locator('input[type="number"]').nth(1).fill("5");
 await bill.locator('input[aria-label="Payment amount in rupees"]').fill("10.00");
 await bill.getByRole("button",{name:"Add payment method"}).click();
 await selects.nth(2).selectOption("upi");
 await bill.locator('input[aria-label="Payment amount in rupees"]').nth(1).fill("42.50");
 await expect(bill).toContainText("CGST ₹1.25 · SGST ₹1.25 · Total ₹52.50");
 await bill.getByRole("button",{name:"Complete checkout"}).click();
 await expect.poll(()=>page.evaluate(()=>window.__gatewayOpened)).toBe(true);
 const pending=await page.evaluate(()=>JSON.parse(localStorage.getItem("funtastik.webpos.pending-checkout.restaurant-1")));
 expect(pending).toMatchObject({orderId:"order-1",onlineAmount:4250,checkoutKey:expect.any(String)});
 await page.evaluate(async()=>window.__razorpay.options.handler({razorpay_order_id:"rp-order-1",razorpay_payment_id:"rp-payment-1",razorpay_signature:"a".repeat(64)}));
 await expect(bill).toContainText("Payment captured and bill completed.");
 const args=await page.evaluate(()=>window.__checkoutArgs);
 expect(args.p_payments).toEqual([{method:"cash",amount_paise:1000},{method:"upi",amount_paise:4250,reference:"intent-1"}]);
});

test("shows payment recovery immediately when gateway order creation fails",async({page})=>{
 await page.route("https://esm.sh/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"export function createClient(){return window.__fakeSupabaseClient;}"}));
 await page.route("**/BalajiProduct/supabase-config.js",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.FUNTASTIK_SUPABASE_CONFIG={url:\"https://demo.supabase.co\",anonKey:\"public-test-key\"};"}));
 await page.route("https://checkout.razorpay.com/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.Razorpay=class{};"}));
 await page.addInitScript(()=>{
  const user={id:"owner-1",email:"owner@example.com",email_confirmed_at:"2026-12-07T00:00:00Z"};
  const session={access_token:"test-token",user};
  const membership={restaurant_id:"restaurant-1",role:"owner",status:"active",restaurants:{id:"restaurant-1",name:"Demo Restaurant",status:"active"}};
  const order={id:"order-1",order_number:101,status:"submitted",table_id:"table-1",created_at:"2026-12-07T10:00:00Z",restaurant_order_items:[{id:"line-1",item_name:"Masala Dosa",quantity:1,unit_price_paise:5000,status:"pending"}]};
  const query=table=>({select(){return this;},eq(){return this;},not(){return this;},order(){return this;},limit(){return this;},then(resolve){resolve({data:table==="restaurant_memberships"?[membership]:table==="restaurant_orders"?[order]:[],error:null});}});
  window.__fakeSupabaseClient={
   auth:{getSession:async()=>({data:{session:window.__authSession||null},error:null}),signInWithPassword:async()=>{window.__authSession=session;return {data:{session},error:null};},getUser:async()=>({data:{user},error:null}),signInWithOAuth:async()=>({error:null}),signOut:async()=>({error:null}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}})},
   from:table=>query(table),channel:()=>({on(){return this;},subscribe(){return this;}}),removeChannel:async()=>({}),
   rpc:async(name)=>({data:name==="restaurant_has_app_entitlement"?true:null,error:null}),
   functions:{invoke:async(name,{body})=>{if(body.action==="create_order"){window.__recoveryCalls=(window.__recoveryCalls||0)+1;if(window.__recoveryCalls===1)return {data:{error:"temporary_gateway_failure"},error:{message:"Gateway order request failed"}};return {data:{status:"captured",intent_id:"intent-1"},error:null};}return {data:null,error:null};}}
  };
 });
 await page.route("**/functions/v1/web-pos-terminal",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({device_id:"device-1",device_token:"x".repeat(64),expires_at:"2026-12-08T00:00:00Z"})}));
 await page.goto("/web/pos/index.html");
 await page.locator("#email").fill("owner@example.com");await page.locator("#password").fill("correct-password");await page.locator("#loginButton").click();
 await expect(page.locator("#restaurantList button")).toHaveCount(1);await page.locator("#restaurantList button").click();
 await page.locator("#workspaceRole").selectOption("billing");await page.locator("#enrollButton").click();
 const bill=page.locator("#billingWorkspace");await expect(bill).toBeVisible();await bill.getByRole("button",{name:"#101 · submitted"}).click();
 await bill.locator("select").nth(1).selectOption("upi");await bill.locator('input[aria-label="Payment amount in rupees"]').fill("50.00");
 await bill.getByRole("button",{name:"Complete checkout"}).click();
 await expect(bill).toContainText("temporary_gateway_failure");
 const reconcile=bill.getByRole("button",{name:"Reconcile pending payment"});
 await expect(reconcile).toBeVisible();
 await expect.poll(()=>page.evaluate(()=>Boolean(localStorage.getItem("funtastik.webpos.pending-checkout.restaurant-1")))).toBe(true);
 await reconcile.click();
 await expect(bill).toContainText("Previously captured payment reconciled and bill completed.");
 await expect(reconcile).toBeHidden();
 await expect.poll(()=>page.evaluate(()=>window.__recoveryCalls)).toBe(2);
});
