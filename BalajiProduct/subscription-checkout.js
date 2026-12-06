(function () {
  const section = document.querySelector("[data-subscription-checkout]");
  if (!section) return;

  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const form = section.querySelector("[data-subscription-form]");
  const restaurant = form?.elements.namedItem("restaurant_id");
  const plan = form?.elements.namedItem("plan_id");
  const period = form?.elements.namedItem("billing_period");
  const price = section.querySelector("[data-plan-price]");
  const message = section.querySelector("[data-payment-message]");
  const button = form?.querySelector('button[type="submit"]');
  let client;
  let plans = [];

  const say = (value, kind = "error") => {
    if (!message) return;
    message.textContent = value;
    message.dataset.kind = kind;
    message.hidden = !value;
  };
  const setLoading = (loading, label) => {
    if (!button) return;
    button.disabled = loading;
    button.textContent = label;
  };
  const money = (paise) => new Intl.NumberFormat("en-IN", {
    style: "currency", currency: "INR", maximumFractionDigits: 2
  }).format(Number(paise) / 100);
  const escapeHtml = (value) => String(value ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[c]));
  const selectedPlan = () => plans.find((item) => item.id === plan?.value);

  const updatePrice = () => {
    const selected = selectedPlan();
    if (!selected || !price || !period) return;
    if (period.value === "trial") {
      price.textContent = money(selected.trial_price_paise) + " for " +
        selected.trial_days + " days (paid trial)";
      return;
    }
    const amount = period.value === "monthly"
      ? selected.monthly_price_paise : selected.annual_price_paise;
    price.textContent = money(amount) + " / " +
      (period.value === "annual" ? "year (2 months free)" : "month");
  };

  async function invoke(body) {
    const { data, error } = await client.functions.invoke("razorpay-subscriptions", { body });
    if (error) {
      const detail = error.context?.json?.().catch?.(() => null);
      if (detail) {
        const payload = await detail;
        throw new Error(payload?.error || error.message || "Subscription service request failed.");
      }
      throw new Error(error.message || "Subscription service request failed.");
    }
    if (!data || data.error) throw new Error(data?.error || "Subscription service returned an empty response.");
    return data;
  }

  async function init() {
    // Keep the checkout visible: a failed API request must never silently remove
    // the only way for an owner to continue setup.
    section.hidden = false;
    say("Loading subscription plans…", "success");
    setLoading(true, "Loading subscription plans…");

    try {
      if (!config.url || !config.anonKey || !window.supabase?.createClient) {
        throw new Error("Account services are not configured on this website. Please contact support@funtastikpos.co.in.");
      }
      if (!client) {
        client = window.supabase.createClient(config.url, config.anonKey, {
          auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
        });
      }
      const { data: sessionData, error: sessionError } = await client.auth.getSession();
      if (sessionError) throw sessionError;
      if (!sessionData?.session) {
        throw new Error("Your login session has expired. Please log in again, then return to restaurant setup.");
      }

      const data = await invoke({ action: "plans" });
      const memberships = Array.isArray(data.restaurants) ? data.restaurants : [];
      const activeRestaurants = memberships.filter((membership) => {
        const linked = Array.isArray(membership.restaurants)
          ? membership.restaurants[0] : membership.restaurants;
        return membership.status === "active" && linked?.status === "active";
      });
      plans = Array.isArray(data.plans) ? data.plans : [];

      if (!activeRestaurants.length) {
        const hasMembership = memberships.length > 0;
        throw new Error(hasMembership
          ? "Your restaurant profile exists, but it is not active in the subscription service yet. Please contact support@funtastikpos.co.in; do not create another restaurant."
          : "No restaurant profile was found for this owner account. Please sign out and log in with the account used to create your restaurant.");
      }
      if (!plans.length) {
        throw new Error("Subscription plans are not available from the server yet. Please contact support@funtastikpos.co.in; do not make a payment.");
      }

      restaurant.innerHTML = activeRestaurants.map((membership) => {
        const linked = Array.isArray(membership.restaurants)
          ? membership.restaurants[0] : membership.restaurants;
        return '<option value="' + escapeHtml(membership.restaurant_id) + '">' +
          escapeHtml(linked?.name || "Your restaurant") + "</option>";
      }).join("");
      plan.innerHTML = plans.map((item) =>
        '<option value="' + escapeHtml(item.id) + '">' +
        escapeHtml(item.name) + "</option>"
      ).join("");
      updatePrice();
      say("", "success");
      setLoading(false, "Continue to secure payment");
    } catch (error) {
      console.error("Subscription checkout initialization failed:", error);
      say((error?.message || "Unable to load subscription plans.") +
        " If this continues, contact support@funtastikpos.co.in. Do not pay again or create another restaurant.");
      setLoading(true, "Payment temporarily unavailable");
    }
  }

  plan?.addEventListener("change", updatePrice);
  period?.addEventListener("change", updatePrice);

  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!client || !restaurant?.value || !plan?.value) {
      say("Subscription details are not ready. Refresh this page and wait for the plans to load.");
      return;
    }
    setLoading(true, "Preparing secure checkout…");
    say("");
    try {
      if (!window.Razorpay) throw new Error("Razorpay Checkout could not load. Refresh the page and try again.");
      const selectedPeriod = period.value;
      const order = await invoke({
        action: "create_order",
        restaurant_id: restaurant.value,
        plan_id: plan.value,
        billing_period: selectedPeriod
      });
      const checkout = new window.Razorpay({
        key: order.key_id,
        amount: order.amount,
        currency: order.currency || "INR",
        name: "Funtastik POS",
        description: selectedPeriod === "trial"
          ? "Funtastik POS · 7-day paid trial"
          : "Restaurant subscription · " + selectedPeriod,
        order_id: order.order_id,
        handler: async (response) => {
          setLoading(true, "Verifying payment…");
          try {
            const verified = await invoke({
              action: "verify_payment",
              order_id: response.razorpay_order_id,
              payment_id: response.razorpay_payment_id,
              signature: response.razorpay_signature
            });
            say(selectedPeriod === "trial"
              ? "₹39 payment verified. Your 7-day paid trial is active."
              : "Payment verified. Your subscription is active and POS access is enabled.", "success");
            setLoading(false, "Subscription activated");
            window.setTimeout(() => { window.location.href = "app/"; }, 1800);
          } catch (error) {
            say("Your payment was submitted, but verification is still pending. Do not pay again. " +
              (error?.message || "Refresh this page shortly or contact support."));
            setLoading(false, "Check payment status");
          }
        },
        modal: {
          ondismiss: () => setLoading(false, "Continue to secure payment")
        },
        theme: { color: "#d4a84f" }
      });
      checkout.on("payment.failed", (event) => {
        say(event?.error?.description || "Payment was not completed. You can retry safely.");
        setLoading(false, "Continue to secure payment");
      });
      checkout.open();
      setLoading(false, "Continue to secure payment");
    } catch (error) {
      say(error?.message || "Unable to start payment. Please try again.");
      setLoading(false, "Continue to secure payment");
    }
  });

  window.addEventListener("funtastik:restaurant-created", init);
  init();
})();