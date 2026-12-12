// DM-PR5 Zomato adapter boundary. Bind only to the official, approved Zomato POS
// specification supplied to Funtastik during partner onboarding. No guessed wire contract.
export type ZomatoJson = Record<string, unknown>;
export type ZomatoCanonicalItem = {
  provider_item_id: string;
  provider_variant_id: string;
  quantity: number;
  unit_price_paise: number;
  modifiers: Array<{ provider_modifier_id: string; quantity: number }>;
  notes: string;
};
export type ZomatoCanonicalOrder = {
  provider_order_id: string;
  provider_order_code: string | null;
  customer_name: string;
  customer_phone: string;
  customer_email: string | null;
  delivery_address: ZomatoJson;
  items: ZomatoCanonicalItem[];
  subtotal_paise: number;
  tax_paise: number;
  discount_paise: number;
  status: string;
};
export type ZomatoFieldMap = {
  orderId: string; orderCode?: string; customerName?: string; customerPhone?: string;
  customerEmail?: string; address: string; items: string; subtotalPaise: string;
  taxPaise?: string; discountPaise?: string; status: string;
  itemId: string; variantId?: string; quantity: string; unitPricePaise: string;
  modifiers?: string; modifierId?: string; modifierQuantity?: string; notes?: string;
};
function atPath(root: unknown, path: string): unknown {
  if (!path || path.split(".").some((p) => !p || ["__proto__", "constructor", "prototype"].includes(p))) {
    throw new Error("zomato_field_map_invalid");
  }
  return path.split(".").reduce<unknown>((v, k) =>
    v && typeof v === "object" ? (v as ZomatoJson)[k] : undefined, root);
}
function requiredString(root: unknown, path: string): string {
  const value = atPath(root, path);
  if (typeof value !== "string" || !value.trim()) throw new Error("zomato_required_field_missing");
  return value.trim();
}
function integer(root: unknown, path: string, optional = false): number {
  const value = atPath(root, path);
  if (optional && value == null) return 0;
  const n = typeof value === "number" ? value : Number(value);
  if (!Number.isSafeInteger(n) || n < 0) throw new Error("zomato_invalid_amount_or_quantity");
  return n;
}
export function normalizeZomatoOrder(payload: ZomatoJson, map: ZomatoFieldMap): ZomatoCanonicalOrder {
  const address = atPath(payload, map.address);
  const rawItems = atPath(payload, map.items);
  if (!address || typeof address !== "object" || Array.isArray(address) ||
      !Array.isArray(rawItems) || rawItems.length < 1 || rawItems.length > 100) {
    throw new Error("zomato_order_shape_invalid");
  }
  const items = rawItems.map((raw) => {
    const id = requiredString(raw, map.itemId);
    const quantity = integer(raw, map.quantity);
    const price = integer(raw, map.unitPricePaise);
    if (quantity < 1 || quantity > 10000) throw new Error("zomato_invalid_item_quantity");
    const rawModifiers = map.modifiers ? atPath(raw, map.modifiers) : [];
    if (rawModifiers != null && !Array.isArray(rawModifiers)) throw new Error("zomato_modifier_shape_invalid");
    const modifiers = (rawModifiers || []).map((modifier: unknown) => {
      if (!map.modifierId) throw new Error("zomato_modifier_map_incomplete");
      return { provider_modifier_id: requiredString(modifier, map.modifierId),
        quantity: map.modifierQuantity ? integer(modifier, map.modifierQuantity) : 1 };
    });
    return { provider_item_id: id, provider_variant_id: map.variantId ? String(atPath(raw, map.variantId) ?? "") : "",
      quantity, unit_price_paise: price, modifiers,
      notes: map.notes ? String(atPath(raw, map.notes) ?? "") : "" };
  });
  return {
    provider_order_id: requiredString(payload, map.orderId),
    provider_order_code: map.orderCode ? String(atPath(payload, map.orderCode) ?? "") || null : null,
    customer_name: map.customerName ? String(atPath(payload, map.customerName) ?? "Marketplace customer") : "Marketplace customer",
    customer_phone: map.customerPhone ? String(atPath(payload, map.customerPhone) ?? "Not provided") : "Not provided",
    customer_email: map.customerEmail ? String(atPath(payload, map.customerEmail) ?? "") || null : null,
    delivery_address: address as ZomatoJson, items,
    subtotal_paise: integer(payload, map.subtotalPaise),
    tax_paise: map.taxPaise ? integer(payload, map.taxPaise, true) : 0,
    discount_paise: map.discountPaise ? integer(payload, map.discountPaise, true) : 0,
    status: requiredString(payload, map.status),
  };
}
export function assertZomatoLiveReadiness(input: {
  partnerApproved: boolean; officialSpecLoaded: boolean; ndaExecuted: boolean;
  vendorOnboardingAccepted: boolean; sandboxVerified: boolean; productionCredentialsVerified: boolean;
  webhookContractVerified: boolean; featureDemoAccepted: boolean; legalAgreementExecuted: boolean;
  pilotAccepted: boolean; externalAccountReference: string | null;
}): void {
  if (!input.partnerApproved || !input.officialSpecLoaded || !input.ndaExecuted ||
      !input.vendorOnboardingAccepted || !input.sandboxVerified || !input.productionCredentialsVerified ||
      !input.webhookContractVerified || !input.featureDemoAccepted || !input.legalAgreementExecuted ||
      !input.pilotAccepted || !input.externalAccountReference?.trim()) {
    throw new Error("zomato_partner_onboarding_incomplete");
  }
}
export interface ZomatoAuthorizedTransport { request<T>(approvedOperation: string, payload: ZomatoJson): Promise<T>; }
export async function callZomatoOperation<T>(
  transport: ZomatoAuthorizedTransport, approvedOperation: string, payload: ZomatoJson,
): Promise<T> {
  if (!/^[a-z][a-z0-9_.-]{1,100}$/.test(approvedOperation)) throw new Error("zomato_operation_not_approved");
  return await transport.request<T>(approvedOperation, payload);
}
// Zomato webhook authentication is intentionally a contract interface. The official
// signature headers/algorithm must be supplied by Zomato; do not reuse a guessed HMAC scheme.
export interface ZomatoWebhookVerifier {
  verify(rawBody: string, headers: Headers, officialContract: ZomatoJson): Promise<boolean>;
}
