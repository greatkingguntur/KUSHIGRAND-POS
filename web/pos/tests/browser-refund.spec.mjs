import { test, expect } from "@playwright/test";
test("Billing POS sends online refunds to Razorpay and reconciles processed result",async({page})=>{
 await page.route("https://esm.sh/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"export function createClient(){return window.__fakeSupabaseClient;}"}));
 await page.route("**/BalajiProduct/supabase-config.js",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.FUNTASTIK_SUPABASE_CONFIG={url:\"https://demo.supabase.co\",anonKey:\"public-test-key\"};"}));
 await page.route("https://checkout.razorpay.com/**",route=>route.fulfill({status:200,contentType:"text/javascript",body:"window.Razorpay=window.Razorpay||class{};"}));
 await page.addInitScript(()=>{
  const user={id:"owner-1",email:"owner@example.com",email_confirmed_at:"2026-12-07T00:00:00Z"},session={access_token:"token",user};
  const membership={restaurant_id:"restaurant-1",role:"owner",status:"active",restaurants:{id:"restaurant-1",name:"Demo Restaurant",status:"active"}};
  const payment={id:"payment-1",order_id:"order-1",method:"upi",amount_paise:5000,refunded_amount_paise:0,status:"paid",reference:"intent-1",created_at:"2026-12-07T10:00:00Z"};
  const query=table=>({select(){return this;},eq(){return this;},not(){return this;},order(){return this;},limit(){return this;},then(resolve){resolve({data:table==="restaurant_memberships"?[membership]:table==="payment_transactions"?[payment]:[],error:null});}});
  window.__refundArgs=null;window.__refundKeys=[];
  window.__fakeSupabaseClient={
   auth:{getSession:async()=>({data:{session:window.__authSession||null},error:null}),signInWithPassword:async()=>{window.__authSession=session;return {data:{session},error:null};},getUser:async()=>({data:{user},error:null}),signInWithOAuth:async()=>({error:null}),signOut:async()=>({error:null}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}})},
   from:table=>query(table),
   channel:()=>({on(){return this;},subscribe(){return this;}}),removeChannel:async()=>({}),
   rpc:async(name,args)=>{if(name==="record_razorpay_billing_refund")window.__refundArgs=args;return {data:name==="restaurant_has_app_entitlement"?true:{status:"ok"},error:null};},
   functions:{invoke:async(name,{body})=>{window.__refundKeys.push(body.idempotency_key);return {data:{status:window.__refundKeys.length===1?"pending":"processed",refund_record_id:"refund-record-1",amount_paise:body.amount_paise},error:null};}}
  };
 });
 await page.route("**/functions/v1/web-pos-terminal",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({device_id:"device-1",device_token:"x".repeat(64),expires_at:"2026-12-08T00:00:00Z"})}));
 await page.goto("/web/pos/index.html");
 await page.locator("#email").fill("owner@example.com");await page.locator("#password").fill("password");await page.locator("#loginButton").click();
 await expect(page.locator("#restaurantList button")).toHaveCount(1);
 await page.locator("#restaurantList button").click();
 await expect(page.locator("#terminal")).toBeVisible();
 await expect(page.locator("#workspaceRole option[value='billing']")).toHaveCount(1);
 await page.locator("#workspaceRole").selectOption("billing");
 await expect(page.locator("#workspaceRole")).toHaveValue("billing");
 await page.locator("#enrollButton").click();
 const bill=page.locator("#billingWorkspace");await expect(bill).toBeVisible();
 await expect(bill.getByRole("button",{name:"Refund"})).toBeVisible();
 const prompts=["10.00","Customer requested refund","10.00","Customer requested refund"];
 page.on("dialog",dialog=>dialog.accept(prompts.shift()||""));
 await bill.getByRole("button",{name:"Refund"}).click();
 await expect(bill).toContainText("Razorpay refund is pending");
 await bill.getByRole("button",{name:"Refund"}).click();
 await expect(bill).toContainText("Razorpay refund processed and reconciled to the bill.");
 const keys=await page.evaluate(()=>window.__refundKeys);expect(keys).toHaveLength(2);expect(keys[1]).toBe(keys[0]);
 const args=await page.evaluate(()=>window.__refundArgs);
 expect(args).toMatchObject({p_restaurant_id:"restaurant-1",p_payment_transaction_id:"payment-1",p_refund_record_id:"refund-record-1"});
});
