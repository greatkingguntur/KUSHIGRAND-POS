export function validateGuestCount(value){
 if(!Number.isInteger(value)||value<1||value>100)return "Guest count must be a whole number between 1 and 100.";
 return "";
}
export function validateOrderQuantity(value){
 if(!Number.isInteger(value)||value<1||value>100)return "Order quantity must be a whole number between 1 and 100.";
 return "";
}
