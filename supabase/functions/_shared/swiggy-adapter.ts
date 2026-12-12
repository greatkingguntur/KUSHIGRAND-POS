// DM-PR4 Swiggy adapter boundary. Vendor field names and transport details must be
// configured from Swiggy's approved partner specification; no guessed API contract is embedded.
export type JsonObject = Record<string, unknown>;
export type SwiggyCanonicalItem = {
 provider_item_id: string; provider_variant_id: string; quantity: number; unit_price_paise: number;
 modifiers: Array<{provider_modifier_id:string;quantity:number}>; notes:string;
};
export type SwiggyCanonicalOrder = {
 provider_order_id:string; provider_order_code:string|null; customer_name:string; customer_phone:string;
 customer_email:string|null; delivery_address:JsonObject; items:SwiggyCanonicalItem[];
 subtotal_paise:number; tax_paise:number; discount_paise:number; status:string;
};
export type SwiggyFieldMap = {
 orderId:string; orderCode?:string; customerName?:string; customerPhone?:string; customerEmail?:string;
 address:string; items:string; subtotalPaise:string; taxPaise?:string; discountPaise?:string; status:string;
 itemId:string; variantId?:string; quantity:string; unitPricePaise:string; modifiers?:string;
 modifierId?:string; modifierQuantity?:string; notes?:string;
};
function atPath(root:unknown,path:string):unknown {
 if(!path||path.split(".").some(p=>!p||["__proto__","constructor","prototype"].includes(p))) throw new Error("swiggy_field_map_invalid");
 return path.split(".").reduce<unknown>((v,k)=>v&&typeof v==="object"?(v as JsonObject)[k]:undefined,root);
}
function requiredString(root:unknown,path:string):string {
 const v=atPath(root,path); if(typeof v!=="string"||!v.trim()) throw new Error("swiggy_required_field_missing"); return v.trim();
}
function integer(root:unknown,path:string,optional=false):number {
 const v=atPath(root,path); if(optional&&v==null)return 0;
 const n=typeof v==="number"?v:Number(v); if(!Number.isSafeInteger(n)||n<0)throw new Error("swiggy_invalid_amount_or_quantity"); return n;
}
export function normalizeSwiggyOrder(payload:JsonObject,map:SwiggyFieldMap):SwiggyCanonicalOrder {
 const address=atPath(payload,map.address), rawItems=atPath(payload,map.items);
 if(!address||typeof address!=="object"||Array.isArray(address)||!Array.isArray(rawItems)||rawItems.length<1||rawItems.length>100) throw new Error("swiggy_order_shape_invalid");
 const items=rawItems.map(raw=>{
  const id=requiredString(raw,map.itemId),quantity=integer(raw,map.quantity),price=integer(raw,map.unitPricePaise);
  if(quantity<1||quantity>10000)throw new Error("swiggy_invalid_item_quantity");
  const rawMods=map.modifiers?atPath(raw,map.modifiers):[];
  if(rawMods!=null&&!Array.isArray(rawMods))throw new Error("swiggy_modifier_shape_invalid");
  const modifiers=(rawMods||[]).map((mod:unknown)=>{
   if(!map.modifierId)throw new Error("swiggy_modifier_map_incomplete");
   return {provider_modifier_id:requiredString(mod,map.modifierId),quantity:map.modifierQuantity?integer(mod,map.modifierQuantity):1};
  });
  return {provider_item_id:id,provider_variant_id:map.variantId?String(atPath(raw,map.variantId)??""):"",
   quantity,unit_price_paise:price,modifiers,notes:map.notes?String(atPath(raw,map.notes)??""):""};
 });
 return {provider_order_id:requiredString(payload,map.orderId),
  provider_order_code:map.orderCode?String(atPath(payload,map.orderCode)??"")||null:null,
  customer_name:map.customerName?String(atPath(payload,map.customerName)??"Marketplace customer"):"Marketplace customer",
  customer_phone:map.customerPhone?String(atPath(payload,map.customerPhone)??"Not provided"):"Not provided",
  customer_email:map.customerEmail?String(atPath(payload,map.customerEmail)??"")||null:null,
  delivery_address:address as JsonObject,items,subtotal_paise:integer(payload,map.subtotalPaise),
  tax_paise:map.taxPaise?integer(payload,map.taxPaise,true):0,
  discount_paise:map.discountPaise?integer(payload,map.discountPaise,true):0,status:requiredString(payload,map.status)};
}
export function assertSwiggyLiveReadiness(input:{partnerApproved:boolean;officialSpecLoaded:boolean;sandboxVerified:boolean;
 productionCredentialsVerified:boolean;webhookContractVerified:boolean;externalAccountReference:string|null}):void {
 if(!input.partnerApproved||!input.officialSpecLoaded||!input.sandboxVerified||!input.productionCredentialsVerified||
  !input.webhookContractVerified||!input.externalAccountReference?.trim())throw new Error("swiggy_partner_onboarding_incomplete");
}
export interface SwiggyAuthorizedTransport { request<T>(approvedOperation:string,payload:JsonObject):Promise<T>; }
export async function callSwiggyOperation<T>(transport:SwiggyAuthorizedTransport,approvedOperation:string,payload:JsonObject):Promise<T> {
 if(!/^[a-z][a-z0-9_.-]{1,100}$/.test(approvedOperation))throw new Error("swiggy_operation_not_approved");
 return await transport.request<T>(approvedOperation,payload);
}
