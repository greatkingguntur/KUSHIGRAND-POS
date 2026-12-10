(function () {
  const config = window.FUNTASTIK_SUPABASE_CONFIG || {};
  const configured = config.url && config.anonKey && !config.anonKey.startsWith("REPLACE_");
  const client = configured && window.supabase?.createClient
    ? window.supabase.createClient(config.url, config.anonKey, {
        auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
      })
    : null;
  const form = document.querySelector("[data-accept-invitation]");
  const notice = form?.querySelector("[data-message]");
  const invitationId = new URLSearchParams(window.location.search).get("invitation_id");
  const show = (text, kind = "error") => {
    if (!notice) return;
    notice.textContent = text;
    notice.dataset.kind = kind;
    notice.hidden = !text;
  };

  async function prepare() {
    if (!client) return show("Account services are not configured. Please contact support.");
    if (!invitationId || !/^[0-9a-f-]{36}$/i.test(invitationId)) {
      return show("This invitation link is incomplete. Ask the restaurant owner to send a new invitation.");
    }
    // Finish Supabase's email-link callback before checking the session. This
    // is important on mobile browsers where the redirect can race page startup.
    const { error: initError } = await client.auth.initialize();
    if (initError) return show("We could not verify this invitation link. Open the latest invitation email in the same browser and try again.");
    const { data, error } = await client.auth.getSession();
    if (error || !data.session) {
      return show("Open this page using the Accept Invitation button in your email. If the link has expired, ask the owner to resend it.");
    }
    const { data: userData, error: userError } = await client.auth.getUser();
    if (userError || !userData.user?.email_confirmed_at) {
      return show("Verify the invited email address before continuing.");
    }
    const invitedId = userData.user.user_metadata?.funtastik_invitation_id;
    if (invitedId && invitedId !== invitationId) {
      return show("This sign-in link does not match the invitation. Open the latest invitation email.");
    }
    const name = userData.user.user_metadata?.full_name || "";
    const nameInput = form.elements.namedItem("full_name");
    if (name && nameInput) nameInput.value = name;
  }

  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!client || !invitationId) return;
    const button = form.querySelector('button[type="submit"]');
    const values = Object.fromEntries(new FormData(form).entries());
    if (values.password !== values.confirm_password) return show("The passwords do not match.");
    button.disabled = true;
    button.textContent = "Activating account…";
    show("");
    try {
      // Re-read the persisted session at submit time; do not rely on a
      // possibly stale page-load snapshot after the user fills the form.
      const { data: sessionData, error: sessionError } = await client.auth.getSession();
      if (sessionError || !sessionData.session) {
        throw new Error("Your invitation sign-in has expired or was opened in a different browser. Reopen the latest invitation email in this same browser.");
      }
      const { data: userData, error: userError } = await client.auth.getUser();
      if (userError || !userData.user?.email_confirmed_at) {
        throw new Error("The invited email has not been verified in this browser session. Reopen the latest invitation email and complete its verification first.");
      }
      const { error: updateError } = await client.auth.updateUser({
        password: values.password,
        data: { full_name: values.full_name.trim(), mobile_number: values.mobile_number.trim() }
      });
      if (updateError) throw updateError;
      const { error: acceptError } = await client.rpc("accept_restaurant_staff_invitation", {
        p_invitation_id: invitationId
      });
      if (acceptError) throw acceptError;
      show("Invitation accepted. Your staff account is active. You can now sign in to your assigned POS.", "success");
      form.reset();
      window.setTimeout(() => { window.location.href = "login.html"; }, 1600);
    } catch (error) {
      show(error?.message || "Unable to accept this invitation. Ask the restaurant owner to resend it.");
    } finally {
      button.disabled = false;
      button.textContent = "Accept invitation";
    }
  });
  prepare();
})();
