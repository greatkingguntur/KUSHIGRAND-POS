(function () {
  "use strict";
  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const configured = config.url && config.anonKey && !String(config.anonKey).startsWith("REPLACE_");
  const client = configured && window.supabase?.createClient
    ? window.supabase.createClient(config.url, config.anonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
      })
    : null;
  function showMessage(host, text) {
    const notice = host?.querySelector("[data-message]");
    if (notice) { notice.textContent = text; notice.hidden = !text; }
  }
  function friendly(error) {
    const text = String(error?.message || "Something went wrong.");
    if (/provider is not enabled|unsupported provider/i.test(text))
      return "Google sign-in is not enabled in Supabase Auth yet.";
    if (/network|fetch/i.test(text)) return "Unable to connect. Check your internet connection and try again.";
    return text;
  }

  // Authentication is deliberately independent of restaurant membership or payment.
  async function routeAfterAuthentication() {
    if (!client) throw new Error("Account services are not configured.");
    const { data, error } = await client.auth.getSession();
    if (error) throw error;
    if (!data.session) throw new Error("Google sign-in did not return an active session.");
    const destination = new URL("dashboard.html", window.location.href);
    window.location.replace(destination.href);
  }

  document.querySelectorAll("[data-staff-login]").forEach(form => {
    form.addEventListener("submit", async event => {
      event.preventDefault();
      if (!client) return showMessage(form.closest("section"), "Account services are not configured.");
      const button = form.querySelector('button[type="submit"]');
      const values = Object.fromEntries(new FormData(form).entries());
      button.disabled = true;
      button.textContent = "Signing in…";
      showMessage(form.closest("section"), "");
      try {
        const { data, error } = await client.auth.signInWithPassword({
          email: String(values.email || "").trim().toLowerCase(),
          password: String(values.password || "")
        });
        if (error) throw error;
        const { data: memberships, error: membershipError } = await client
          .from("restaurant_memberships")
          .select("role,status")
          .eq("user_id", data.user.id)
          .eq("status", "active");
        if (membershipError) throw membershipError;
        const roles = (memberships || []).map(row => String(row.role || "").toLowerCase());
        const role = roles.includes("owner") ? "owner" : roles.includes("manager") ? "manager" :
          roles.includes("cashier") ? "cashier" : roles.includes("server") || roles.includes("waiter") ? "server" :
          roles.includes("kitchen") ? "kitchen" : "";
        const destination = memberships.length > 1 ? "dashboard.html" : role === "cashier" ? "billing-pos.html" :
          role === "server" ? "waiter-pos.html" : role === "kitchen" ? "kitchen-pos.html" : "dashboard.html";
        if (!role) throw new Error("This account has no active Funtastik restaurant staff access. Ask the owner to invite you.");
        window.location.replace(destination);
      } catch (error) {
        showMessage(form.closest("section"), friendly(error));
      } finally {
        button.disabled = false;
        button.textContent = "Sign in as Staff";
      }
    });
  });

  document.querySelectorAll("[data-google-auth]").forEach(button => {
    button.addEventListener("click", async () => {
      const host = button.closest("section") || button.parentElement;
      if (!client) {
        showMessage(host, "Google sign-in is not configured. Check the Supabase URL and publishable key.");
        return;
      }
      button.disabled = true;
      const original = button.textContent;
      button.textContent = "Connecting to Google…";
      showMessage(host, "");
      try {
        const { error } = await client.auth.signInWithOAuth({
          provider: "google",
          options: {
            redirectTo: new URL("login.html", window.location.href).href,
            queryParams: { prompt: "select_account" }
          }
        });
        if (error) throw error;
      } catch (error) {
        showMessage(host, friendly(error));
        button.disabled = false;
        button.textContent = original;
      }
    });
  });

  if (/\/(login|signup)\.html$/.test(window.location.pathname)) {
    client?.auth.getSession().then(({ data, error }) => {
      if (!error && data.session) routeAfterAuthentication().catch(err => {
        showMessage(document.querySelector("section"), friendly(err));
      });
    });
  }


  // Restaurant profile creation is intentionally not part of the product.

  // Keep password recovery links functional for existing accounts, although new
  // customer login and registration are Google-first.
  document.querySelectorAll('form[data-auth="reset"], form[data-auth="update-password"]').forEach(form => {
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const notice = form.querySelector("[data-message]");
      const button = form.querySelector('button[type="submit"]');
      const data = Object.fromEntries(new FormData(form).entries());
      button.disabled = true;
      try {
        if (!client) throw new Error("Account services are not configured.");
        if (form.dataset.auth === "reset") {
          const { error } = await client.auth.resetPasswordForEmail(data.email.trim(), {
            redirectTo: new URL("update-password.html", window.location.href).href
          });
          if (error) throw error;
          if (notice) { notice.textContent = "If an account exists for this email, a reset link has been sent."; notice.hidden = false; }
        } else {
          if (data.password !== data.confirm_password) throw new Error("The passwords do not match.");
          const { data: sessionData, error: sessionError } = await client.auth.getSession();
          if (sessionError) throw sessionError;
          if (!sessionData.session) throw new Error("This reset link is invalid or has expired. Request a new one.");
          const { error } = await client.auth.updateUser({ password: data.password });
          if (error) throw error;
          if (notice) { notice.textContent = "Your password has been updated."; notice.hidden = false; }
          form.reset();
        }
      } catch (error) {
        if (notice) { notice.textContent = friendly(error); notice.hidden = false; }
      } finally { button.disabled = false; }
    });
  });

  document.querySelectorAll("[data-signout]").forEach(button => button.addEventListener("click", async () => {
    if (client) await client.auth.signOut();
    window.location.href = "login.html";
  }));

  const guard = document.querySelector("[data-requires-session]");
  if (guard) {
    if (!client) { window.location.replace("login.html"); return; }
    client.auth.getSession().then(({ data, error }) => {
      if (error || !data.session) window.location.replace("login.html");
    });
  }
  window.funtastikAuthClient = client;
})();