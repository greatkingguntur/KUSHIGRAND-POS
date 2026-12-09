import test from "node:test";
import assert from "node:assert/strict";
import { normalizeReservationPayload, validateReservationPeriod, callHospitalityReservations } from "../js/hospitality-reservation-api.js";

const restaurant="11111111-1111-4111-8111-111111111111";
const room="22222222-2222-4222-8222-222222222222";
const guest="33333333-3333-4333-8333-333333333333";
const reservation="44444444-4444-4444-8444-444444444444";

test("validates and normalizes reservation time range",()=>{
 const period=validateReservationPeriod("2027-01-01T12:00:00+05:30","2027-01-02T12:00:00+05:30");
 assert.equal(period.check_in_at,"2027-01-01T06:30:00.000Z");
 assert.throws(()=>validateReservationPeriod("2027-01-02","2027-01-01"),/later than check-in/);
});
test("requires a primary guest included in unique guest list",()=>{
 const payload={restaurant_id:restaurant,action:"create",room_id:room,check_in_at:"2027-01-01T10:00:00Z",check_out_at:"2027-01-02T10:00:00Z",guest_ids:[guest],primary_guest_id:guest};
 assert.equal(normalizeReservationPayload(payload).primary_guest_id,guest);
 assert.throws(()=>normalizeReservationPayload({...payload,primary_guest_id:room}),/primary guest/);
 assert.throws(()=>normalizeReservationPayload({...payload,guest_ids:[guest,guest]}),/once/);
});
test("requires a venue payment method when advance is non-zero",()=>{
 const payload={restaurant_id:restaurant,action:"create",room_id:room,check_in_at:"2027-01-01T10:00:00Z",check_out_at:"2027-01-02T10:00:00Z",guest_ids:[guest],primary_guest_id:guest,advance_amount_paise:1000};
 assert.throws(()=>normalizeReservationPayload(payload),/cash, UPI or card/);
 assert.equal(normalizeReservationPayload({...payload,advance_payment_mode:"upi"}).advance_amount_paise,1000);
});
test("validates reservation ID for update/cancel",()=>{
 assert.throws(()=>normalizeReservationPayload({restaurant_id:restaurant,action:"cancel",reservation_id:"bad"}),/valid reservation/);
 assert.equal(normalizeReservationPayload({restaurant_id:restaurant,action:"cancel",reservation_id:reservation}).reservation_id,reservation);
});
test("invokes the trusted Edge Function with normalized request",async()=>{
 let invoked;
 const client={auth:{getSession:async()=>({data:{session:{access_token:"token"}},error:null})},functions:{invoke:async(name,options)=>{invoked={name,options};return {data:{reservation:{id:reservation}},error:null};}}};
 const result=await callHospitalityReservations({client,restaurantId:restaurant,action:"cancel",reservation_id:reservation});
 assert.equal(result.reservation.id,reservation);
 assert.equal(invoked.name,"hospitality-room-reservations");
 assert.equal(invoked.options.body.action,"cancel");
});
test("rejects unauthenticated reservation calls",async()=>{
 const client={auth:{getSession:async()=>({data:{session:null},error:null})},functions:{invoke:async()=>{throw new Error("should not invoke");}}};
 await assert.rejects(()=>callHospitalityReservations({client,restaurantId:restaurant,action:"cancel",reservation_id:reservation}),/Sign in again/);
});

test("validates reservation and active stay identifiers for check-in and checkout",()=>{
 assert.equal(normalizeReservationPayload({restaurant_id:restaurant,action:"check_in",reservation_id:reservation}).reservation_id,reservation);
 assert.throws(()=>normalizeReservationPayload({restaurant_id:restaurant,action:"check_in",reservation_id:"bad"}),/valid reservation/);
 const stay="55555555-5555-4555-8555-555555555555";
 assert.equal(normalizeReservationPayload({restaurant_id:restaurant,action:"check_out",stay_id:stay}).stay_id,stay);
 assert.throws(()=>normalizeReservationPayload({restaurant_id:restaurant,action:"check_out",stay_id:"bad"}),/valid active stay/);
 assert.throws(()=>normalizeReservationPayload({restaurant_id:restaurant,action:"check_out",stay_id:stay,actual_check_out_at:"not-a-date"}),/valid check-out time/);
});
 
test("validates active stay extension action and checkout timestamp",()=>{
 const stay="55555555-5555-4555-8555-555555555555";
 const payload={restaurant_id:restaurant,action:"extend_stay",stay_id:stay,expected_check_out_at:"2027-01-03T10:00:00Z"};
 assert.equal(normalizeReservationPayload(payload).expected_check_out_at,payload.expected_check_out_at);
 assert.throws(()=>normalizeReservationPayload({...payload,stay_id:"bad"}),/valid active stay/);
 assert.throws(()=>normalizeReservationPayload({...payload,expected_check_out_at:"not-a-date"}),/valid expected checkout/);
});
