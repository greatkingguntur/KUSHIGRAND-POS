import { WORKSPACE_ROLES, normalizeRole } from "./shared-business-rules.js";

export function workspaceRolesForRole(role) {
  const roles = WORKSPACE_ROLES[normalizeRole(role)];
  return Array.isArray(roles) ? [...roles] : [];
}
export function isVerifiedSession(session){return Boolean(session?.user?.id&&session.user.email_confirmed_at);}
function isPrivilegedSupabaseKey(key){
 if(/^sb_secret_/i.test(key))return true;
 const parts=key.split(".");
 if(parts.length!==3)return false;
 try{
  const encoded=parts[1].replace(/-/g,"+").replace(/_/g,"/");
  const payload=JSON.parse(atob(encoded.padEnd(Math.ceil(encoded.length/4)*4,"=")));
  return payload?.role==="service_role";
 }catch{return false;}
}
export function isValidSupabaseConfig({url,key}={}){
 if(typeof url!=="string"||typeof key!=="string"||!key.trim()||/[\s]/.test(key)||isPrivilegedSupabaseKey(key))return false;
 try{
  const parsed=new URL(url);
  return parsed.protocol==="https:"&&!parsed.username&&!parsed.password&&!parsed.port&&parsed.pathname==="/"&&!parsed.search&&!parsed.hash&&/^[a-z0-9-]+\.supabase\.co$/i.test(parsed.hostname);
 }catch{return false;}
}
