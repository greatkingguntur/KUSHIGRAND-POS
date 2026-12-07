export function validateMenuCategory(category){
 const name=String(category?.name||"").trim(),order=category?.sort_order??0;
 if(!name)return "Category name is required.";
 if(name.length>120)return "Category name must be 120 characters or fewer.";
 if(!Number.isSafeInteger(order)||order<0||order>1000000)return "Category sort order is invalid.";
 return "";
}
export function validateMenuItem(item){
 const name=String(item?.name||"").trim(),description=String(item?.description||"");
 const price=Number(item?.price_paise),order=item?.sort_order??0;
 if(!name||name.length>120)return "Enter an item name of 1 to 120 characters.";
 if(description.length>2000)return "Item description must be 2,000 characters or fewer.";
 if(!Number.isSafeInteger(price)||price<0||price>2147483647)return "Enter a valid item price.";
 if(!Number.isSafeInteger(order)||order<0||order>1000000)return "Item sort order is invalid.";
 if(item?.sku!=null&&String(item.sku).length>80)return "SKU must be 80 characters or fewer.";
 if(item?.image_url!=null&&String(item.image_url).length>2048)return "Image URL is too long.";
 return "";
}
