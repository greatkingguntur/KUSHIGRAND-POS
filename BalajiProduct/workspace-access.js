(() => {
  "use strict";
  const normalize = role => {
    const name = String(role || "").trim().toLowerCase();
    return name === "waiter" ? "server" : name;
  };
  const key = uid => "funtastik.restaurant.v2." + uid;
  function remember(uid,id) {
    if (!uid || !id) return;
    localStorage.setItem(key(uid),id);
    sessionStorage.setItem(key(uid),id);
  }
  function selected(uid, rows) {
    const last = sessionStorage.getItem(key(uid)) || localStorage.getItem(key(uid));
    const match = rows.find(row => row.restaurant_id === last);
    if (!match && last) {
      sessionStorage.removeItem(key(uid));
      localStorage.removeItem(key(uid));
    }
    return match || (rows.length === 1 ? rows[0] : null);
  }
  function clearDrafts() {
    for (const k of Object.keys(sessionStorage)) {
      if (k.startsWith("funtastik.draft.")) sessionStorage.removeItem(k);
    }
  }
  function button(label, action) {
    const b = document.createElement("button");
    b.type = "button";
    b.textContent = label;
    b.onclick = action;
    return b;
  }
  function choose(uid, rows) {
    return new Promise(resolve => {
      const dialog = document.createElement("dialog");
      dialog.style.cssText = "padding:24px;border:0;border-radius:16px;max-width:min(440px,90vw)";
      const title = document.createElement("h2");
      title.textContent = "Choose a restaurant";
      dialog.append(title);
      for (const row of rows) {
        const name = row.restaurants?.name || row.restaurant_id;
        const b = button(name + " · " + normalize(row.role), () => {
          remember(uid,row.restaurant_id);
          dialog.close();
          dialog.remove();
          resolve(row);
        });
        b.style.cssText = "display:block;width:100%;padding:12px;margin:8px 0";
        dialog.append(b);
      }
      dialog.oncancel = e => e.preventDefault();
      dialog.append(button("Sign out", async () => {
        await window.FuntastikAccess.client.auth.signOut({scope:"local"});
        clearDrafts();
        location.replace("login.html");
      }));
      document.body.append(dialog);
      dialog.showModal();
    });
  }
  function watch(client, uid, row, expired) {
    let checking = false;
    let pending = false;
    let stopped = false;
    const end = () => {
      if (stopped) return;
      stopped = true;
      clearDrafts();
      expired();
    };
    async function check() {
      if (stopped) return;
      if (checking) { pending=true; return; }
      checking = true;
      try {
        const {data,error} = await client.auth.getUser();
        if (error || data?.user?.id !== uid || !data.user.email_confirmed_at) return end();
        const sessions = await client.rpc("my_pos_sessions");
        // Rolling upgrades can publish Pages before the additive migration.
        if (sessions.error && sessions.error.code !== "PGRST202") return end();
        if (!sessions.error && !sessions.data?.some(s => s.current_device)) return end();
        const result = await client.from("restaurant_memberships")
          .select("restaurant_id,role,restaurants!inner(status)").eq("user_id",uid)
          .eq("restaurant_id",row.restaurant_id).eq("status","active").eq("restaurants.status","active");
        if (result.error || !result.data?.some(m => m.restaurant_id === row.restaurant_id &&
            normalize(m.role) === normalize(row.role))) end();
      } catch { end(); }
      finally { checking = false; if(pending){pending=false;void check();} }
    }
    client.auth.onAuthStateChange?.((event, session) => {
      if (event === "SIGNED_OUT" || (session && session.user.id !== uid)) end();
    });
    const channel = client.channel?.("access-" + uid);
    channel?.on("postgres_changes",{event:"INSERT",schema:"public",table:"pos_access_signals",
      filter:"user_id=eq."+uid},check).subscribe();
    const timer = setInterval(check,30000);
    window.addEventListener("focus",check);
    window.addEventListener("online",check);
    window.addEventListener("pageshow",e => { if (e.persisted) check(); });
    return () => {
      stopped = true;
      clearInterval(timer);
      window.removeEventListener("focus",check);
      window.removeEventListener("online",check);
      if (channel) client.removeChannel(channel);
    };
  }
  async function enter(client,user,rows) {
    if (!user?.id || !user.email_confirmed_at) throw Error("Verify your email before continuing.");
    window.FuntastikAccess.client = client;
    const uid = user.id;
    const eligible = (rows || []).filter(m => m.restaurant_id && (!m.restaurants?.status || m.restaurants.status === "active"));
    if (!eligible.length) return null;
    const row = selected(uid,eligible) || await choose(uid,eligible);
    remember(uid,row.restaurant_id);
    if (!document.getElementById("workspace-access-tools")) {
      const bar = document.createElement("div");
      bar.id = "workspace-access-tools";
      bar.style.cssText = "display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:center;padding:8px;background:#f2f6fa;color:#16344b;font:14px system-ui";
      bar.append(document.createTextNode((row.restaurants?.name || "Restaurant") + " · " + normalize(row.role)));
      if (eligible.length>1) bar.append(button("Switch restaurant", async () => {
        await choose(uid,eligible);
        location.reload();
      }));
      bar.append(button("Active sessions", async () => {
        const {data,error} = await client.rpc("my_pos_sessions");
        if (error) return alert("Session details unavailable. Try again later.");
        alert(data.map(s => (s.current_device ? "This session" : "Other session") + " · " +
          new Date(s.started_at).toLocaleString()).join("\n") || "No active sessions");
      }));
      bar.append(button("Sign out all devices",async () => {
        if (!confirm("End all sessions for this account?")) return;
        const {error} = await client.auth.signOut({scope:"global"});
        if (error) return alert("Global sign-out failed. Please retry online.");
        clearDrafts();
        location.replace("login.html");
      }));
      document.body.prepend(bar);
      watch(client,uid,row,async () => {
        document.body.replaceChildren(document.createTextNode("Access changed. Sign in again."));
        try { await client.auth.signOut({scope:"local"}); }
        finally { location.replace("login.html?expired=1"); }
      });
    }
    return row;
  }
  window.FuntastikAccess = {enter, selected, normalize, remember, clearDrafts, watch};
})();
