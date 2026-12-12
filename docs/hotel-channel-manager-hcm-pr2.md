# HCM-PR2 — Central inventory and rate management

## Availability source of truth
The Channel Manager calendar calculates room availability from active hotel room
records, active reservations, and active multi-room allocations for each stay date.
It distinguishes available, reserved, occupied, blocked and out-of-service rooms.
Unassigned active reservations reduce the room-type sellable count. Per-channel
allotments can only cap calculated availability; they are never stored as an
independent availability counter.

The existing exclusion constraints on `hotel_reservations` and
`hotel_reservation_room_allocations` continue to prevent overlapping allocations
for the same physical room using half-open stay ranges (check-in inclusive,
check-out exclusive).

## Inventory controls
`hotel_channel_inventory` stores per-channel, per-date controls for a complete
room type or an individual room: allotment, stop-sell, status override, minimum
and maximum stay, closed-to-arrival and closed-to-departure. Bulk updates validate
the hotel, channel, room type, room ownership, date range and stay restrictions.

## Rates
`hotel_rate_calendar` stores per-tariff daily overrides for nightly price, extra
adult/child prices, refundable status, minimum/maximum stay, CTA/CTD and season
label. When no override exists, the calendar resolves the applicable active
`hotel_tariffs` base rate using its validity dates and days-of-week.

A channel rate plan mapping is accepted only after the tariff's room type is mapped
to that same channel. Bulk rate changes require both mappings and validate prices,
date ranges, weekday/weekend selection and stay restrictions before saving.

## Publishing boundary
HCM-PR2 saves and validates local central inventory and rate calendars. It does
not claim to publish inventory or prices to Booking.com, Expedia or Agoda. Actual
OTA push/pull synchronization belongs to the later channel synchronization PRs.
