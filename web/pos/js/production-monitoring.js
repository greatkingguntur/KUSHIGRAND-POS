const REDACT=/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|\b\+?\d[\d ()-]{7,}\d\b|Bearer\s+[A-Za-z0-9._~+/-]+=*/gi;
const clean=(value)=>String(value??"").replace(REDACT,"[redacted]").replace(/[\r\n\t]/g," ").slice(0,500);
async function fingerprint(value){
 const bytes=new TextEncoder().encode(String(value));
 const digest=await crypto.subtle.digest("SHA-256",bytes);
 return [...new Uint8Array(digest)].map(x=>x.toString(16).padStart(2,"0")).join("");
}
export function attachProductionMonitoring({supabase,restaurantId=null,appVersion="web-unknown",platform="website"}={}){
 if(!supabase?.functions?.invoke||typeof window==="undefined")return()=>{};
 let active=true,lastSent=0;
 const send=async(source,code,message,details={})=>{
  if(!active||Date.now()-lastSent<750)return;
  lastSent=Date.now();
  try{
   const fp=await fingerprint(code+"|"+clean(message));
   await supabase.functions.invoke("production-telemetry",{body:{
    restaurant_id:restaurantId,source,app_version:appVersion,platform,severity:"error",
    event_code:clean(code),fingerprint:fp,message:clean(message),
    metadata:{route:clean(location.pathname),...details},occurred_at:new Date().toISOString()
   }});
  }catch{/* Diagnostics must never break the POS. */}
 };
 const onError=e=>{void send(platform==="flutter_web"?"flutter_web":"website","window_error",e.message||"Unhandled browser error",{http_status:0});};
 const onRejection=e=>{void send(platform==="flutter_web"?"flutter_web":"website","unhandled_rejection",e.reason?.message||e.reason||"Unhandled promise rejection");};
 window.addEventListener("error",onError);
 window.addEventListener("unhandledrejection",onRejection);
 return()=>{active=false;window.removeEventListener("error",onError);window.removeEventListener("unhandledrejection",onRejection);};
}
