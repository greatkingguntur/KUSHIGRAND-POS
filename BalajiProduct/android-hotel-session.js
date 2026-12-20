// Only installed in the native Hotel detail view. Browser sessions stay independent.
(() => {
  const params = new URLSearchParams(location.search);
  if (params.get("androidHotel") !== "1" || window.top !== window ||
      location.origin !== "https://funtastikpos.co.in" || !window.supabase?.createClient) return;

  const sdk = window.supabase;
  const project = "https://fviuwzfjaajlcpmucoct.supabase.co";
  let current, ready;
  const connected = new Promise(resolve => { ready = resolve; });
  Object.defineProperty(window, "bindHotelSession", {
    value(next) {
      if (!next?.token || !next.user?.id || !next.restaurant || !next.hotel ||
          next.hotel !== params.get("hotel_id")) return false;
      if (current && (current.user.id !== next.user.id || current.restaurant !== next.restaurant)) return false;
      current = next;
      ready();
      return true;
    }
  });

  // Reuse the app's token provider. Do not start another GoTrue client, read a
  // previous browser login or rotate the native refresh token.
  window.supabase = {...sdk, createClient(url, key) {
    if (url !== project) throw Error("Hotel project mismatch");
    const client = sdk.createClient(url, key, {
      accessToken: async () => { await connected; return current.token; },
      auth: {persistSession:false, detectSessionInUrl:false, autoRefreshToken:false}
    });
    const auth = {
      async getSession() {
        await connected;
        return {data:{session:{user:current.user}}, error:null};
      }
    };
    return new Proxy(client, {get(target, name) {
      if (name === "auth") return auth;
      if (name === "from") return table => {
        const query = target.from(table);
        const select = query.select.bind(query);
        query.select = (...args) => {
          if (!current) throw Error("Hotel session unavailable");
          const rows = select(...args);
          if (table === "restaurant_memberships") return rows.eq("restaurant_id",current.restaurant);
          if (table === "hotel_properties") return rows.eq("restaurant_id",current.restaurant).eq("id",current.hotel);
          if (["hotel_guest_checkout_requests","hotel_guest_feedback"].includes(table)) return rows.eq("hotel_id",current.hotel);
          return rows;
        };
        return query;
      };
      const value = Reflect.get(target,name,target);
      return typeof value === "function" ? value.bind(target) : value;
    }});
  }};
  document.addEventListener("DOMContentLoaded", () => {
    document.querySelectorAll("#logout,#signOut,a[href='login.html']").forEach(node => { node.hidden=true; node.style.display="none"; });
  });
})();
