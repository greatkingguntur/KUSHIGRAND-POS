// Shared provider contracts used by Hotel Channel Manager and Delivery Management.
// Swiggy/Zomato production drivers remain gated on approved partner documentation and sandbox access.
export type IntegrationDomain = "hotel" | "delivery";
export type DeliveryProvider = "swiggy" | "zomato" | "funtastik_direct";
export type HotelProvider = "booking_com" | "expedia" | "agoda";
export type IntegrationProvider = DeliveryProvider | HotelProvider;
export type IntegrationOperation = "health_check" | "order_import" | "order_accept" | "order_reject" | "order_status_push" | "menu_sync" | "availability_sync" | "reservation_pull" | "rate_push" | "cancellation_push" | "modification_push";
export type IntegrationErrorCategory = "authentication" | "authorization" | "validation" | "rate_limit" | "timeout" | "provider_unavailable" | "mapping" | "circuit_open" | "unknown";
export interface IntegrationCredentials { access_token?: string; refresh_token?: string; client_id?: string; client_secret?: string; api_key?: string; webhook_secret?: string; username?: string; password?: string; [key:string]:unknown; }
export interface IntegrationContext { domain:IntegrationDomain; tenantId:string; outletId?:string; connectionId:string; provider:IntegrationProvider; mode:"sandbox"|"live"; credentials:IntegrationCredentials; eventVersion:number; }
export interface IntegrationResult<T=Record<string,unknown>> { ok:boolean; provider:IntegrationProvider; operation:IntegrationOperation; requestId?:string; data?:T; error?:{category:IntegrationErrorCategory;code?:string;message:string;retryable:boolean}; }
export interface IntegrationAdapter { readonly provider:IntegrationProvider; readonly domain:IntegrationDomain; validateCredentials(credentials:IntegrationCredentials):void; execute<T=Record<string,unknown>>(operation:IntegrationOperation,context:IntegrationContext,payload?:Record<string,unknown>):Promise<IntegrationResult<T>>; }
export const deliveryProviderDefinitions = {
 swiggy:{label:"Swiggy",credentialFields:["partner_client_id","partner_client_secret","webhook_secret","outlet_reference"],authorizationRequired:true,sandboxRequired:true,liveActivationAllowed:false},
 zomato:{label:"Zomato",credentialFields:["partner_client_id","partner_client_secret","webhook_secret","outlet_reference"],authorizationRequired:true,sandboxRequired:true,liveActivationAllowed:false},
 funtastik_direct:{label:"Funtastik Direct",credentialFields:["webhook_secret"],authorizationRequired:false,sandboxRequired:false,liveActivationAllowed:true}
} as const;
export class MockDeliveryAdapter implements IntegrationAdapter {
 readonly domain="delivery" as const;
 constructor(readonly provider:DeliveryProvider){}
 validateCredentials(credentials:IntegrationCredentials){ if(this.provider==="funtastik_direct"&&!credentials.webhook_secret) throw new Error("Funtastik Direct requires a server-managed webhook secret."); if(this.provider!=="funtastik_direct") throw new Error("Swiggy/Zomato credentials require approved partner access."); }
 async execute<T=Record<string,unknown>>(operation:IntegrationOperation,context:IntegrationContext,payload:Record<string,unknown>={}):Promise<IntegrationResult<T>>{
  if(context.mode!=="sandbox"||context.provider!==this.provider||context.domain!=="delivery") return {ok:false,provider:this.provider,operation,error:{category:"authorization",code:"mock_only",message:"Mock adapter cannot perform live provider calls.",retryable:false}};
  return {ok:true,provider:this.provider,operation,data:{accepted:true,simulated:true,event_version:context.eventVersion,payload} as T};
 }
}
export function normalizeIntegrationError(status:number){ if(status===401)return {category:"authentication" as const,retryable:false}; if(status===403)return {category:"authorization" as const,retryable:false}; if(status===400||status===422)return {category:"validation" as const,retryable:false}; if(status===429)return {category:"rate_limit" as const,retryable:true}; if(status===408)return {category:"timeout" as const,retryable:true}; if(status>=500)return {category:"provider_unavailable" as const,retryable:true}; return {category:"unknown" as const,retryable:false}; }
