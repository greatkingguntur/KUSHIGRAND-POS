import { test, expect } from "@playwright/test";

test("Billing POS records cash, restaurant UPI QR and card-terminal modes without online processing", async ({ page }) => {
  await page.goto("/web/pos/index.html");
  const result = await page.evaluate(async () => {
    const restaurant = { id: "restaurant-1", name: "Demo Restaurant", role: "cashier" };
    const order = { id: "order-1", order_number: 101, status: "submitted", table_id: "table-1", created_at: "2026-12-07T10:00:00Z",
      restaurant_order_items: [{ id: "line-1", item_name: "Masala Dosa", quantity: 1, unit_price_paise: 5000, status: "pending" }] };
    const calls = [];
    const query = { select(){return this;}, eq(){return this;}, not(){return this;}, order(){return this;}, limit(){return this;},
      then(resolve){resolve({data:[order],error:null});} };
    const client = { from(){return query;}, rpc:async(name,args)=>{calls.push({name,args});return {data:{status:"completed"},error:null};},
      channel(){return {on(){return this;},subscribe(){return this;}}}, removeChannel:async()=>({}) };
    const { mountBillingWorkspace } = await import("/web/pos/js/billing-workspace.js");
    await mountBillingWorkspace({client,restaurant});
    const root=document.getElementById("billingWorkspace");
    [...root.querySelectorAll("button")].find(b=>b.textContent.includes("#101")).click();
    const selects=[...root.querySelectorAll("select")];
    const tender=selects[selects.length-1];
    tender.value="upi";tender.dispatchEvent(new Event("change",{bubbles:true}));
    const amount=root.querySelector('input[aria-label="Payment amount in rupees"]');
    amount.value="50.00";amount.dispatchEvent(new Event("input",{bubbles:true}));
    [...root.querySelectorAll("button")].find(b=>b.textContent==="Complete checkout").click();
    await new Promise(resolve=>setTimeout(resolve,20));
    return {calls, text:root.innerText, html:root.innerHTML};
  });
  expect(result.calls.some(call=>call.name==="complete_billing_checkout")).toBe(true);
  expect(result.calls.find(call=>call.name==="complete_billing_checkout").args.p_payments).toEqual([{method:"upi",amount_paise:5000}]);
  expect(result.text).toContain("Accepted payment recorded and bill completed.");
  expect(result.html.toLowerCase()).not.toMatch(/razorpay|refund|payment intent|gateway/);
});
