export function selectedOptionIds(select){return Array.from(select?.selectedOptions||[]).map(option=>option.value).filter(Boolean);}
export function validateOptionSelection(group,count){
 if(!group||typeof group!=="object"||Array.isArray(group))return "Option group configuration is invalid.";
 const minimum=Number(group.min_selections??0);
 const maximum=Number(group.max_selections??(group.selection_mode==="single"?1:20));
 if(!Number.isInteger(minimum)||!Number.isInteger(maximum)||minimum<0||maximum<1||maximum>20||minimum>maximum)return "Option group selection limits are invalid.";
 if(group.is_required&&minimum<1)return "Required option groups must require at least one selection.";
 if(group.selection_mode==="single"&&maximum!==1)return "Single-select groups must allow exactly one selection.";
 if(!Number.isInteger(count)||count<minimum||count>maximum)return "Select "+minimum+" to "+maximum+" options";
 return "";
}
