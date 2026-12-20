import { test, expect } from "@playwright/test";

const mockSupabase = `
window.__mockState = { session: localStorage.getItem("mock-auth-session") ? { access_token: "test-token", user: { id: "user-1", email: "owner@example.com", email_confirmed_at: "2026-01-01T00:00:00Z" } } : null, confirmed: localStorage.getItem("mock-unconfirmed") !== "1" };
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
  rpc: async (name, args) => {
    window.__mockState.rpcCalls = [...(window.__mockState.rpcCalls || []), { name, args }];
    if (name === "create_restaurant") return { data: "restaurant-created-1", error: null };
    return { data: null, error: { message: "Unexpected RPC: " + name } };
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
      if (name === "restaurant-dashboard") { window.__mockState.dashboardCalls = (window.__mockState.dashboardCalls || 0) + 1; return { data: { restaurants: [{ restaurant_id: "restaurant-1", role: "owner", restaurants: { id: "restaurant-1", name: "Test Restaurant", status: "active", currency_code: "INR", timezone: "Asia/Kolkata", created_at: "2026-01-01T00:00:00Z" } }], devices: [] }, error: null }; }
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
  await page.route("https://esm.sh/@supabase/supabase-js@2.49.8", route =>
    route.fulfill({ status: 200, contentType: "text/javascript", body: "export const createClient = () => window.__mockClient;" }));
}

test("login uses Google OAuth and does not require email/password fields", async ({ page }) => {
  await mockSupabaseCdn(page); await page.goto("/BalajiProduct/login.html");
  await expect(page.getByRole("button", { name: "Continue with Google" })).toBeVisible();
  await expect(page.locator("#email, #password")).toHaveCount(0);
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});
test("staff login is separate from owner Google sign-in", async ({ page }) => {
  await mockSupabaseCdn(page); await page.goto("/BalajiProduct/login.html");
  await expect(page.getByRole("button", { name: "Continue with Google" })).toBeVisible();
  await expect(page.locator("[data-staff-login]")).toBeVisible();
  await expect(page.locator("[data-staff-login] input[name=email]")).toHaveAttribute("type", "email");
  await expect(page.locator("[data-staff-login] input[name=password]")).toHaveAttribute("type", "password");
  await expect(page.getByRole("button", { name: "Sign in as Staff" })).toBeVisible();
  await expect(page.getByText(/created by your restaurant owner/i)).toBeVisible();
});
test("an existing Google session is routed directly to the dashboard", async ({ page }) => {
  await mockSupabaseCdn(page); await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/login.html"); await expect(page).toHaveURL(/dashboard\.html$/);
});
test("signup uses the same Google-first authentication flow", async ({ page }) => {
  await mockSupabaseCdn(page); await page.goto("/BalajiProduct/signup.html");
  await expect(page.getByRole("button", { name: "Continue with Google" })).toBeVisible();
  await page.getByRole("button", { name: "Continue with Google" }).click();
  await expect.poll(() => page.evaluate(() => window.__mockState.oauthCalls)).toBe(1);
});
test("password reset gives a non-enumerating confirmation", async ({ page }) => {
  await mockSupabaseCdn(page); await page.goto("/BalajiProduct/forgot-password.html");
  await page.locator("#email").fill("owner@example.com");
  await page.getByRole("button", { name: "Send reset link" }).click();
  await expect(page.locator("[data-message]")).toContainText("If an account exists");
});
test("Web POS shares website login recovery and keeps session after reload", async ({ page }) => {
  await mockSupabaseCdn(page); await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/web/pos/index.html"); await expect(page.locator("#login")).toBeHidden();
  await expect(page.locator("#restaurants")).toBeVisible(); await page.reload();
  await expect(page.locator("#login")).toBeHidden(); await expect(page.locator("#restaurants")).toBeVisible();
});
test("signed-in user remains in dashboard and is redirected away from public home", async ({ page }) => {
  await mockSupabaseCdn(page); await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/dashboard.html");
  await expect(page.locator(".funtastik-workspace-nav a[href=\"master-pos.html\"]")).toBeVisible();
  await expect(page.locator("[data-today-total]")).toBeVisible();
  await page.goto("/BalajiProduct/index.html"); await expect(page).toHaveURL(/dashboard\.html$/);
});
test("restaurant profile creation is retired and setup routes to the dashboard", async ({ page }) => {
  await mockSupabaseCdn(page);
  await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/setup-restaurant.html");
  await expect(page).toHaveURL(/dashboard\.html$/);
  await expect(page.locator('form[data-auth="restaurant"], #restaurant_name')).toHaveCount(0);
  await expect.poll(() => page.evaluate(() => window.__mockState.rpcCalls?.length || 0)).toBe(0);
});
test("free product pages contain no pricing links or subscription checkout", async ({ page }) => {
  await mockSupabaseCdn(page);
  for (const route of ["/BalajiProduct/index.html","/BalajiProduct/features.html","/BalajiProduct/solutions.html","/BalajiProduct/about.html","/BalajiProduct/contact.html"]) {
    await page.goto(route); await expect(page.locator('a[href="pricing.html"]')).toHaveCount(0);
    await expect(page.getByText(/choose a plan|subscription plan|paid plan|start (?:a )?trial|upgrade your plan/i)).toHaveCount(0);
  }
  await page.goto("/BalajiProduct/setup-restaurant.html");
  await expect(page.locator("[data-subscription-checkout]")).toHaveCount(0);
  await expect(page.locator('script[src*="razorpay"], script[src*="subscription-checkout"]')).toHaveCount(0);
});
test("dashboard exposes all four POS workspaces without restaurant setup", async ({ page }) => {
  await mockSupabaseCdn(page); await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  await page.goto("/BalajiProduct/dashboard.html");
  for (const href of ["master-pos.html","billing-pos.html","waiter-pos.html","kitchen-pos.html"]) await expect(page.locator('.funtastik-workspace-nav a[href="'+href+'"]')).toBeVisible();
  await expect.poll(() => page.evaluate(() => window.__mockState.dashboardCalls || 0)).toBe(0);
  await expect(page.locator("[data-checkout-form], [data-plan-grid], [data-sub-status]")).toHaveCount(0);
});
test("all four POS workspaces open for a signed-in account without restaurant data", async ({ page }) => {
  await mockSupabaseCdn(page); await page.addInitScript(() => localStorage.setItem("mock-auth-session", "1"));
  for (const route of ["master-pos.html","billing-pos.html","waiter-pos.html","kitchen-pos.html"]) {
    await page.goto("/BalajiProduct/"+route);
    await expect(page.locator("[data-workspace-content]")).toBeVisible();
    await expect(page.locator("[data-workspace-access-message]")).toBeHidden();
    await expect.poll(() => page.evaluate(() => window.__mockState.dashboardCalls || 0)).toBe(0);
  }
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

test("explicit restaurant choice survives reordered results and rejects a revoked choice",async({page})=>{
  await mockSupabaseCdn(page);
  await page.goto("/BalajiProduct/login.html");
  await page.addScriptTag({url:"/BalajiProduct/workspace-access.js"});
  await page.evaluate(()=>{
    const user={id:"staff-choice",email_confirmed_at:"2026-01-01"};
    const rows=["East","West"].map(name=>({restaurant_id:name,restaurants:{name,status:"active"},role:"waiter"}));
    window.chooseResult=window.FuntastikAccess.enter(window.__mockClient,user,rows).then(m=>m.restaurant_id);
  });
  await expect(page.getByRole("dialog")).toBeVisible();
  await page.getByRole("button",{name:"West · server"}).click();
  expect(await page.evaluate(()=>window.chooseResult)).toBe("West");
  expect(await page.evaluate(()=>window.FuntastikAccess.selected("staff-choice",[{restaurant_id:"West"},{restaurant_id:"East"}]).restaurant_id)).toBe("West");
  expect(await page.evaluate(()=>window.FuntastikAccess.selected("staff-choice",[{restaurant_id:"North"},{restaurant_id:"East"}]))).toBeNull();
});
