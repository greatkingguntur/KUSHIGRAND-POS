export function beginKitchenItemUpdate(pending,itemId){if(!(pending instanceof Set)||typeof itemId!=="string"||!itemId||pending.has(itemId))return false;pending.add(itemId);return true;}
