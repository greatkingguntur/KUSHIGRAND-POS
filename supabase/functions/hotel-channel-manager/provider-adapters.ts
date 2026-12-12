// Provider adapter contracts for the HCM-PR4 server integration layer.
// Provider API calls are deliberately not simulated: each provider needs approved
// partner endpoints, credentials and sandbox access before its driver can be enabled.

export type ChannelProvider = "booking_com" | "expedia" | "agoda";
export type ConnectionMode = "mock" | "sandbox" | "live";
export type ProviderOperation =
  | "health_check" | "reservation_pull" | "availability_push"
  | "rate_push" | "cancellation_push" | "modification_push";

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
  [key: string]: unknown;
}

export interface ProviderContext {
  connectionId: string;
  externalPropertyId: string;
  mode: Exclude<ConnectionMode, "mock">;
  credentials: ProviderCredentials;
}

export interface ProviderResult<T = Record<string, unknown>> {
  ok: boolean;
  provider: ChannelProvider;
  operation: ProviderOperation;
  requestId?: string;
  data?: T;
  error?: { category: ProviderErrorCategory; code?: string; message: string; retryable: boolean };
}

export interface ProviderAdapter {
  provider: ChannelProvider;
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
