export function selectedOptionIds(select){return Array.from(select?.selectedOptions||[]).map(option=>option.value).filter(Boolean);}
export function validateOptionSelection(group,count){
 const minimum=Math.max(Number(group?.min_selections||0),group?.is_required?1:0);
 const maximum=Number(group?.max_selections??20);
 if(!Number.isInteger(count)||count<minimum||count>maximum)return "Select "+minimum+" to "+maximum+" options";
 return "";
}
