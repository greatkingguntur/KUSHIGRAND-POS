(function () {
  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const brandImage = document.querySelector(".brand img");
  if (brandImage) {
    brandImage.addEventListener("error", () => {
      brandImage.hidden = true;
      const fallback = document.querySelector(".brand-fallback");
      if (fallback) fallback.hidden = false;
    }, { once: true });
  }


  const configured = config.url && config.anonKey && !config.anonKey.startsWith("REPLACE_");
  let client;
  if (configured && window.supabase?.createClient) {
    client = window.supabase.createClient(config.url, config.anonKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    });
  }
  const pendingPlanKey = "funtastik.pendingPlanCode";
  const validPlanCode = value => /^[a-z0-9_]{2,40}$/.test(String(value || ""));
  function rememberSelectedPlan() {
    const selected = new URLSearchParams(window.location.search).get("plan");
    if (validPlanCode(selected)) {
      try { window.localStorage.setItem(pendingPlanKey, selected); } catch (_) {}
    }
  }
  function pendingPlan() {
    try {
      const value = window.localStorage.getItem(pendingPlanKey);
      return validPlanCode(value) ? value : "";
    } catch (_) { return ""; }
  }
  rememberSelectedPlan();
  const loginRedirect = new URL("login.html", window.location.href).href;

  async function routeAfterAuthentication() {
    if (!client) { window.location.replace("login.html"); return; }
    const { data: userResult, error: userError } = await client.auth.getUser();
    if (userError || !userResult.user || !userResult.user.email_confirmed_at) { window.location.replace("login.html"); return; }
    const { data: memberships, error: membershipError } = await client.from("restaurant_memberships").select("restaurant_id").eq("user_id", userResult.user.id).eq("status", "active").limit(1);
    if (membershipError) { console.error("Unable to resolve restaurant membership", membershipError); window.location.replace("dashboard.html"); return; }
    const destination = new URL(memberships && memberships.length ? "dashboard.html" : "setup-restaurant.html", window.location.href);
    const selectedPlan = pendingPlan();
    if (selectedPlan) destination.searchParams.set("plan", selectedPlan);
    window.location.replace(destination.href);
  }
  document.querySelectorAll("[data-google-auth]").forEach((button) => {
    button.addEventListener("click", async () => {
      if (!client) {
        const target = button.closest("section") || button.parentElement;
        const notice = target?.querySelector("[data-message]");
        if (notice) {
          notice.textContent = "Google sign-in is not connected yet. Configure the Google provider in Supabase first.";
          notice.hidden = false;
        }
        return;
      }
      rememberSelectedPlan();
      button.disabled = true;
      try {
        const { error } = await client.auth.signInWithOAuth({
          provider: "google",
          options: { redirectTo: loginRedirect, queryParams: { prompt: "select_account" } }
        });
        if (error) throw error;
      } catch (error) {
        button.disabled = false;
        const target = button.closest("section") || button.parentElement;
        const notice = target?.querySelector("[data-message]");
        if (notice) {
          notice.textContent = friendly(error);
          notice.hidden = false;
        }
      }
    });
  });

  if (window.location.pathname.endsWith("/login.html") ||
      window.location.pathname.endsWith("/signup.html")) {
    client?.auth.getSession().then(({ data, error }) => {
      if (!error && data.session) {
        routeAfterAuthentication();
      }
    });
  }

  const message = (form, value, kind = "error") => {
    const el = form.querySelector("[data-message]");
    if (!el) return;
    el.textContent = value;
    el.dataset.kind = kind;
    el.hidden = !value;
  };
  const friendly = (error) => {
    const text = String(error?.message || "Something went wrong.");
    if (/invalid login credentials/i.test(text)) return "Email or password is incorrect.";
    if (/email not confirmed/i.test(text)) return "Please verify your email using the link we sent you.";
    if (/user already registered/i.test(text)) return "An account with this email already exists. Please log in.";
    if (/password should be at least/i.test(text)) return "Choose a longer password.";
    return text;
  };

  document.querySelectorAll("form[data-auth]").forEach((form) => {
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (!client) {
        message(form, "Account services are not connected yet. The Supabase publishable/anon key must be added to supabase-config.js first.");
        return;
      }
      const button = form.querySelector('button[type="submit"]');
      button.disabled = true;
      const original = button.textContent;
      button.textContent = "Please wait…";
      message(form, "");
      try {
        const data = Object.fromEntries(new FormData(form).entries());
        if (form.dataset.auth === "signup") {
          rememberSelectedPlan();
          if (data.password !== data.confirm_password) throw new Error("The passwords do not match.");
          const { data: result, error } = await client.auth.signUp({
            email: data.email.trim(), password: data.password,
            options: {
              emailRedirectTo: new URL("login.html", window.location.href).href,
              data: { full_name: data.full_name.trim(), mobile_number: data.mobile_number.trim() }
            }
          });
          if (error) throw error;
          if (result.session) {
            await routeAfterAuthentication();
            return;
          }
          message(form, "Account created. Check your inbox and verify your email before logging in.", "success");
          form.reset();
        } else if (form.dataset.auth === "login") {
          const { error } = await client.auth.signInWithPassword({ email: data.email.trim(), password: data.password });
          if (error) throw error;
          const { data: userResult, error: userError } = await client.auth.getUser();
          if (userError) throw userError;
          if (!userResult.user?.email_confirmed_at) {
            await client.auth.signOut();
            throw new Error("Please verify your email using the link we sent you.");
          }
          await routeAfterAuthentication();
        } else if (form.dataset.auth === "reset") {
          const { error } = await client.auth.resetPasswordForEmail(data.email.trim(), {
            redirectTo: new URL("update-password.html", window.location.href).href
          });
          if (error) throw error;
          message(form, "If an account exists for this email, a password reset link has been sent.", "success");
        } else if (form.dataset.auth === "update-password") {
          if (data.password !== data.confirm_password) throw new Error("The passwords do not match.");
          const { data: sessionData, error: sessionError } = await client.auth.getSession();
          if (sessionError) throw sessionError;
          if (!sessionData.session) throw new Error("This reset link is invalid or has expired. Request a new password reset link.");
          const { error } = await client.auth.updateUser({ password: data.password });
          if (error) throw error;
          message(form, "Your password has been updated. You can now log in with your new password.", "success");
          form.reset();
          window.setTimeout(() => { window.location.href = "login.html"; }, 1400);
        }
      } catch (error) {
        message(form, friendly(error));
      } finally {
        button.disabled = false;
        button.textContent = original;
      }
    });
  });

  const setupForm = document.querySelector('form[data-auth="restaurant"]');
  if (setupForm) {
    setupForm.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (!client) { message(setupForm, "Supabase is not configured yet. Add the public publishable/anon key first."); return; }
      const button = setupForm.querySelector('button[type="submit"]');
      button.disabled = true; button.textContent = "Creating restaurant…"; message(setupForm, "");
      try {
        const { data: sessionData, error: sessionError } = await client.auth.getSession();
        if (sessionError) throw sessionError;
        if (!sessionData.session) { window.location.href = "login.html"; return; }
        const { data: userData, error: userError } = await client.auth.getUser();
        if (userError) throw userError;
        if (!userData.user?.email_confirmed_at) throw new Error("Verify your email before creating a restaurant.");
        const name = new FormData(setupForm).get("restaurant_name").trim();
        const checkoutId = window.localStorage.getItem("funtastik.paidOwnerCheckoutId");
        if (!checkoutId) throw new Error("Complete and verify your subscription payment before creating a restaurant profile.");
        let restaurantId = window.localStorage.getItem("funtastik.pendingPaidRestaurantId");
        if (!restaurantId) {
          const { data: createdId, error } = await client.rpc("create_restaurant", {
            p_name: name, p_timezone: "Asia/Kolkata", p_currency_code: "INR"
          });
          if (error) throw error;
          restaurantId = createdId;
          if (typeof restaurantId !== "string" || !restaurantId) throw new Error("Restaurant creation did not return a valid ID.");
          window.localStorage.setItem("funtastik.pendingPaidRestaurantId", restaurantId);
        }
        const { data: activation, error: activationError } = await client.functions.invoke("razorpay-subscriptions", {
          body: { action: "complete_owner_checkout", checkout_id: checkoutId, restaurant_id: restaurantId }
        });
        if (activationError || activation?.error || activation?.status !== "active") {
          console.error("Paid owner checkout activation failed", activationError || activation);
          throw new Error("Your restaurant was created, but subscription activation is pending. Please retry; do not make another payment.");
        }
        window.localStorage.removeItem("funtastik.paidOwnerCheckoutId");
        window.localStorage.removeItem("funtastik.pendingPaidRestaurantId");
        const successPanel = document.querySelector("[data-restaurant-success]");
        const successName = document.querySelector("[data-restaurant-name]");
        if (!successPanel || !successName) throw new Error("Restaurant was created, but the confirmation panel could not be displayed. Please contact support before trying again.");
        successName.textContent = name;
        setupForm.hidden = true;
        successPanel.hidden = false;
        const hint = setupForm.parentElement.querySelector(".hint");
        if (hint) hint.hidden = true;
        successPanel.dataset.restaurantId = restaurantId;
        window.dispatchEvent(new CustomEvent("funtastik:restaurant-created", { detail: { restaurantId, name } }));
      } catch (error) {
        message(setupForm, friendly(error));
      } finally {
        button.disabled = false; button.textContent = "Create restaurant profile";
      }
    });
  }

  document.querySelectorAll("[data-signout]").forEach((button) => button.addEventListener("click", async () => {
    if (client) await client.auth.signOut();
    window.location.href = "login.html";
  }));
  const guard = document.querySelector("[data-requires-session]");
  if (guard) {
    if (!client) { window.location.href = "login.html"; return; }
    client.auth.getSession().then(({ data, error }) => {
      if (error || !data.session) window.location.href = "login.html";
    });
  }
  const recoveryForm = document.querySelector('form[data-auth="update-password"]');
  if (recoveryForm && client) {
    client.auth.getSession().then(({ data, error }) => {
      if (error || !data.session) message(recoveryForm, "Open the password reset link from your email, or request a new one.");
    });
  }
})();