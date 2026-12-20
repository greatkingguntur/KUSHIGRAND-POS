(function () {
  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const configured = config.url && config.anonKey && !config.anonKey.startsWith("REPLACE_");
  const client = configured && window.supabase?.createClient
    ? window.supabase.createClient(config.url, config.anonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
      })
    : null;
  const form = document.querySelector("[data-staff-invite]");
  const restaurantSelect = form?.elements.namedItem("restaurant_id");
  const notice = form?.querySelector("[data-message]");
  const show = (text, kind = "error") => {
    notice.textContent = text;
    notice.dataset.kind = kind;
    notice.hidden = !text;
  };

  async function loadRestaurants() {
    if (!client) return show("Account services are not configured. Please contact support.");
    const { data: session, error: sessionError } = await client.auth.getSession();
    if (sessionError || !session.session) {
      window.location.replace("login.html");
      return;
    }
    const { data: memberships, error } = await client.from("restaurant_memberships")
      .select("restaurant_id,role,restaurants(id,name,status)")
      .eq("user_id", session.session.user.id)
      .eq("status", "active")
      .in("role", ["owner", "manager"]);
    if (error) return show("Could not load your restaurants. Please refresh and try again.");
    const restaurants = (memberships || [])
      .map((row) => row.restaurants)
      .filter((restaurant) => restaurant && restaurant.status === "active");
    if (!restaurants.length) return show("Only an active restaurant owner or manager can send staff invitations.");
    restaurantSelect.replaceChildren(...restaurants.map((restaurant) => {
      const option = document.createElement("option");
      option.value = restaurant.id;
      option.textContent = restaurant.name;
      return option;
    }));
    const selected=FuntastikAccess.selected(session.session.user.id,memberships||[]);
    if(restaurants.length>1) restaurantSelect.value=selected?.restaurant_id||"";
  }

  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!client || !restaurantSelect?.value) return;
    const button = form.querySelector('button[type="submit"]');
    const values = Object.fromEntries(new FormData(form).entries());
    button.disabled = true;
    button.textContent = "Sending invitation…";
    show("");
    try {
      const { data, error } = await client.functions.invoke("invite-staff", {
        body: {
          restaurant_id: values.restaurant_id,
          email: values.email.trim().toLowerCase(),
          role: values.role,
          permissions: {},
        },
      });
      if (error) throw error;
      if (data?.error) throw new Error(data.error === "existing_user_invitation_email_not_configured"
        ? "This email already has a Funtastik account. Configure the Resend API key for existing-account invitations, then retry."
        : data.error);
      show("Invitation sent. The staff member must open the email and accept it within 7 days.", "success");
      form.elements.namedItem("email").value = "";
    } catch (error) {
      show(error?.message || "Unable to send the invitation.");
    } finally {
      button.disabled = false;
      button.textContent = "Send invitation";
    }
  });
  loadRestaurants();
})();
