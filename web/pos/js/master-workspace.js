import { beginMasterRefresh, finishMasterRefresh } from "./master-refresh-policy.js";
import { loadMenu, saveMenuCategory, saveMenuItem, saveMenuOptionGroup, saveMenuOption, loadDiningTables, saveDiningTable, subscribeRestaurantChanges } from "./index.js";

const el = (id) => document.getElementById(id);
const node = (tag, text, className) => { const item=document.createElement(tag); if(text!==undefined)item.textContent=text; if(className)item.className=className; return item; };
const money = (paise) => "₹" + (Number(paise||0)/100).toFixed(2);

export async function mountMasterWorkspace({ client, restaurant }) {
  if (!client || !restaurant?.id) throw new Error("Master POS requires an authenticated restaurant context.");
  if (!["owner","manager"].includes(restaurant.role)) throw new Error("Only restaurant owners and managers can open Master POS.");
  const section=el("masterWorkspace"); if(!section)throw new Error("Master POS workspace container is missing.");
  section.classList.remove("hidden"); el("masterTitle").textContent=restaurant.name+" · Master POS";
  const state={categories:[],items:[],groups:[],tables:[],disposed:false,loading:false,refreshQueued:false};
  const setMessage=(value,type="notice")=>{const target=el("masterMessage");target.className=type;target.textContent=value;};
  const list=(target,rows,renderRow,empty)=>{target.replaceChildren();if(!rows.length)target.append(node("p",empty,"muted"));for(const row of rows)target.append(renderRow(row));};
  const action=(label,handler,secondary=true)=>{const button=node("button",label,secondary?"secondary":"");button.type="button";button.addEventListener("click",handler);return button;};
  const runAction=async(label,work)=>{try{setMessage(label+"…");await work();await refresh();}catch(error){setMessage(error.message||"The change could not be saved.","error");}};
  const updateOptionGroupChoices=()=>{
    const itemId=el("optionItem").value;
    const groups=state.groups.filter(group=>group.menu_item_id===itemId&&group.is_active);
    const select=el("optionGroup"),previous=select.value;select.replaceChildren();
    for(const group of groups)select.append(new Option(group.name+" · "+group.option_type,group.id));
    if(groups.some(group=>group.id===previous))select.value=previous;
  };
  const render=()=>{
    list(el("categoryList"),state.categories,(category)=>{
      const row=node("div",undefined,"restaurant");const details=node("div");details.append(node("strong",category.name),node("div",category.is_active?"Visible in menu":"Hidden from menu","muted"));
      row.append(details,action("Edit",()=>{const name=prompt("Category name",category.name);if(name===null)return;void runAction("Saving category",()=>saveMenuCategory(client,restaurant.id,{...category,name:name.trim()}));}));
      return row;
    },"No categories yet.");
    const select=el("itemCategory"),selected=select.value;select.replaceChildren();select.append(new Option("Uncategorised",""));
    for(const category of state.categories.filter(item=>item.is_active))select.append(new Option(category.name,category.id));
    if(state.categories.some(item=>item.id===selected))select.value=selected;
    list(el("itemList"),state.items,(item)=>{
      const row=node("div",undefined,"restaurant"),details=node("div");details.append(node("strong",item.name),node("div",money(item.price_paise)+" · "+(item.is_available?"Available":"Unavailable"),"muted"));
      const controls=node("div","");controls.className="row";
      controls.append(action("Edit",()=>{const name=prompt("Item name",item.name);if(name===null)return;const price=prompt("Price in rupees",String((item.price_paise/100).toFixed(2)));if(price===null)return;const amount=Number(price);if(!Number.isFinite(amount)||amount<0||Math.round(amount*100)>2147483647){setMessage("Enter a valid item price.","error");return;}void runAction("Saving menu item",()=>saveMenuItem(client,restaurant.id,{...item,name:name.trim(),price_paise:Math.round(amount*100)}));}));
      controls.append(action(item.is_available?"Mark unavailable":"Make available",()=>void runAction("Updating item availability",()=>saveMenuItem(client,restaurant.id,{...item,is_available:!item.is_available}))));
      row.append(details,controls);return row;
    },"No menu items yet.");
    const itemChoices=[...state.items];
    for(const selectId of ["optionGroupItem","optionItem"]){
      const select=el(selectId),previous=select.value;select.replaceChildren();
      for(const item of itemChoices)select.append(new Option(item.name,item.id));
      if(itemChoices.some(item=>item.id===previous))select.value=previous;
    }
    list(el("optionGroupList"),state.groups,(group)=>{
      const row=node("div",undefined,"restaurant"),details=node("div");
      details.append(node("strong",group.name),node("div",group.option_type+" · "+group.selection_mode+" · "+(group.is_required?"Required":"Optional")+" · "+group.min_selections+"–"+group.max_selections+" choices","muted"));
      row.append(details);return row;
    },"No option groups yet.");
    updateOptionGroupChoices();
    const activeGroups=state.groups.filter(group=>group.is_active);
    list(el("optionList"),activeGroups.flatMap(group=>(group.options||[]).map(option=>({...option,groupName:group.name})).filter(option=>option.is_active)),(option)=>{
      const row=node("div",undefined,"restaurant"),details=node("div");
      details.append(node("strong",option.name),node("div",option.groupName+" · "+money(option.price_delta_paise)+" adjustment","muted"));
      row.append(details);return row;
    },"No menu options yet.");
    list(el("tableList"),state.tables,(table)=>{
      const row=node("div",undefined,"restaurant"),details=node("div");details.append(node("strong",table.name),node("div",table.section+" · "+table.capacity+" seats · "+table.status,"muted"));
      const controls=node("div");controls.className="row";
      controls.append(action("Edit",()=>{const name=prompt("Table name",table.name);if(name===null)return;const capacity=Number(prompt("Seat capacity",String(table.capacity)));if(!Number.isInteger(capacity)||capacity<1||capacity>100){setMessage("Capacity must be between 1 and 100.","error");return;}const sectionName=prompt("Section",table.section);if(sectionName===null)return;void runAction("Saving dining table",()=>saveDiningTable(client,restaurant.id,{...table,name:name.trim(),capacity,section:sectionName}));}));
      if(table.status!=="occupied"&&table.status!=="reserved")controls.append(action(table.status==="inactive"?"Activate":"Deactivate",()=>void runAction("Updating table",()=>saveDiningTable(client,restaurant.id,{...table,status:table.status==="inactive"?"available":"inactive"}))));
      row.append(details,controls);return row;
    },"No dining tables yet.");
  };
  const refresh=async()=>{
    if(!beginMasterRefresh(state))return;setMessage("Loading menu and dining floor…");
    try{const [menu,tables]=await Promise.all([loadMenu(client,restaurant.id,{includeUnavailable:true}),loadDiningTables(client,restaurant.id,{includeInactive:true})]);if(state.disposed)return;state.categories=menu.categories;state.items=menu.items;state.groups=menu.items.flatMap(item=>(item.optionGroups||[]));state.tables=tables;render();setMessage("Restaurant data is up to date.","success");}
    catch(error){setMessage(error.message||"Unable to load restaurant data.","error");}finally{if(finishMasterRefresh(state))void refresh();}
  };
  for(const [formId,handler] of [
    ["categoryForm",async()=>{await saveMenuCategory(client,restaurant.id,{name:el("categoryName").value});el("categoryForm").reset();}],
    ["itemForm",async()=>{const rupees=Number(el("itemPrice").value);if(!Number.isFinite(rupees)||rupees<0||Math.round(rupees*100)>2147483647)throw new Error("Enter a valid item price.");await saveMenuItem(client,restaurant.id,{name:el("itemName").value,price_paise:Math.round(rupees*100),category_id:el("itemCategory").value||null});el("itemForm").reset();}],
    ["tableForm",async()=>{await saveDiningTable(client,restaurant.id,{name:el("tableName").value,section:el("tableSection").value,capacity:Number(el("tableCapacity").value)});el("tableForm").reset();el("tableSection").value="Main";el("tableCapacity").value="2";}],
    ["optionGroupForm",async()=>{const itemId=el("optionGroupItem").value;if(!itemId)throw new Error("Add a menu item before creating an option group.");await saveMenuOptionGroup(client,restaurant.id,{menu_item_id:itemId,name:el("optionGroupName").value,option_type:el("optionGroupType").value,selection_mode:el("optionGroupMode").value,is_required:el("optionGroupRequired").checked,min_selections:Number(el("optionGroupMin").value),max_selections:Number(el("optionGroupMax").value)});el("optionGroupForm").reset();el("optionGroupMode").value="single";el("optionGroupMin").value="0";el("optionGroupMax").value="1";}],
    ["optionForm",async()=>{const itemId=el("optionItem").value,group=state.groups.find(item=>item.id===el("optionGroup").value);if(!itemId||!group)throw new Error("Choose a menu item and option group.");const price=Number(el("optionPriceDelta").value);if(!Number.isFinite(price)||Math.round(price*100)!==price*100||Math.abs(Math.round(price*100))>100000000)throw new Error("Enter a valid option price adjustment.");await saveMenuOption(client,restaurant.id,{menu_item_id:itemId,option_group_id:group.id,option_type:group.option_type,name:el("optionName").value,price_delta_paise:Math.round(price*100)});el("optionForm").reset();}],
  ]){
    const form=el(formId);if(form.dataset.bound==="true")continue;form.dataset.bound="true";
    form.addEventListener("submit",async event=>{event.preventDefault();const button=event.submitter;if(button)button.disabled=true;try{await handler();await refresh();}catch(error){setMessage(error.message||"Unable to save changes.","error");}finally{if(button)button.disabled=false;}});
  }
  const optionItemSelect=el("optionItem");if(optionItemSelect.dataset.bound!=="true"){optionItemSelect.dataset.bound="true";optionItemSelect.addEventListener("change",updateOptionGroupChoices);}
  const groupMode=el("optionGroupMode");if(groupMode.dataset.bound!=="true"){groupMode.dataset.bound="true";groupMode.addEventListener("change",()=>{if(groupMode.value==="single")el("optionGroupMax").value="1";else if(Number(el("optionGroupMax").value)===1)el("optionGroupMax").value="20";});}
  const groupRequired=el("optionGroupRequired");if(groupRequired.dataset.bound!=="true"){groupRequired.dataset.bound="true";groupRequired.addEventListener("change",()=>{if(groupRequired.checked&&Number(el("optionGroupMin").value)<1)el("optionGroupMin").value="1";});}
  const refreshButton=el("refreshMaster");if(refreshButton.dataset.bound!=="true"){refreshButton.dataset.bound="true";refreshButton.addEventListener("click",refresh);}
  const unsubscribe=subscribeRestaurantChanges(client,restaurant.id,change=>{if(!state.disposed&&["menu_categories","menu_items","menu_item_options","dining_tables"].includes(change.table))void refresh();},["menu_categories","menu_items","menu_item_options","dining_tables"]);
  const { mountHotelChannelManagerEntry } = await import("./hotel-channel-manager-workspace.js");
  const disposeChannelManager = await mountHotelChannelManagerEntry({ client, restaurant });
  await refresh();
  return()=>{state.disposed=true;unsubscribe();disposeChannelManager?.();};
}
