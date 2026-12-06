const ROLE_WORKSPACES=Object.freeze({
 owner:Object.freeze(["master","billing","waiter","kitchen"]),
 manager:Object.freeze(["master","billing","waiter","kitchen"]),
 cashier:Object.freeze(["billing"]),
 server:Object.freeze(["waiter"]),
 kitchen:Object.freeze(["kitchen"])
});
export function workspaceRolesForRole(role){return [...(ROLE_WORKSPACES[role]||[])];}
export function isVerifiedSession(session){return Boolean(session?.user?.id&&session.user.email_confirmed_at);}
export function isValidSupabaseConfig({url,key}={}){
 if(typeof url!=="string"||typeof key!=="string"||!key.trim())return false;
 try{const parsed=new URL(url);return parsed.protocol==="https:"&&/^[a-z0-9-]+\.supabase\.co$/i.test(parsed.hostname)&&!/[\s]/.test(key);}
 catch{return false;}
}
