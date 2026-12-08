import { test, expect } from "@playwright/test";

test("Hospitality reservation workspace checks availability and creates a multi-guest booking",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>document.querySelector("#masterWorkspace").classList.remove("hidden"));
 await page.evaluate(async()=>{
  const {mountHospitalityReservationsEntry}=await import("/web/pos/js/hospitality-reservations-workspace.js");
  const restaurant={id:"11111111-1111-4111-8111-111111111111",name:"Browser Test Hotel",role:"owner"};
  const room={id:"22222222-2222-4222-8222-222222222222",room_number:"101",floor_number:1,status:"available",capacity:2,tariff_paise:450000,tariff_basis:"per_night"};
  const guest1={id:"33333333-3333-4333-8333-333333333333",full_name:"Primary Guest",mobile_number:"9876543210"};
  const guest2={id:"44444444-4444-4444-8444-444444444444",full_name:"Second Guest",mobile_number:"9876543211"};
  window.__hospitalityCalls=[];
  const client={
   auth:{getSession:async()=>({data:{session:{access_token:"test-token"}},error:null})},
   functions:{invoke:async(name,{body})=>{
    window.__hospitalityCalls.push({name,body});
    if(name==="hospitality-room-management")return {data:{rooms:[room]},error:null};
    if(name==="hospitality-guest-management")return {data:{guests:[guest1,guest2]},error:null};
    if(name==="hospitality-room-reservations"){
     if(body.action==="availability")return {data:{available:true,room},error:null};
     if(body.action==="create")return {data:{reservation:{id:"55555555-5555-4555-8555-555555555555",booking_reference:"RSV-TEST-1001"}},error:null};
     if(body.action==="list")return {data:{reservations:[]},error:null};
    }
    return {data:{},error:null};
   }}
  };
  window.__disposeHospitality=await mountHospitalityReservationsEntry({client,restaurant});
 });
 await page.getByRole("button",{name:"Hospitality · Reservations"}).click();
 const section=page.locator("#hospitalityReservationsWorkspace");
 await expect(section).toBeVisible();
 await expect(section).toContainText("Room Reservations");
 const roomSelect=section.locator("#hospitalityReservationForm select").nth(0);
 await expect(roomSelect.locator("option[value='22222222-2222-4222-8222-222222222222']")).toHaveCount(1);
 await roomSelect.selectOption("22222222-2222-4222-8222-222222222222");
 await section.locator('input[type="datetime-local"]').nth(0).fill("2027-02-10T12:00");
 await section.locator('input[type="datetime-local"]').nth(1).fill("2027-02-12T10:00");
 await section.locator('#hospitalityReservationForm select[multiple]').selectOption([
  "33333333-3333-4333-8333-333333333333",
  "44444444-4444-4444-8444-444444444444"
 ]);
 await expect(section.locator("select").filter({has:page.locator("option[value='33333333-3333-4333-8333-333333333333']")})).toHaveCount(1);
 const primary=section.locator("#hospitalityReservationForm select").nth(2);
 await primary.selectOption("33333333-3333-4333-8333-333333333333");
 await expect(section.locator(".success")).toContainText("Room is available");
 await section.locator('input[type="number"]').fill("25");
 await section.locator("#hospitalityReservationForm select").nth(3).selectOption("upi");
 await section.locator("form button[type=submit]").click();
 await expect(section).toContainText("Reservation RSV-TEST-1001 created.");
 const calls=await page.evaluate(()=>window.__hospitalityCalls);
 expect(calls.some(call=>call.name==="hospitality-room-reservations"&&call.body.action==="availability")).toBeTruthy();
 const create=calls.find(call=>call.name==="hospitality-room-reservations"&&call.body.action==="create");
 expect(create.body.guest_ids).toHaveLength(2);
 expect(create.body.primary_guest_id).toBe("33333333-3333-4333-8333-333333333333");
 expect(create.body.advance_amount_paise).toBe(2500);
 expect(create.body.advance_payment_mode).toBe("upi");
 await page.evaluate(()=>window.__disposeHospitality?.());
});
