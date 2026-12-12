// Provider adapter contracts for the HCM-PR4 server integration layer.
// Provider API calls are deliberately not simulated: each provider needs approved
// partner endpoints, credentials and sandbox access before its driver can be enabled.

export type ChannelProvider = "booking_com" | "expedia" | "agoda";
export type DeliveryProvider = "swiggy" | "zomato" | "funtastik_direct";
export type UnifiedProvider = ChannelProvider | DeliveryProvider;
export type ProviderDomain = "hotel" | "delivery";
export type ConnectionMode = "mock" | "sandbox" | "live";
export type ProviderOperation =
  | "health_check" | "reservation_pull" | "availability_push"
  | "rate_push" | "cancellation_push" | "modification_push"
  | "order_import" | "order_accept" | "order_reject" | "order_status_push" | "menu_sync";

export type ProviderErrorCategory =
  | "authentication" | "authorization" | "validation" | "rate_limit"
  | "timeout" | "provider_unavailable" | "mapping" | "unknown";

export interface ProviderCredentials {
  access_token?: string;
  refresh_token?: string;
  client_id?: string;
  client_secret?: string;
  api_key?: string;
  username?: string;
  password?: string;
  webhook_secret?: string;
  [key: string]: unknown;
}

export interface ProviderContext {
  connectionId: string;
  tenantKind?: "hotel" | "restaurant";
  tenantId?: string;
  outletId?: string;
  eventVersion?: number;
  domain?: ProviderDomain;
  externalPropertyId: string;
  mode: Exclude<ConnectionMode, "mock">;
  credentials: ProviderCredentials;
}

export interface ProviderResult<T = Record<string, unknown>> {
  ok: boolean;
  provider: UnifiedProvider;
  operation: ProviderOperation;
  requestId?: string;
  data?: T;
  error?: { category: ProviderErrorCategory; code?: string; message: string; retryable: boolean };
}

export interface ProviderAdapter {
  provider: UnifiedProvider;
  domain?: ProviderDomain;
  validateCredentials(credentials: ProviderCredentials): void;
  execute<T = Record<string, unknown>>(
    operation: ProviderOperation,
    context: ProviderContext,
    payload?: Record<string, unknown>,
  ): Promise<ProviderResult<T>>;
}

export const providerDefinitions: Record<ChannelProvider, {
  label: string;
  credentialFields: readonly string[];
  authorizationRequired: true;
  sandboxCertificationRequired: true;
}> = {
  booking_com: {
    label: "Booking.com",
    credentialFields: ["client_id", "client_secret", "access_token", "refresh_token", "external_property_id"],
    authorizationRequired: true,
    sandboxCertificationRequired: true,
  },
  expedia: {
    label: "Expedia",
    credentialFields: ["api_key", "username", "password", "access_token", "external_property_id"],
    authorizationRequired: true,
    sandboxCertificationRequired: true,
  },
  agoda: {
    label: "Agoda",
    credentialFields: ["client_id", "client_secret", "api_key", "access_token", "external_property_id"],
    authorizationRequired: true,
    sandboxCertificationRequired: true,
  },
};

export function normalizeProviderError(status: number, code?: string, message?: string) {
  if (status === 401) return { category: "authentication" as const, retryable: false };
  if (status === 403) return { category: "authorization" as const, retryable: false };
  if (status === 400 || status === 422) return { category: "validation" as const, retryable: false };
  if (status === 429) return { category: "rate_limit" as const, retryable: true };
  if (status === 408) return { category: "timeout" as const, retryable: true };
  if (status >= 500) return { category: "provider_unavailable" as const, retryable: true };
  return { category: "unknown" as const, retryable: false };
}

export function canActivateLive(input: {
  authorizationStatus: string;
  sandboxStatus: string;
  hasEncryptedCredentials: boolean;
  authorizationExpiresAt?: string | null;
  now?: number;
}) {
  const now = input.now ?? Date.now();
  const notExpired = !input.authorizationExpiresAt || Date.parse(input.authorizationExpiresAt) > now;
  return input.authorizationStatus === "authorized"
    && input.sandboxStatus === "passed"
    && input.hasEncryptedCredentials
    && notExpired;
}


// Delivery providers extend the existing HCM adapter contract; they do not create a second adapter framework.
export const deliveryProviderDefinitions: Record<DeliveryProvider, {
  label: string;
  credentialFields: readonly string[];
  authorizationRequired: boolean;
  sandboxCertificationRequired: boolean;
  liveActivationAllowed: boolean;
}> = {
  swiggy: {
    label: "Swiggy",
    credentialFields: ["partner_client_id", "partner_client_secret", "webhook_secret", "external_outlet_reference"],
    authorizationRequired: true,
    sandboxCertificationRequired: true,
    liveActivationAllowed: false,
  },
  zomato: {
    label: "Zomato",
    credentialFields: ["partner_client_id", "partner_client_secret", "webhook_secret", "external_outlet_reference"],
    authorizationRequired: true,
    sandboxCertificationRequired: true,
    liveActivationAllowed: false,
  },
  funtastik_direct: {
    label: "Funtastik Direct",
    credentialFields: ["webhook_secret"],
    authorizationRequired: false,
    sandboxCertificationRequired: false,
    liveActivationAllowed: true,
  },
};

export class MockDeliveryAdapter implements ProviderAdapter {
  readonly domain = "delivery" as const;
  constructor(readonly provider: DeliveryProvider) {}

  validateCredentials(credentials: ProviderCredentials) {
    if (this.provider === "funtastik_direct" && !credentials.webhook_secret) {
      throw new Error("Funtastik Direct requires a server-managed webhook secret.");
    }
    if (this.provider !== "funtastik_direct") {
      throw new Error("Swiggy/Zomato credentials require approved partner authorization and sandbox certification.");
    }
  }

  async execute<T = Record<string, unknown>>(
    operation: ProviderOperation,
    context: ProviderContext,
    payload: Record<string, unknown> = {},
  ): Promise<ProviderResult<T>> {
    if (context.domain !== "delivery" || context.mode !== "sandbox" || context.connectionId.length === 0) {
      return {
        ok: false, provider: this.provider, operation,
        error: { category: "authorization", code: "mock_only", message: "Mock adapter cannot perform live provider calls.", retryable: false },
      };
    }
    return {
      ok: true, provider: this.provider, operation,
      data: { accepted: true, simulated: true, event_version: context.eventVersion ?? 1, payload } as T,
    };
  }
}

export function canActivateDeliveryLive(input: {
  provider: DeliveryProvider;
  authorizationStatus: string;
  sandboxStatus: string;
  hasEncryptedCredentials: boolean;
}) {
  if (input.provider === "funtastik_direct") return input.hasEncryptedCredentials;
  return input.authorizationStatus === "authorized"
    && input.sandboxStatus === "passed"
    && input.hasEncryptedCredentials;
}
