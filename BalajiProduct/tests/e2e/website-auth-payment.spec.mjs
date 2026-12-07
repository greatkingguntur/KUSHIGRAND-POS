import { test, expect } from "@playwright/test";

const mockSupabase = `
window.__mockState = { session: localStorage.getItem("mock-auth-session") ? { access_token: "test-token", user: { id: "user-1", email: "owner@example.com", email_confirmed_at: "2026-01-01T00:00:00Z" } } : null, confirmed: localStorage.getItem("mock-unconfirmed") !== "1", orderCalls: 0, verified: false, verifyCalls: 0, failFirstVerify: localStorage.getItem("mock-fail-first-verify") === "1" };
window.__mockClient = {
  auth: {
    getSession: async () => ({ data: { session: window.__mockState.session }, error: null }),
    onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
    getUser: async () => ({ data: { user: window.__mockState.session ? { id: "user-1", email: "owner@example.com", email_confirmed_at: window.__mockState.confirmed ? "2026-01-01T00:00:00Z" : null } : null }, error: null }),
    signInWithPassword: async ({ email, password }) => {
      if (email !== "owner@example.com" || password !== "CorrectPass123!") return { data: {}, error: { message: "Invalid login credentials" } };
      window.__mockState.session = { access_token: "test-token", user: { id: "user-1", email, email_confirmed_at: "2026-01-01T00:00:00Z" } };\n      localStorage.setItem("mock-auth-session", "1");
      return { data: { session: window.__mockState.session }, error: null };
    },
    signUp: async () => ({ data: { session: null }, error: null }),
    resetPasswordForEmail: async () => ({ error: null }),
    updateUser: async () => ({ error: null }),
    signOut: async () => { window.__mockState.session = null; return { error: null }; },
    signInWithOAuth: async () => { window.__mockState.oauthCalls = (window.__mockState.oauthCalls || 0) + 1; return { error: null }; }
  },
  from: () => {
    const query = {
      select: () => query,
      eq: () => query,
      order: () => query,
      limit: async () => ({ data: [], error: null }),
      then: (resolve, reject) => Promise.resolve({ data: [], error: null }).then(resolve, reject)
    };
    return query;
  },
  functions: {
    invoke: async (name, { body }) => {
      if (name === "restaurant-dashboard") window.__mockState.dashboardCalls = (window.__mockState.dashboardCalls || 0) + 1;
      if (body.action === "plans") return { data: { restaurants: [{ restaurant_id: "restaurant-1", restaurants: { name: "Test Restaurant", status: "active" } }], plans: [{ id: "starter-id", code: "starter", name: "Starter", trial_days: 3, trial_price_paise: 0, monthly_price_paise: 39900, annual_price_paise: 399000 }] }, error: null };
      if (body.action === "create_order") { window.__mockState.orderCalls++; return { data: { order_id: "order_test_1", amount: body.billing_period === "annual" ? 399000 : 39900, currency: "INR", key_id: "rzp_test_key", plan_id: "starter-id", billing_period: body.billing_period }, error: null }; }
      if (body.action === "verify_payment") { window.__mockState.verifyCalls++; if (window.__mockState.failFirstVerify && window.__mockState.verifyCalls === 1) return { data: null, error: { message: "Temporary verification failure" } }; window.__mockState.verified = true; return { data: { status: "active", subscription_id: "subscription-1" }, error: null }; }
      if (name === "restaurant-dashboard" || body.action === "dashboard") return { data: { restaurants: [{ restaurant_id: "restaurant-1", role: "owner", restaurants: { id: "restaurant-1", name: "Test Restaurant", status: "active", currency_code: "INR", timezone: "Asia/Kolkata", created_at: "2026-01-01T00:00:00Z" } }], subscriptions: localStorage.getItem("mock-active-subscription") === "1" ? [{ restaurant_id: "restaurant-1", status: "active", current_period_ends_at: "2027-01-01T00:00:00Z", subscription_plans: { id: "starter-id", code: "starter", name: "Starter", monthly_price_paise: 39900, annual_price_paise: 399000, max_devices: 2, max_staff: 5, features: { enabled_apps: ["master", "billing", "kitchen"] } } }] : [{ restaurant_id: "restaurant-1", status: "trialing", trial_started_at: "2026-12-07T00:00:00Z", trial_ends_at: localStorage.getItem("mock-expired-trial") === "1" ? "2026-12-06T00:00:00Z" : "2026-12-10T00:00:00Z", subscription_plans: { id: "starter-id", code: "starter", name: "Starter", monthly_price_paise: 39900, annual_price_paise: 399000, max_devices: 2, max_staff: 5, features: { enabled_apps: ["master", "billing", "kitchen"] } } }], plans: [{ id: "starter-id", code: "starter", name: "Starter", description: "Core restaurant operations", trial_days: 3, trial_price_paise: 0, monthly_price_paise: 39900, annual_price_paise: 399000, max_devices: 2, max_staff: 5, features: { enabled_apps: ["master", "billing", "kitchen"] } }], devices: [] }, error: null };
      return { data: {}, error: null };
    }
  }
};
window.supabase = { createClient: () => window.__mockClient };
`;

async function mockSupabaseCdn(page) {
  await page.route("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2", route =>
    route.fulfill({ status: 200, contentType: "text/javascript", body: mockSupabase }));
  await page.route("**/supabase-config.js", route =>
    route.fulfill({ status: 200, contentType: "text/javascript", body: mockSupabase + "window.FUNTASTIK_SUPABASE_CONFIG={url:'https://test.supabase.co',anonKey:'sb_publishable_test'};" }));
  await page.route("https://checkout.razorpay.com/v1/checkout.js", route =>
    route.fulfill({ status: 200, contentType: "text/javascript", body: "" }));
  await page.route("https://esm.sh/@supabase/supabase-js@2.49.8", route =>
    route.fulfill({ status: 200, contentType: "text/javascript", body: "export const createClient = () => window.__mockClient;" }));
}

test("login uses Google OAuth and does not require email/password fields", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.goto("/BalajiProduct/login.html");
  await expect(page.getByRole("button", { name: "Continue with Google" })).toBeVisible();
  await expect(page.locator("#email, #password")).toHaveCount(0);
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});

test("an existing Google session is routed directly to the dashboard", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/login.html");
  await expect(page).toHaveURL(/dashboard\.html$/);
});

test("signup uses the same Google-first authentication flow", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.goto("/BalajiProduct/signup.html");
  await expect(page.getByRole("button", { name: "Continue with Google" })).toBeVisible();
  await expect(page.locator("#email, #password, #mobile_number, #full_name")).toHaveCount(0);
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});

test("password reset gives a non-enumerating confirmation", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.goto("/BalajiProduct/forgot-password.html");
  await page.locator("#email").fill("owner@example.com");
  await page.getByRole("button", { name: "Send reset link" }).click();
  await expect(page.locator("[data-message]")).toContainText("If an account exists");
});

test("free trial is not offered in Razorpay checkout; paid monthly checkout verifies before activation", async ({ page }) => {
  page.on("pageerror", error => console.log("BROWSER_PAGE_ERROR: " + error.message));
  page.on("console", message => { if (message.type() === "error") console.log("BROWSER_CONSOLE_ERROR: " + message.text()); });
  await mockSupabaseCdn(page);
  await page.addInitScript(() => {
    localStorage.setItem("mock-auth-session", "1");
    window.Razorpay = class {
      constructor(options) { window.__razorpayOptions = options; window.__razorpayInstance = this; this.handlers = {}; }
      on(name, handler) { this.handlers[name] = handler; }
      open() { window.__razorpayOpened = true; }
      complete() { window.__razorpayOptions.handler({ razorpay_order_id: "order_test_1", razorpay_payment_id: "pay_test_1", razorpay_signature: "a".repeat(64) }); }
    };
  });
  await page.goto("/BalajiProduct/setup-restaurant.html");
  await expect.poll(() => page.evaluate(() => Boolean(window.__mockClient && window.FUNTASTIK_SUPABASE_CONFIG))).toBe(true);
  await page.evaluate(() => window.dispatchEvent(new CustomEvent("funtastik:restaurant-created", { detail: { restaurantId: "restaurant-1", name: "Test Restaurant" } })));
  await expect(page.locator("[data-subscription-checkout]")).toBeVisible();
  await expect(page.locator("[name=billing_period] option[value=trial]")).toHaveCount(0);
  await expect(page.locator("[data-plan-price]")).toContainText("₹399");
  await page.getByRole("button", { name: "Continue to secure payment" }).click();
  await expect(page.locator("[data-subscription-form] button[type=submit]")).toBeDisabled();
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(1);
  await page.evaluate(() => window.__razorpayInstance.complete());
  await expect(page.locator("[data-payment-message]")).toContainText("subscription is active");
  await expect.poll(() => page.evaluate(() => window.__mockState.verified)).toBe(true);
});

test("paid subscription verification can be retried without creating a second order", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => {
    localStorage.setItem("mock-auth-session", "1");
    localStorage.setItem("mock-fail-first-verify", "1");
    window.Razorpay = class {
      constructor(options) { window.__razorpayOptions = options; window.__razorpayInstance = this; }
      on() {}
      open() {}
      complete() { return window.__razorpayOptions.handler({ razorpay_order_id: "order_test_1", razorpay_payment_id: "pay_test_1", razorpay_signature: "a".repeat(64) }); }
    };
  });
  await page.goto("/BalajiProduct/setup-restaurant.html");
  await page.evaluate(() => window.dispatchEvent(new CustomEvent("funtastik:restaurant-created", { detail: { restaurantId: "restaurant-1", name: "Test Restaurant" } })));
  await expect(page.locator("[data-subscription-checkout]")).toBeVisible();
  await page.getByRole("button", { name: "Continue to secure payment" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(1);
  await page.evaluate(() => window.__razorpayInstance.complete());
  await page.getByRole("button", { name: "Check payment status" }).click();
  await expect(page.locator("[data-payment-message]")).toContainText("subscription is active");
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(1);
  await expect.poll(() => page.evaluate(() => window.__mockState.verifyCalls)).toBe(2);
});

test("dashboard loads through the independent dashboard API while checkout is paused", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/dashboard.html");
  await expect(page.locator("[data-workspace]")).toBeVisible();
  await expect(page.locator("[data-stat-name]")).toHaveText("Test Restaurant");
  await expect(page.locator("[data-pos-grid]")).toContainText("Billing POS");
  await expect(page.locator("[data-checkout-form]")).toBeHidden();
  await expect(page.locator("[data-plan-grid]")).toContainText("Starter");
  await expect(page.locator("[data-checkout-form]")).toBeHidden();
  const calls = await page.evaluate(() => window.__mockState.dashboardCalls || 0);
  expect(calls).toBeGreaterThan(0);
});
test("Web POS reuses website Supabase config and exposes shared login recovery", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.goto("/web/pos/index.html");
  await expect(page.locator("#setup")).toBeHidden();
  await expect(page.locator("#login")).toBeVisible();
  await expect(page.getByRole("link", { name: "Create an account" })).toHaveAttribute("href", "../../BalajiProduct/signup.html");
  await expect(page.getByRole("link", { name: "Forgot password?" })).toHaveAttribute("href", "../../BalajiProduct/forgot-password.html");
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});

test("Google-first login does not depend on a local password or email form", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.goto("/BalajiProduct/login.html");
  await expect(page.locator("#email, #password")).toHaveCount(0);
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});

test("Web POS keeps the signed-in session after a browser reload", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/web/pos/index.html");
  await expect(page.locator("#login")).toBeHidden();
  await expect(page.locator("#restaurants")).toBeVisible();
  await expect(page.locator("#restaurantMessage")).toContainText("No active restaurant membership");
  await page.reload();
  await expect(page.locator("#login")).toBeHidden();
  await expect(page.locator("#restaurants")).toBeVisible();
});

test("free trial unlocks all four POS workspaces regardless of the selected paid plan", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/dashboard.html");
  await expect(page.locator("[data-sub-status]")).toHaveText("trialing");
  await expect(page.locator("[data-pos-grid]")).toContainText("Master POS");
  await expect(page.locator("[data-pos-grid]")).toContainText("Billing POS");
  await expect(page.locator("[data-pos-grid]")).toContainText("Waiter POS");
  await expect(page.locator("[data-pos-grid]")).toContainText("Kitchen POS");
  await expect(page.locator("[data-sub-description]")).toContainText("free 3-day trial");
});

test("first-login free trial unlocks every Web POS workspace directly", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  for (const workspace of ["master-pos.html", "billing-pos.html", "waiter-pos.html", "kitchen-pos.html"]) {
    await page.goto("/BalajiProduct/" + workspace);
    await expect(page.locator("[data-workspace-content]")).toBeVisible();
    await expect(page.locator("[data-workspace-access-message]")).toBeHidden();
    expect(await page.evaluate(() => window.__mockState.dashboardCalls)).toBe(1);
  }
});

test("expired trial retains full development access while keeping paid checkout available", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => {
    localStorage.setItem("mock-auth-session", "1");
    localStorage.setItem("mock-expired-trial", "1");
    window.Razorpay = class {
      constructor(options) { window.__razorpayOptions = options; }
      open() { window.__razorpayOpened = true; }
      on() {}
    };
  });
  await page.goto("/BalajiProduct/dashboard.html");
  await expect(page.locator("[data-sub-status]")).toHaveText("Trial expired");
  for (const workspace of ["Master POS", "Billing POS", "Waiter POS", "Kitchen POS"]) await expect(page.locator("[data-pos-grid]")).toContainText(workspace);
  await expect(page.locator("[data-pos-grid]")).toContainText("Open workspace");
  await expect(page.locator("[data-plan-grid]")).toContainText("Starter");
  await page.locator("[data-plan-grid] [data-select-plan]").click();
  await expect(page.locator("[data-checkout-form]")).toBeVisible();
  await page.getByRole("button", { name: "Continue to secure payment" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(1);
  await expect.poll(() => page.evaluate(() => window.__razorpayOpened)).toBe(true);
});

test("active subscriber can open dashboard without being sent through payment again", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => {
    localStorage.setItem("mock-auth-session", "1");
    localStorage.setItem("mock-active-subscription", "1");
  });
  await page.goto("/BalajiProduct/dashboard.html");
  await expect(page.locator("[data-workspace]")).toBeVisible();
  await expect(page.locator("[data-sub-status]")).toHaveText("active");
  await expect(page.locator("[data-checkout-form]")).toBeHidden();
  await expect(page.locator("[data-pos-grid]")).toContainText("Billing POS");
});

test("failed Razorpay attempt unlocks a safe retry without overlapping orders", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => {
    localStorage.setItem("mock-auth-session", "1");
    window.Razorpay = class {
      constructor(options) { window.__razorpayOptions = options; window.__razorpayInstance = this; this.handlers = {}; }
      on(name, handler) { this.handlers[name] = handler; }
      open() {}
      fail() { this.handlers["payment.failed"]?.({ error: { description: "Payment declined" } }); }
    };
  });
  await page.goto("/BalajiProduct/setup-restaurant.html");
  await page.evaluate(() => window.dispatchEvent(new CustomEvent("funtastik:restaurant-created", { detail: { restaurantId: "restaurant-1", name: "Test Restaurant" } })));
  await expect(page.locator("[data-subscription-checkout]")).toBeVisible();
  const payButton=page.locator("[data-subscription-form] button[type=submit]");
  await payButton.click();
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(1);
  await page.evaluate(() => window.__razorpayInstance.fail());
  await expect(page.locator("[data-payment-message]")).toContainText("Payment was not completed");
  await expect(payButton).toBeEnabled();
  await payButton.click();
  await expect.poll(() => page.evaluate(() => window.__mockState.orderCalls)).toBe(2);
});

test("public pricing displays the locked monthly and annual amounts with a free 3-day trial", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.route("https://test.supabase.co/functions/v1/public-subscription-plans", route =>
    route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ plans: [
      { id: "starter", code: "starter", name: "Starter", description: "Starter plan", monthly_price_paise: 39900, annual_price_paise: 399000, trial_days: 3, trial_price_paise: 0, max_devices: 2, max_staff: 5, features: {} },
      { id: "growth", code: "growth", name: "Growth", description: "Growth plan", monthly_price_paise: 69900, annual_price_paise: 699000, trial_days: 3, trial_price_paise: 0, max_devices: 5, max_staff: 15, features: {} },
      { id: "professional", code: "professional", name: "Professional", description: "Professional plan", monthly_price_paise: 99900, annual_price_paise: 999000, trial_days: 3, trial_price_paise: 0, max_devices: 10, max_staff: 30, features: {} }
    ] }) }));
  await page.goto("/BalajiProduct/pricing.html");
  const plans=page.locator("[data-pricing-plans] .plan");
  await expect(plans).toHaveCount(3);
  await expect(plans.nth(0)).toContainText("₹399");
  await expect(plans.nth(0)).toContainText("₹3,990");
  await expect(page.locator(".intro")).toContainText("free 3-day trial");
  await expect(plans.nth(1)).toContainText("₹699");
  await expect(plans.nth(1)).toContainText("₹6,990");
  await expect(plans.nth(2)).toContainText("₹999");
  await expect(plans.nth(2)).toContainText("₹9,990");
});

async function mountBrowserWorkspace(page, role) {
  await mockSupabaseCdn(page);
  await page.goto("/web/pos/index.html");
  return page.evaluate(async (workspaceRole) => {
    const restaurant = { id: "restaurant-1", name: "Test Restaurant", role: workspaceRole === "waiter" ? "server" : workspaceRole === "billing" ? "cashier" : workspaceRole === "kitchen" ? "kitchen" : "owner" };
    const menuItem = { id: "item-1", restaurant_id: restaurant.id, category_id: "cat-1", name: "Masala Tea", description: "", price_paise: 1500, is_available: true, sort_order: 0 };
    const group = { id: "group-1", restaurant_id: restaurant.id, menu_item_id: menuItem.id, name: "Size", option_type: "variant", selection_mode: "single", is_required: true, min_selections: 1, max_selections: 1, sort_order: 0, is_active: true };
    const option = { id: "option-1", restaurant_id: restaurant.id, menu_item_id: menuItem.id, option_group_id: group.id, option_type: "variant", name: "Regular", price_delta_paise: 0, is_active: true, sort_order: 0 };
    const order = { id: "order-1", order_number: 101, status: "submitted", table_id: "table-1", guest_count: 2, created_at: "2026-12-06T12:00:00Z", notes: "", restaurant_order_items: [{ id: "line-1", item_name: "Masala Tea", quantity: 2, unit_price_paise: 1500, status: "pending", special_instructions: "" }] };
    const datasets = {
      menu_categories: [{ id: "cat-1", restaurant_id: restaurant.id, name: "Drinks", sort_order: 0, is_active: true }],
      menu_items: [menuItem],
      menu_option_groups: [group],
      menu_item_options: [option],
      dining_tables: [{ id: "table-1", restaurant_id: restaurant.id, name: "T1", section: "Main", capacity: 2, status: "available", sort_order: 0, updated_at: "2026-12-06T12:00:00Z" }],
      restaurant_orders: [order],
      restaurant_order_items: order.restaurant_order_items,
      payment_transactions: [],
      kitchen_tickets: [{ id: "ticket-1", restaurant_id: restaurant.id, ticket_number: 501, status: "new", station: "Main", received_at: "2026-12-06T12:00:00Z", restaurant_orders: order }]
    };
    const client = {
      from(table) {
        const query = {
          select() { return this; }, eq() { return this; }, neq() { return this; },
          in() { return this; }, not() { return this; }, order() { return this; },
          limit() { return this; },
          then(resolve, reject) { return Promise.resolve({ data: datasets[table] || [], error: null }).then(resolve, reject); }
        };
        return query;
      },
      rpc: async (name, args) => { window.__workspaceRpcCalls = [...(window.__workspaceRpcCalls || []), { name, args }]; return { data: "order-1", error: null }; },
      channel: () => ({ on() { return this; }, subscribe() { return this; } }),
      removeChannel: async () => ({})
    };
    if (workspaceRole === "master") {
      const { mountMasterWorkspace } = await import("/web/pos/js/master-workspace.js");
      await mountMasterWorkspace({ client, restaurant });
    } else if (workspaceRole === "waiter") {
      const { mountWaiterWorkspace } = await import("/web/pos/js/waiter-workspace.js");
      await mountWaiterWorkspace({ client, restaurant });
    } else if (workspaceRole === "billing") {
      const { mountBillingWorkspace } = await import("/web/pos/js/billing-workspace.js");
      await mountBillingWorkspace({ client, restaurant });
    } else {
      const { mountKitchenWorkspace } = await import("/web/pos/js/kitchen-workspace.js");
      await mountKitchenWorkspace({ client, restaurant });
    }
    const root = document.getElementById({ master: "masterWorkspace", waiter: "waiterWorkspace", billing: "billingWorkspace", kitchen: "kitchenWorkspace" }[workspaceRole]);
    if (workspaceRole === "waiter") {
      root.querySelector("select").value = "table-1";
      root.querySelector('input[aria-label="Quantity for Masala Tea"]').value = "1";
      root.querySelector('select[aria-label="Size for Masala Tea"]').value = "option-1";
      root.querySelector("form").dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
      await new Promise(resolve => setTimeout(resolve, 30));
    }
    if (workspaceRole === "billing") {
      [...root.querySelectorAll("button")].find(button => button.textContent.includes("#101")).click();
      const amount = root.querySelector('input[aria-label="Payment amount in rupees"]');
      amount.value = "30"; amount.dispatchEvent(new Event("input", { bubbles: true }));
      [...root.querySelectorAll("button")].find(button => button.textContent === "Complete checkout").click();
      await new Promise(resolve => setTimeout(resolve, 30));
    }
    if (workspaceRole === "kitchen") {
      [...root.querySelectorAll("button")].find(button => button.textContent === "Start").click();
      await new Promise(resolve => setTimeout(resolve, 30));
    }
    return { text: document.body.innerText, rpcCalls: window.__workspaceRpcCalls || [] };
  }, role);
}

for (const role of ["master", "waiter", "billing", "kitchen"]) {
  test(role + " browser workspace mounts and renders restaurant data", async ({ page }) => {
    const text = await mountBrowserWorkspace(page, role);
    const heading = { master: "Master POS", waiter: "WAITER POS", billing: "BILLING POS", kitchen: "KITCHEN POS" }[role];
    expect(text.text).toContain(heading);
    expect(text.text.toUpperCase()).toContain("TEST RESTAURANT");
    if (role === "waiter") expect(text.rpcCalls.some(call => call.name === "place_waiter_order" && call.args.p_items[0].option_ids.includes("option-1"))).toBe(true);
    if (role === "billing") expect(text.rpcCalls.some(call => call.name === "complete_billing_checkout")).toBe(true);
    if (role === "kitchen") expect(text.rpcCalls.some(call => call.name === "update_kitchen_item_status")).toBe(true);
  });
}

test("signed-in user remains signed in across dashboard, public pricing and homepage", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/pricing.html");
  await expect(page.locator("[data-account-nav]")).toBeVisible();
  await expect(page.locator("[data-account-identity]")).toHaveText("owner@example.com");
  await expect(page.locator('.nav a[href="login.html"], .nav a[href="signup.html"]')).toHaveCount(0);
  await page.getByRole("link", { name: "Home" }).click();
  await expect(page).toHaveURL(/index\.html$/);
  await expect(page.locator("[data-account-nav]")).toBeVisible();
  await expect(page.locator("[data-account-identity]")).toHaveText("owner@example.com");
  await expect(page.locator('.nav a[href="login.html"], .nav a[href="signup.html"]')).toHaveCount(0);
  await page.getByRole("link", { name: "Dashboard" }).click();
  await expect(page).toHaveURL(/dashboard\.html/);
});
