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


  // Create the restaurant profile for the signed-in Google account.
  document.querySelectorAll('form[data-auth="restaurant"]').forEach(form => {
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const button = form.querySelector('button[type="submit"]');
      const nameInput = form.querySelector('[name="restaurant_name"]');
      const name = String(nameInput?.value || "").trim();
      if (!client) { showMessage(form, "Account services are not configured. Please contact support."); return; }
      if (name.length < 2 || name.length > 120) { showMessage(form, "Enter a restaurant name between 2 and 120 characters."); nameInput?.focus(); return; }
      button.disabled = true;
      const original = button.textContent;
      button.textContent = "Creating restaurant…";
      showMessage(form, "");
      try {
        const { data: sessionData, error: sessionError } = await client.auth.getSession();
        if (sessionError) throw sessionError;
        if (!sessionData.session) { window.location.replace("login.html"); return; }
        const { data: restaurantId, error } = await client.rpc("create_restaurant", {
          p_name: name, p_timezone: "Asia/Kolkata", p_currency_code: "INR"
        });
        if (error) throw error;
        if (!restaurantId) throw new Error("The database did not confirm restaurant creation. Please retry.");
        form.hidden = true;
        const success = document.querySelector("[data-restaurant-success]");
        if (success) {
          const nameHost = success.querySelector("[data-restaurant-name]");
          if (nameHost) nameHost.textContent = name;
          success.hidden = false;
        }
        button.textContent = "Created";
        window.setTimeout(() => window.location.replace("dashboard.html"), 1200);
      } catch (error) {
        const message = String(error?.message || "");
        if (/already owns a restaurant profile/i.test(message)) {
          showMessage(form, "This Google account already has a restaurant profile. Opening your dashboard…");
          window.setTimeout(() => window.location.replace("dashboard.html"), 1000);
        } else if (/permission denied|not authorized|42501/i.test(message)) {
          showMessage(form, "Supabase denied restaurant creation for this account. Please check the deployed database function permissions.");
        } else if (/function.*not found|could not find the function|pgrst202/i.test(message)) {
          showMessage(form, "Restaurant setup is not yet deployed on the server. Please try again shortly.");
        } else { showMessage(form, friendly(error)); }
        button.disabled = false;
        button.textContent = original;
      }
    });
  });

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