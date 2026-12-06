(function () {
  const container = document.querySelector("[data-pricing-plans]");
  const status = document.querySelector("[data-pricing-status]");
  if (!container || !status) return;

  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const money = (paise) => new Intl.NumberFormat("en-IN", {
    style: "currency", currency: "INR", maximumFractionDigits: 0
  }).format(Number(paise) / 100);
  const safeText = (value) => String(value ?? "").replace(/[<>]/g, "");
  const featureList = (plan) => {
    const features = plan.features && typeof plan.features === "object" ? plan.features : {};
    const entries = Object.entries(features)
      .filter(([, enabled]) => enabled === true || (typeof enabled === "string" && enabled.trim()))
      .map(([key, value]) => typeof value === "string" ? value : key.replace(/_/g, " "));
    const limits = [];
    if (Number.isInteger(plan.max_devices)) limits.push(`Up to ${plan.max_devices} devices`);
    if (Number.isInteger(plan.max_staff)) limits.push(`Up to ${plan.max_staff} staff`);
    return [...entries, ...limits];
  };
  const render = (plans) => {
    container.replaceChildren();
    for (const plan of plans) {
      const article = document.createElement("article");
      article.className = "plan";
      const heading = document.createElement("h2");
      heading.textContent = safeText(plan.name);
      const description = document.createElement("p");
      description.className = "description";
      description.textContent = safeText(plan.description);
      const monthly = document.createElement("div");
      monthly.className = "price";
      monthly.textContent = money(plan.monthly_price_paise);
      const period = document.createElement("div");
      period.className = "period";
      period.textContent = "per outlet / month";
      const annual = document.createElement("div");
      annual.className = "annual";
      annual.textContent = money(plan.annual_price_paise) + " yearly · 2 months free";
      const trial = document.createElement("div");
      trial.className = "trial";
      trial.textContent = Number(plan.trial_days) > 0 && Number.isFinite(Number(plan.trial_price_paise))
        ? Number(plan.trial_price_paise) === 3900 && Number(plan.trial_days) === 7
          ? "7-day paid trial: " + money(plan.trial_price_paise)
          : Number(plan.trial_days) + "-day paid trial: " + money(plan.trial_price_paise)
        : "Trial not currently available";
      const list = document.createElement("ul");
      for (const feature of featureList(plan)) {
        const item = document.createElement("li");
        item.textContent = safeText(feature);
        list.append(item);
      }
      const link = document.createElement("a");
      link.className = "cta";
      link.href = "signup.html?plan=" + encodeURIComponent(plan.code);
      link.textContent = "Get " + safeText(plan.name);
      article.append(heading, description, monthly, period, annual, trial, list, link);
      container.append(article);
    }
    status.hidden = true;
  };

  async function load() {
    if (!config.url || !config.anonKey) {
      status.textContent = "Subscription plans are temporarily unavailable. Please contact support.";
      return;
    }
    try {
      const endpoint = config.url.replace(/\/$/, "") + "/functions/v1/public-subscription-plans";
      const response = await fetch(endpoint, {
        method: "GET",
        headers: { apikey: config.anonKey, Accept: "application/json" },
        credentials: "omit",
      });
      if (!response.ok) throw new Error("plan_service_unavailable");
      const payload = await response.json();
      const plans = Array.isArray(payload.plans) ? payload.plans : [];
      if (!plans.length) throw new Error("no_active_plans");
      render(plans);
    } catch (error) {
      console.error("Unable to load public subscription plans", error);
      status.textContent = "We couldn't load subscription plans right now. Please refresh or contact support@funtastikpos.co.in.";
    }
  }
  load();
})();