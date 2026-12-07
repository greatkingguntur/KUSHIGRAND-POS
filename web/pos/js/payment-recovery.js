// Kept as a compatibility shim for older Web POS imports. External payment
// collection is intentionally not supported; only locally accepted tenders are recorded.
export function savePendingCheckout(){throw new Error("Online checkout is disabled. Record payment accepted at the restaurant instead.");}
export function clearPendingCheckout(storage,key){try{storage?.removeItem?.(key);}catch{}}
export function readPendingCheckout(storage,key){clearPendingCheckout(storage,key);return null;}
