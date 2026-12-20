import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";

const source = readFileSync(new URL("../../../BalajiProduct/android-hotel-session.js",import.meta.url),"utf8");
const project = "https://fviuwzfjaajlcpmucoct.supabase.co";
function setup(search,origin="https://funtastikpos.co.in"){
 const filters=[];
 let options;
 const window={supabase:{createClient(_url,_key,opts){
  options=opts;
  return {from:table=>({select:()=>({eq(k,v){filters.push([table,k,v]);return this;}})})};
 }}};
 window.top=window;
 runInNewContext(source,{window,URLSearchParams,location:{search,origin},document:{addEventListener(){}}});
 return {window,filters,options:()=>options};
}
test("hotel bridge leaves ordinary browser sessions alone",()=>{
 assert.equal(setup("").window.bindHotelSession,undefined);
 assert.equal(setup("?androidHotel=1","https://example.org").window.bindHotelSession,undefined);
});
test("Android hotel inherits one property, rotates access and rejects another identity",async()=>{
 const {window,filters,options}=setup("?androidHotel=1&hotel_id=one");
 const db=window.supabase.createClient(project,"public");
 const session=db.auth.getSession();
 const context={hotel:"one",restaurant:"r",token:"first",user:{id:"owner"}};
 assert.equal(window.bindHotelSession({...context,hotel:"two"}),false);
 assert.equal(window.bindHotelSession(context),true);
 assert.equal((await session).data.session.user.id,"owner");
 assert.equal(options().auth.persistSession,false);
 assert.equal(options().auth.autoRefreshToken,false);
 assert.equal(await options().accessToken(),"first");
 assert.equal(window.bindHotelSession({...context,token:"second"}),true);
 assert.equal(window.bindHotelSession({...context,restaurant:"other"}),false);
 assert.equal(window.bindHotelSession({...context,user:{id:"another"}}),false);
 assert.equal(await options().accessToken(),"second");
 db.from("restaurant_memberships").select();
 db.from("hotel_properties").select();
 db.from("hotel_guest_feedback").select();
 assert.deepEqual(filters,[["restaurant_memberships","restaurant_id","r"],["hotel_properties","restaurant_id","r"],["hotel_properties","id","one"],["hotel_guest_feedback","hotel_id","one"]]);
 assert.throws(()=>window.supabase.createClient("https://example.org","public"));
});
