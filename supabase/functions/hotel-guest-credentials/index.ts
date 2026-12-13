import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: cors });
const clean = (value: unknown, max: number) =>
  typeof value === "string" ? value.trim().slice(0, max) : "";
const html = (value: string) => {
  const entities: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
  return value.replace(/[&<>"']/g, c => entities[c] || c);
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return json(503, { error: "server_not_configured" });

  try {
    const body = await req.json();
    const slug = clean(body?.property, 160);
    const reference = clean(body?.booking_reference, 40).toUpperCase();
    const accessCode = clean(body?.access_code, 80).toUpperCase();
    if (slug.length < 2 || reference.length < 4 || !/^[A-F0-9]{16}$/.test(accessCode)) {
      return json(400, { error: "invalid_booking_credentials" });
    }

    const admin = createClient(url, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: hotel, error: hotelError } = await admin.from("hotel_properties")
      .select("id,display_name,public_booking_slug,is_active,public_booking_enabled")
      .ilike("public_booking_slug", slug).maybeSingle();
    if (hotelError) throw hotelError;
    if (!hotel || !hotel.is_active || !hotel.public_booking_enabled) {
      return json(404, { error: "booking_not_found" });
    }

    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(accessCode));
    const accessHash = [...new Uint8Array(digest)].map(v => v.toString(16).padStart(2, "0")).join("");
    const { data: reservation, error: reservationError } = await admin.from("hotel_reservations")
      .select("id,hotel_id,guest_id,reservation_number,check_in_date,check_out_date,guest_portal_access_hash")
      .eq("hotel_id", hotel.id).eq("reservation_number", reference)
      .eq("guest_portal_access_hash", accessHash).maybeSingle();
    if (reservationError) throw reservationError;
    if (!reservation) return json(404, { error: "booking_not_found" });

    const { data: guest, error: guestError } = await admin.from("hotel_guests")
      .select("full_name,email,phone").eq("hotel_id", hotel.id).eq("id", reservation.guest_id).maybeSingle();
    if (guestError) throw guestError;
    if (!guest) return json(404, { error: "guest_not_found" });

    const portalUrl = "https://funtastikpos.co.in/hotel-guest-portal.html?property=" +
      encodeURIComponent(String(hotel.public_booking_slug));
    const name = clean(guest.full_name, 160) || "Guest";
    const email = clean(guest.email, 254).toLowerCase();
    const phone = clean(guest.phone, 25);
    const sendEmail = body?.send_email === true;
    const sendSms = body?.send_sms === true;
    const delivery: Record<string, string> = { email: sendEmail ? "not_configured" : "off", sms: sendSms ? "not_configured" : "off" };

    const resendKey = Deno.env.get("RESEND_API_KEY");
    const fromEmail = Deno.env.get("RESEND_FROM_EMAIL");
    if (sendEmail && resendKey && fromEmail && /^\S+@\S+\.\S+$/.test(email)) {
      const subject = "Your " + hotel.display_name + " booking details";
      const textBody = [
        "Hello " + name + ",",
        "Your reservation at " + hotel.display_name + " is confirmed.",
        "Booking reference: " + reference,
        "Private access code: " + accessCode,
        "Check-in: " + reservation.check_in_date,
        "Check-out: " + reservation.check_out_date,
        "Guest portal: " + portalUrl,
        "Use your booking reference and private access code to manage your booking and access guest services.",
        "No online payment is available. Please settle your bill directly with the hotel.",
      ].join("\n\n");
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { "Authorization": "Bearer " + resendKey, "Content-Type": "application/json" },
        body: JSON.stringify({
          from: fromEmail,
          to: [email],
          subject,
          text: textBody,
          html: "<div style=\"font-family:Arial,sans-serif;line-height:1.6;color:#24344b\">" +
            "<h2>Your reservation is confirmed</h2><p>Hello " + html(name) + ",</p>" +
            "<p>Your stay at <strong>" + html(hotel.display_name) + "</strong> is confirmed.</p>" +
            "<p><strong>Booking reference:</strong> " + html(reference) + "<br>" +
            "<strong>Private access code:</strong> " + html(accessCode) + "<br>" +
            "<strong>Check-in:</strong> " + html(String(reservation.check_in_date)) + "<br>" +
            "<strong>Check-out:</strong> " + html(String(reservation.check_out_date)) + "</p>" +
            "<p><a href=\"" + html(portalUrl) + "\">Open your guest portal</a></p>" +
            "<p>Use both credentials to manage your booking and access guest services. No online payment is available; please pay the hotel directly.</p></div>",
        }),
      });
      delivery.email = response.ok ? "sent" : "failed";
    } else if (sendEmail && (!resendKey || !fromEmail)) {
      delivery.email = "not_configured";
    } else if (sendEmail) {
      delivery.email = "invalid_recipient";
    }

    const accountSid = Deno.env.get("TWILIO_ACCOUNT_SID");
    const authToken = Deno.env.get("TWILIO_AUTH_TOKEN");
    const fromNumber = Deno.env.get("TWILIO_FROM_NUMBER");
    if (sendSms && accountSid && authToken && fromNumber && phone) {
      const normalizedPhone = /^\+/.test(phone) ? phone : (/^\d{10}$/.test(phone) ? "+91" + phone : "+" + phone.replace(/\D/g, ""));
      const sms = "Booking confirmed at " + hotel.display_name + ". Ref: " + reference +
        ". Access code: " + accessCode + ". Guest portal: " + portalUrl;
      const form = new URLSearchParams({ To: normalizedPhone, From: fromNumber, Body: sms });
      const smsResponse = await fetch("https://api.twilio.com/2010-04-01/Accounts/" +
        encodeURIComponent(accountSid) + "/Messages.json", {
        method: "POST",
        headers: {
          "Authorization": "Basic " + btoa(accountSid + ":" + authToken),
          "Content-Type": "application/x-www-form-urlencoded",
        },
        body: form,
      });
      delivery.sms = smsResponse.ok ? "sent" : "failed";
    } else if (sendSms && accountSid && authToken && fromNumber && !phone) {
      delivery.sms = "invalid_recipient";
    } else if (sendSms && (!accountSid || !authToken || !fromNumber)) {
      delivery.sms = "not_configured";
    }

    return json(200, { delivered: delivery.email === "sent" || delivery.sms === "sent", delivery });
  } catch (error) {
    console.error("hotel-guest-credentials delivery failed", error);
    return json(500, { error: "credential_delivery_failed" });
  }
});
