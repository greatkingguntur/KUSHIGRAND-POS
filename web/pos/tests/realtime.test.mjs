import test from "node:test";
import assert from "node:assert/strict";
import { subscribeRestaurantChanges, REALTIME_POS_TABLES } from "../js/realtime.js";
function clientStub(){const calls=[];const channel={on(...args){calls.push(args);return this;},subscribe(){calls.push(["subscribe"]);return this;}};return {calls,channel,client:{channel(name){calls.push(["channel",name]);return channel;},removeChannel:async value=>calls.push(["remove",value])}};}
test("subscribes once per allowed table and filters each event to the restaurant",()=>{const stub=clientStub();const stop=subscribeRestaurantChanges(stub.client,"restaurant-1",()=>{},["menu_items","menu_items","dining_tables"]);assert.equal(stub.calls.filter(c=>c[0]==="postgres_changes").length,2);assert.deepEqual(stub.calls[1][1],{event:"*",schema:"public",table:"menu_items",filter:"restaurant_id=eq.restaurant-1"});stop();});
test("rejects unsafe restaurant identifiers and unsupported table names",()=>{const stub=clientStub();assert.throws(()=>subscribeRestaurantChanges(stub.client,"restaurant-1,or(id.eq.x)",()=>{}),/valid restaurant/);assert.throws(()=>subscribeRestaurantChanges(stub.client,"restaurant-1",()=>{},["users"]),/Unsupported realtime table/);assert.throws(()=>subscribeRestaurantChanges(stub.client,"restaurant-1",()=>{},[]),/At least one/);});
test("exports the supported realtime table allowlist",()=>assert.ok(REALTIME_POS_TABLES.includes("restaurant_orders")));

import { serializeRefresh } from "../js/realtime.js";
test("changes during a slow POS read trigger one follow-up without overlap", async () => {
  let release;
  const blocked = new Promise(resolve => { release = resolve; });
  const events = [];
  const refresh = serializeRefresh(async () => {
    events.push("start");
    await blocked;
    events.push("finish");
  });
  const first = refresh();
  await Promise.resolve();
  assert.equal(refresh(), first);
  refresh();
  assert.deepEqual(events, ["start"]);
  release();
  await first;
  assert.deepEqual(events, ["start", "finish", "start", "finish"]);
});
test("a failed read does not block subsequent refreshes", async () => {
  let calls = 0;
  const refresh = serializeRefresh(async () => {
    if (++calls === 1) throw new Error("offline");
  });
  await assert.rejects(refresh(), /offline/);
  await refresh();
  assert.equal(calls, 2);
});

test("reconnected workspaces reload once and ignore disposed channels",()=>{
 const stub=clientStub();
 let status;
 stub.channel.subscribe=fn=>{status=fn;};
 const events=[];
 const stop=subscribeRestaurantChanges(stub.client,"tenant",event=>events.push(event),["restaurant_orders"]);
 status("SUBSCRIBED");
 status("CHANNEL_ERROR");
 status("SUBSCRIBED");
 stop();
 status("TIMED_OUT");
 status("SUBSCRIBED");
 assert.deepEqual(events,[{table:"restaurant_orders",eventType:"RESYNC"}]);
});

import { subscribeHotelChanges, REALTIME_HOTEL_TABLES } from "../js/realtime.js";
test("hotel realtime uses hotel_id tenant filter and supports hotel lifecycle tables", () => {
  const stub = clientStub();
  const stop = subscribeHotelChanges(stub.client, "hotel-1", () => {}, ["hotel_rooms", "hotel_reservations", "hotel_rooms"]);
  const subscriptions = stub.calls.filter(call => call[0] === "postgres_changes");
  assert.equal(subscriptions.length, 2);
  assert.deepEqual(subscriptions[0][1], {
    event: "*", schema: "public", table: "hotel_rooms", filter: "hotel_id=eq.hotel-1",
  });
  assert.ok(REALTIME_HOTEL_TABLES.includes("hotel_reservations"));
  stop();
});
test("hotel realtime rejects invalid tenant IDs and tables", () => {
  const stub = clientStub();
  assert.throws(() => subscribeHotelChanges(stub.client, "hotel-1,or(id.eq.x)", () => {}), /valid hotel/);
  assert.throws(() => subscribeHotelChanges(stub.client, "hotel-1", () => {}, ["restaurant_orders"]), /Unsupported hotel/);
});
test("hotel reconnect requests authoritative resync and disposed channels stay silent", () => {
  const stub = clientStub();
  let status;
  stub.channel.subscribe = callback => { status = callback; };
  const events = [];
  const stop = subscribeHotelChanges(stub.client, "hotel-1", event => events.push(event), ["hotel_rooms"]);
  status("SUBSCRIBED");
  status("CHANNEL_ERROR");
  status("SUBSCRIBED");
  stop();
  status("TIMED_OUT");
  assert.deepEqual(events, [{ table: "hotel_rooms", eventType: "RESYNC" }]);
});
