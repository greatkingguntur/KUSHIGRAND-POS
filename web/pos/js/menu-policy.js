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

export function validateMenuOption(option){
 const name=typeof option?.name==="string"?option.name.trim():"";
 const delta=option?.price_delta_paise??0,sort=option?.sort_order??0;
 if(typeof option?.menu_item_id!=="string"||!option.menu_item_id||typeof option?.option_group_id!=="string"||!option.option_group_id||
  !["variant","addon"].includes(option?.option_type)||!name||name.length>120)return "Choose an option group and enter a valid option name and type.";
 if(!Number.isSafeInteger(delta)||Math.abs(delta)>100000000)return "Option price adjustment is invalid.";
 if(!Number.isSafeInteger(sort)||sort<0||sort>1000000)return "Option sort order is invalid.";
 return "";
}
