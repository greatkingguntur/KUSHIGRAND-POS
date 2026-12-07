export function validateMenuCategory(category){
 const name=String(category?.name||"").trim(),order=category?.sort_order??0;
 if(!name)return "Category name is required.";
 if(name.length>120)return "Category name must be 120 characters or fewer.";
 if(!Number.isSafeInteger(order)||order<0||order>1000000)return "Category sort order is invalid.";
 return "";
}
export function validateMenuItem(item){
 const name=String(item?.name||"").trim(),description=item?.description??"";
 const price=Number(item?.price_paise),order=item?.sort_order??0;
 if(!name||name.length>120)return "Enter an item name of 1 to 120 characters.";
 if(typeof description!=="string"||description.length>2000)return "Item description must be a text value of 2,000 characters or fewer.";
 if(!Number.isSafeInteger(price)||price<0||price>2147483647)return "Enter a valid item price.";
 if(!Number.isSafeInteger(order)||order<0||order>1000000)return "Item sort order is invalid.";
 if(item?.sku!=null&&(typeof item.sku!=="string"||item.sku.trim().length>80))return "SKU must be text of 80 characters or fewer.";
 if(item?.image_url!=null&&item.image_url!==""){
  if(typeof item.image_url!=="string"||item.image_url.length>2048)return "Image URL must be text of 2,048 characters or fewer.";
  try{const image=new URL(item.image_url);if(!["https:","http:"].includes(image.protocol)||image.username||image.password)return "Enter a valid HTTP or HTTPS image URL.";}catch{return "Enter a valid HTTP or HTTPS image URL.";}
 }
 return "";
}
