# Funtastik Hospitality Management — Implementation Tracker

This tracker is the acceptance register for the 18 approved scope areas. Every atomic requirement has a stable ID. Update status only with code/test evidence and the PR/commit that supplies it.

## Status definitions
- **NOT IMPLEMENTED** — no verified implementation.
- **IN PROGRESS** — implementation exists but is incomplete or not verified.
- **IMPLEMENTED** — code and relevant tests verified; deployment requirements recorded.
- **BLOCKED** — dependency or decision prevents safe completion.
- **REGRESSION CHECK** — existing POS behavior that must be re-tested after each relevant change.

> Initial status is conservative. Existing restaurant POS capabilities are not counted as Hospitality features unless the specific behavior is implemented and verified. No requirement is complete merely because a navigation tile or placeholder exists.

## Release guardrails
- Hospitality is a separately entitled Web POS product, granted only by Platform Super Admin after external payment verification.
- Existing Table workflows, existing POS billing, and Android workflows must remain unchanged.
- All Hospitality records are tenant-scoped; RLS and server-side authorization are mandatory.
- No website payment processing is introduced. Payments recorded in POS are collected at the venue by cash, UPI or card terminal.
- Every PR updates this tracker with status, evidence, tests, migration/deployment notes and PR link.
- Merge only after relevant CI and regression checks pass. Live Supabase migrations and live browser verification are tracked separately from GitHub merge status.

## Master progress
| Scope | Atomic requirements | Implemented | In progress | Not implemented | Blocked |
|---|---:|---:|---:|---:|---:|
| 01 Rooms | 16 | 0 | 16 | 0 | 0 |
| 02 Guests | 8 | 0 | 8 | 0 | 0 |
| 03 Reservations | 9 | 0 | 9 | 0 | 0 |
| 04 Check-in/out | 10 | 0 | 5 | 5 | 0 |
| 05 Room service | 13 | 0 | 0 | 13 | 0 |
| 06 Room folio | 12 | 0 | 0 | 12 | 0 |
| 07 Halls | 9 | 0 | 0 | 9 | 0 |
| 08 Events | 10 | 0 | 0 | 10 | 0 |
| 09 Catering | 11 | 0 | 0 | 11 | 0 |
| 10 Hall billing | 9 | 0 | 0 | 9 | 0 |
| 11 Kitchen integration | 10 | 0 | 0 | 10 | 0 |
| 12 Waiter integration | 8 | 0 | 0 | 8 | 0 |
| 13 Dashboard | 12 | 0 | 0 | 12 | 0 |
| 14 Reports | 13 | 0 | 0 | 13 | 0 |
| 15 Backend | 17 | 0 | 3 | 14 | 0 |
| 16 Permissions | 8 | 0 | 0 | 8 | 0 |
| 17 UI/UX | 10 | 0 | 2 | 8 | 0 |
| 18 Testing/delivery | 15 | 0 | 0 | 15 | 0 |
| **Operational total** | **200** | **0** | **63** | **137** | **0** |\n\nCommercial entitlement requirements: 10 total — 0 implemented, 9 in progress, 1 not implemented. **Combined total: 210 requirements — 0 implemented, 72 in progress, 138 not implemented.**

## 01 — Room Management
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| RM-01 | Create a room within the active restaurant tenant | IN PROGRESS | PR #405 schema + PR #407 trusted CRUD/status API; UI and E2E pending |
| RM-02 | Edit room details | IN PROGRESS | — |
| RM-03 | Delete/deactivate a room safely without orphaning history | IN PROGRESS | — |
| RM-04 | Configure unique room numbers (e.g. 101, 102) per tenant | IN PROGRESS | — |
| RM-05 | Configure multiple floors | IN PROGRESS | — |
| RM-06 | Create room types | IN PROGRESS | PR #495 adds tenant-scoped room type API and UI; CI/live verification pending |
| RM-07 | Support Standard, Deluxe, Premium and Suite defaults/custom types | IN PROGRESS | PR #495 adds configurable names, descriptions, default capacity and amenities; CI/live verification pending |
| RM-08 | Configure room capacity | IN PROGRESS | — |
| RM-09 | Configure room facilities/amenities | IN PROGRESS | — |
| RM-10 | Configure room tariff and tariff basis | IN PROGRESS | — |
| RM-11 | Render a visual room grid consistent with Table Management design | IN PROGRESS | PR #449 adds responsive room inventory cards, floor/status/search filters; CI/browser verification pending |
| RM-12 | Support Available status | IN PROGRESS | — |
| RM-13 | Support Reserved status | IN PROGRESS | — |
| RM-14 | Support Occupied, Cleaning, Maintenance and Checkout Pending statuses | IN PROGRESS | — |
| RM-15 | Search/filter by floor, type and status | IN PROGRESS | — |
| RM-16 | Enforce valid room status transitions and prevent conflicting assignments | IN PROGRESS | — |

## 02 — Guest Management
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| GM-01 | Create guest profiles | IN PROGRESS | — |
| GM-02 | Edit and deactivate guest profiles while retaining history | IN PROGRESS | PR #487 adds editable, bounded guest notes to the existing create/update/list profile workflow; CI pending |
| GM-03 | Store guest name and mobile number | IN PROGRESS | — |
| GM-04 | Store guest email and address | IN PROGRESS | — |
| GM-05 | Store identity-document references with restricted access | IN PROGRESS | PR #500 adds private storage bucket, server-issued signed upload/download URLs and object existence validation; UI and deployment pending |
| GM-06 | Maintain guest history and previous stays | IN PROGRESS | PR #490 adds tenant-scoped stay history API and Guest Management UI; CI passing, live/browser verification outstanding |
| GM-07 | Link guests to reservations and active stays | IN PROGRESS | — |
| GM-08 | Support multiple guests per room/stay and identify primary guest | IN PROGRESS | — |

## 03 — Room Reservations
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| RR-01 | Create room reservations | IN PROGRESS | PR #412 transactional reservation schema/RPC; trusted API pending |
| RR-02 | Capture check-in date/time and checkout date/time | IN PROGRESS | PR #412 timestamptz period constraints and validation |
| RR-03 | Check room availability for requested period | IN PROGRESS | PR #412 room/period overlap query under room advisory lock |
| RR-04 | Prevent overlapping confirmed reservations transactionally | IN PROGRESS | PR #412 room-keyed advisory lock and overlap guard; concurrency tests pending |
| RR-05 | Support advance/future bookings | IN PROGRESS | PR #412 accepts future reservation timestamps |
| RR-06 | Modify reservations with availability revalidation | IN PROGRESS | PR #412 update RPC revalidates room/date overlap |
| RR-07 | Cancel reservations and retain cancellation history | IN PROGRESS | PR #412 cancellation status/reason/timestamp; API pending |
| RR-08 | Generate unique human-readable booking reference and confirmation | IN PROGRESS | PR #412 tenant-unique RSV reference generation |
| RR-09 | Record advance received, outstanding amount and payment method | IN PROGRESS | PR #412 stores venue-collected advance amount and cash/UPI/card method; folio balance pending |

## 04 — Guest Check-in & Check-out
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| CI-01 | Check in a reservation/guest into an assigned room | IN PROGRESS | PR #TBD — transactional stay API, audit events and Web POS controls; CI/live verification pending |
| CI-02 | Record actual check-in and expected checkout | IN PROGRESS | PR #TBD — transactional stay API, audit events and Web POS controls; CI/live verification pending |
| CI-03 | Validate room is eligible for check-in | IN PROGRESS | PR #TBD — transactional stay API, audit events and Web POS controls; CI/live verification pending |
| CI-04 | Change room allocation with audit history | IN PROGRESS | PR #494 fixes top-level transfer API routing and adds Web POS controls; CI/live/browser verification pending |
| CI-05 | Extend stay after availability validation | IN PROGRESS | PR #491 adds top-level extension action, existing overlap-checked RPC, audit event and Web POS control; CI pending |
| CI-06 | Handle early checkout | IN PROGRESS | PR #486 adds actual checkout time capture, check-in boundary validation and early/on-time/late classification; CI pending; no late-fee billing claimed |
| CI-07 | Handle late checkout and any configured charges | NOT IMPLEMENTED | — |
| CI-08 | Generate final guest bill from folio | NOT IMPLEMENTED | — |
| CI-09 | Complete checkout and close the stay exactly once | IN PROGRESS | PR #TBD — transactional stay API, audit events and Web POS controls; CI/live verification pending |
| CI-10 | Move room to Cleaning after checkout and retain full stay history | IN PROGRESS | PR #TBD — transactional stay API, audit events and Web POS controls; CI/live verification pending |

## 05 — Room Service — Food Ordering
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| RS-01 | Add a distinct Room Service order entry point | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-02 | Show room inventory with available/occupied state | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-03 | Select a specific room for a room-service order | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-04 | Show active stay and guest details for an occupied room | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-05 | Load the existing restaurant menu without duplicating catalogue data | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-06 | Support existing item variants | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-07 | Support existing customizations and add-ons | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-08 | Allow multiple separate order rounds during one stay | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-09 | Capture special instructions | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-10 | Generate a distinct KOT for each room-service round | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-11 | Route room-service orders to Kitchen POS | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-12 | Persist and display Room Service as the order source | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |
| RS-13 | Track preparing, ready and delivered status and stay-linked order history | IN PROGRESS | PR #481 ordering foundation; PR6F adds per-item instructions, tenant-scoped order history and lifecycle visibility; CI/browser/live verification pending |

## 06 — Room Folio & Guest Billing
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| RF-01 | Create one running folio per active guest stay | IN PROGRESS | PR #481 creates the tenant-scoped folio; PR6G opens it on first trusted charge posting; CI/live verification pending |
| RF-02 | Post room-service orders to the correct active folio | IN PROGRESS | PR #481 transactional Room Service order and folio posting; PR #592 order history; CI/live verification pending |
| RF-03 | Post room tariff charges by configured billing period | IN PROGRESS | PR6G server-calculates tariff from room tariff basis and actual check-in time; migration and pgTAP coverage added; deployment/E2E pending |
| RF-04 | Post food and beverage charges | IN PROGRESS | PR #481 Room Service posting and PR #503/restaurant transfer foundation; verification pending |
| RF-05 | Post laundry charges | IN PROGRESS | PR6G adds authenticated, idempotent laundry charge posting for active stays; CI/live workflow verification pending |
| RF-06 | Post configurable additional service charges | IN PROGRESS | PR6G adds validated additional-service charge entry and trusted folio RPC; CI/live verification pending |
| RF-07 | Apply authorized discounts | IN PROGRESS | PR5E settlement RPC enforces owner/manager approval, reason and immutable adjustment audit; verify end-to-end |
| RF-08 | Calculate applicable taxes transparently | IN PROGRESS | PR5D GST settings/invoice snapshot calculates CGST/SGST or IGST using configured rate; deployment/E2E pending |
| RF-09 | Show charges, payments and outstanding balance | IN PROGRESS | PR5A payment ledger + PR5E checkout workspace displays charges, payments and balance; PR6G adds charge posting UI |
| RF-10 | Support immediate settlement or post-to-folio choice | IN PROGRESS | PR5E supports venue settlement against running folio; charge posting supports posting services to folio; explicit immediate-vs-post choice verification pending |
| RF-11 | Record cash, UPI and card-terminal payments collected at venue | IN PROGRESS | PR5A/PR5E payment ledger supports cash, UPI, card and bank transfer; no online subscription checkout |
| RF-12 | Generate consolidated invoice and block posting to checked-out stays | IN PROGRESS | PR5D invoice snapshots and PR5E settlement invoice issuance; PR6G charge RPC rejects inactive/checked-out stays; deployment/E2E pending |

## 07 — Function Hall Management
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| FH-01 | Create and configure function halls | IN PROGRESS | PR #496 adds tenant-scoped web_pos_halls schema, authenticated list/create API and dedicated Web POS workspace; production deployment pending |
| FH-02 | Edit/deactivate halls without deleting booking history | IN PROGRESS | PR #496 adds tenant-scoped edit and soft-deactivation; production deployment pending |
| FH-03 | Configure capacity, including the existing 70–100-person hall | IN PROGRESS | PR #496 adds validated configurable hall capacity |
| FH-04 | Configure hall facilities/equipment | IN PROGRESS | PR #496 adds configurable hall facilities |
| FH-05 | Configure Theatre, Classroom and U-shape seating | IN PROGRESS | PR #496 adds Theatre, Classroom and U-shape options |
| FH-06 | Configure Conference and Birthday Party seating | IN PROGRESS | PR #496 adds Conference and Birthday Party options |
| FH-07 | Configure hourly, half-day and full-day rental charges | IN PROGRESS | PR #496 adds paise-denominated hourly, half-day and full-day rates |
| FH-08 | Configure hall availability and blackout periods | NOT IMPLEMENTED | — |
| FH-09 | Display booking calendar and prevent overlapping confirmed bookings | NOT IMPLEMENTED | — |

## 08 — Function Hall Event Bookings
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| EB-01 | Create event bookings | IN PROGRESS | PR #497 adds tenant-scoped booking API and dedicated Web POS booking calendar; deployment pending |
| EB-02 | Support BNI, doctor meetings and birthday parties | IN PROGRESS | PR #497 supports BNI, doctor meeting and birthday event types |
| EB-03 | Support business meetings, conferences and custom event types | IN PROGRESS | PR #497 supports business meeting, conference and other event types |
| EB-04 | Capture customer and organiser contact details | IN PROGRESS | PR #497 captures organiser name, mobile and email |
| EB-05 | Capture event date, start time and end time | IN PROGRESS | PR #497 persists timezone-aware event intervals |
| EB-06 | Capture expected guest count and validate hall capacity | IN PROGRESS | PR #497 validates expected guests against hall capacity |
| EB-07 | Assign a hall after availability validation | IN PROGRESS | PR #497 assigns a configured hall; database prevents active overlap |
| EB-08 | Capture event requirements and special instructions | IN PROGRESS | PR #497 captures event requirements |
| EB-09 | Confirm, cancel and reschedule with audit history | IN PROGRESS | PR #499 adds reschedule/edit controls and database-triggered audit events with history viewer |
| EB-10 | Record advance, outstanding amount and booking history | IN PROGRESS | PR #497 stores advances and generated outstanding balance |

## 09 — Catering & Event Packages
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| CP-01 | Create reusable catering packages | IN PROGRESS | PR #498 adds tenant-scoped package catalogue and dedicated Web POS package workspace; deployment pending |
| CP-02 | Configure per-person package pricing | IN PROGRESS | PR #498 stores per-person paise pricing |
| CP-03 | Support breakfast, lunch and dinner package sections | IN PROGRESS | PR #498 supports breakfast, lunch and dinner categories |
| CP-04 | Support snacks and beverages | IN PROGRESS | PR #498 supports snacks and beverage categories |
| CP-05 | Create BNI meeting packages | IN PROGRESS | PR #498 supports BNI package category |
| CP-06 | Create doctor meeting packages | IN PROGRESS | PR #498 supports doctor meeting package category |
| CP-07 | Create birthday party and custom packages | IN PROGRESS | PR #498 supports birthday and custom package categories |
| CP-08 | Configure minimum and maximum guest counts | IN PROGRESS | PR #498 validates minimum and maximum package guest counts |
| CP-09 | Allow additional food orders during events | NOT IMPLEMENTED | — |
| CP-10 | Calculate package quantities from confirmed guest count | NOT IMPLEMENTED | — |
| CP-11 | Generate linked catering orders/KOTs for Kitchen POS | NOT IMPLEMENTED | — |

## 10 — Function Hall Billing
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| HB-01 | Add hall rental charges | NOT IMPLEMENTED | — |
| HB-02 | Add catering package charges | NOT IMPLEMENTED | — |
| HB-03 | Add additional food orders | NOT IMPLEMENTED | — |
| HB-04 | Add equipment and facility charges | NOT IMPLEMENTED | — |
| HB-05 | Apply authorized discounts and taxes | NOT IMPLEMENTED | — |
| HB-06 | Record advances against the event account | NOT IMPLEMENTED | — |
| HB-07 | Calculate and display outstanding balance | NOT IMPLEMENTED | — |
| HB-08 | Generate consolidated event invoice | NOT IMPLEMENTED | — |
| HB-09 | Record cash, UPI and card-terminal settlement | NOT IMPLEMENTED | — |

## 11 — Kitchen POS Integration
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| KI-01 | Receive Room Service orders in existing Kitchen POS | IN PROGRESS | PR #503 adds source-aware Room Service labels and guest/room context to Kitchen POS |
| KI-02 | Receive Function Hall catering orders in existing Kitchen POS | IN PROGRESS | PR #503 adds hall-booking linkage and event context for future catering orders; order creation remains follow-up |
| KI-03 | Preserve existing Table KOT flow unchanged | REGRESSION CHECK | Must pass existing KOT regression suite |
| KI-04 | Distinguish Table, Room Service and Function Hall source types | IN PROGRESS | PR #503 adds source-specific labels in Kitchen POS |
| KI-05 | Display room number or hall/event name | IN PROGRESS | PR #503 resolves room and event labels via authenticated server-side context API |
| KI-06 | Display guest name or event reference | IN PROGRESS | PR #503 displays guest names and hall booking references |
| KI-07 | Support multiple independent KOT rounds | NOT IMPLEMENTED | — |
| KI-08 | Track preparation status per item | NOT IMPLEMENTED | — |
| KI-09 | Support Ready and Served/Delivered transitions | NOT IMPLEMENTED | — |
| KI-10 | Maintain source-linked order/KOT history | NOT IMPLEMENTED | — |

## 12 — Waiter POS Integration
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| WI-01 | Add Room Service order-taking entry point | NOT IMPLEMENTED | — |
| WI-02 | Restrict room selection to authorized staff | NOT IMPLEMENTED | — |
| WI-03 | Select only occupied/eligible rooms | NOT IMPLEMENTED | — |
| WI-04 | Display active guest and room details | NOT IMPLEMENTED | — |
| WI-05 | Allow additional room orders during an active stay | NOT IMPLEMENTED | — |
| WI-06 | Send each order round to Kitchen POS | NOT IMPLEMENTED | — |
| WI-07 | Track room-service delivery status | NOT IMPLEMENTED | — |
| WI-08 | Reject unavailable-room/inactive-stay orders and preserve Table ordering | NOT IMPLEMENTED | — |

## 13 — Master POS Dashboard
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| MD-01 | Add Room Management entry point | NOT IMPLEMENTED | — |
| MD-02 | Add Guest Management entry point | NOT IMPLEMENTED | — |
| MD-03 | Add Room Reservations entry point | NOT IMPLEMENTED | — |
| MD-04 | Add Function Hall Management entry point | NOT IMPLEMENTED | — |
| MD-05 | Add Event Bookings entry point | NOT IMPLEMENTED | — |
| MD-06 | Add Catering & Packages entry point | NOT IMPLEMENTED | — |
| MD-07 | Add Hospitality Reports entry point | NOT IMPLEMENTED | — |
| MD-08 | Show live room occupancy and available/occupied counts | NOT IMPLEMENTED | — |
| MD-09 | Show today's check-ins and checkouts | NOT IMPLEMENTED | — |
| MD-10 | Show upcoming hall bookings and today's events | NOT IMPLEMENTED | — |
| MD-11 | Show pending room-service orders | NOT IMPLEMENTED | — |
| MD-12 | Show outstanding guest and event balances | NOT IMPLEMENTED | — |

## 14 — Hospitality Reports & Analytics
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| HA-01 | Room revenue report | NOT IMPLEMENTED | — |
| HA-02 | Room occupancy report | NOT IMPLEMENTED | — |
| HA-03 | Guest stay history report | NOT IMPLEMENTED | — |
| HA-04 | Room-service sales report | NOT IMPLEMENTED | — |
| HA-05 | Average room revenue metric with documented formula | NOT IMPLEMENTED | — |
| HA-06 | Function hall rental revenue report | NOT IMPLEMENTED | — |
| HA-07 | Event booking revenue report | NOT IMPLEMENTED | — |
| HA-08 | Catering revenue report | NOT IMPLEMENTED | — |
| HA-09 | Food sales by event report | NOT IMPLEMENTED | — |
| HA-10 | Outstanding guest balance report | NOT IMPLEMENTED | — |
| HA-11 | Outstanding event balance report | NOT IMPLEMENTED | — |
| HA-12 | Daily, weekly and monthly report periods | NOT IMPLEMENTED | — |
| HA-13 | Consolidated restaurant, hotel and function hall revenue without double counting | NOT IMPLEMENTED | — |

## 15 — Database & Backend
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| DB-01 | Create web_pos_rooms | NOT IMPLEMENTED | — |
| DB-02 | Create web_pos_room_types | NOT IMPLEMENTED | — |
| DB-03 | Create web_pos_guests | NOT IMPLEMENTED | — |
| DB-04 | Create web_pos_room_reservations | NOT IMPLEMENTED | — |
| DB-05 | Create web_pos_guest_stays | NOT IMPLEMENTED | — |
| DB-06 | Create web_pos_room_folios | NOT IMPLEMENTED | — |
| DB-07 | Create web_pos_folio_entries | NOT IMPLEMENTED | — |
| DB-08 | Create web_pos_halls | NOT IMPLEMENTED | — |
| DB-09 | Create web_pos_hall_bookings | NOT IMPLEMENTED | — |
| DB-10 | Create web_pos_event_packages | NOT IMPLEMENTED | — |
| DB-11 | Create web_pos_event_orders | NOT IMPLEMENTED | — |
| DB-12 | Create web_pos_housekeeping | NOT IMPLEMENTED | — |
| DB-13 | Enforce tenant isolation and RLS on all Hospitality tables/views/functions | IN PROGRESS | PR #396 starts with request/entitlement tables; all operational tables remain future work |
| DB-14 | Enforce server-side role/entitlement authorization and validation | IN PROGRESS | PR #396 adds owner/admin API authorization and tenant entitlement predicate; role matrix remains future work |
| DB-15 | Add secure transactional RPCs and audit history | IN PROGRESS | PR #396 adds atomic request/admin transition RPCs and entitlement event ledger |
| DB-16 | Add foreign keys, uniqueness constraints and query indexes | NOT IMPLEMENTED | — |
| DB-17 | Prevent duplicate charges, booking overlaps and invalid timezone/date transitions; provide ordered reversible-safe migrations | NOT IMPLEMENTED | — |

## 16 — Permissions & Staff Access
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| PA-01 | Owner has full Hospitality access for entitled tenant | NOT IMPLEMENTED | — |
| PA-02 | Manager can manage rooms, guests, halls and events | NOT IMPLEMENTED | — |
| PA-03 | Receptionist can manage reservations and guest check-in/out | NOT IMPLEMENTED | — |
| PA-04 | Waiter can take room-service orders and deliver them | NOT IMPLEMENTED | — |
| PA-05 | Kitchen can prepare and update Hospitality KOT status | NOT IMPLEMENTED | — |
| PA-06 | Cashier can access guest and event billing/settlement | NOT IMPLEMENTED | — |
| PA-07 | Configure Hospitality permissions independently from existing Web POS roles | NOT IMPLEMENTED | — |
| PA-08 | Enforce least privilege in UI and backend, including direct RPC/API calls | NOT IMPLEMENTED | — |

## 17 — UI & User Experience
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| UX-01 | Follow existing Funtastik POS visual design | NOT IMPLEMENTED | — |
| UX-02 | Give each Hospitality module its own dedicated page | IN PROGRESS | PR #397 adds dedicated Hospitality access page; operational module pages remain future work |
| UX-03 | Tile navigation opens only the selected module, not all modules together | NOT IMPLEMENTED | — |
| UX-04 | Responsive laptop layout | NOT IMPLEMENTED | — |
| UX-05 | Responsive tablet and mobile layouts | NOT IMPLEMENTED | — |
| UX-06 | Maintain compact layouts and full browser width | NOT IMPLEMENTED | — |
| UX-07 | Provide visual room and hall grids | NOT IMPLEMENTED | — |
| UX-08 | Provide reservation and event calendars | IN PROGRESS | PR #420 adds date-range and status-filtered reservation workspace; month-grid calendar and event calendar pending |
| UX-09 | Provide search, filters and pagination | NOT IMPLEMENTED | — |
| UX-10 | Provide loading, empty, success and error states; no dummy/placeholder functionality | NOT IMPLEMENTED | — |

## 18 — Testing & Delivery
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| TD-01 | Test room creation | NOT IMPLEMENTED | — |
| TD-02 | Test room editing and lifecycle | NOT IMPLEMENTED | — |
| TD-03 | Test reservation overlap prevention | NOT IMPLEMENTED | — |
| TD-04 | Test guest check-in and checkout | NOT IMPLEMENTED | — |
| TD-05 | Test multiple food orders against one active room stay | NOT IMPLEMENTED | — |
| TD-06 | Test multiple independent KOT rounds | NOT IMPLEMENTED | — |
| TD-07 | Test folio calculations and duplicate-charge prevention | NOT IMPLEMENTED | — |
| TD-08 | Test immediate payment and checkout settlement | NOT IMPLEMENTED | — |
| TD-09 | Test hall booking conflict prevention | NOT IMPLEMENTED | — |
| TD-10 | Test event package quantities and pricing | NOT IMPLEMENTED | — |
| TD-11 | Test catering order delivery to Kitchen POS | NOT IMPLEMENTED | — |
| TD-12 | Test role permissions | NOT IMPLEMENTED | — |
| TD-13 | Test tenant isolation and unauthorized direct API/RPC access | NOT IMPLEMENTED | — |
| TD-14 | Test reports against actual database records | NOT IMPLEMENTED | — |
| TD-15 | Run Web POS E2E and existing Flutter CI; resolve failures and merge only verified PRs | NOT IMPLEMENTED | — |

## Separate Hospitality commercial entitlement (cross-cutting release gate)
These requirements are additional to the 190 operational acceptance items above.
| ID | Atomic acceptance requirement | Status | Evidence / PR |
|---|---|---|---|
| ENT-01 | Show Hospitality Management tile after login for eligible restaurant accounts | IN PROGRESS | PR #397 adds dashboard tile; CI/live verification pending |
| ENT-02 | Show locked state until Platform Admin activation | IN PROGRESS | PR #397 adds locked landing page; backend deployment/live verification pending |
| ENT-03 | Let restaurant owner submit an activation request | IN PROGRESS | PR #396 backend request API; PR #397 owner UI; deployment pending |
| ENT-04 | Record external/offline payment reference and verification evidence | IN PROGRESS | PR #396 schema/API; PR #397 Super Admin form; live verification pending |
| ENT-05 | Restrict grant/revoke/renew/suspend actions to the designated Platform Super Admin | IN PROGRESS | PR #396 API checks active platform_admins; PR #397 admin controls; deployment/test pending |
| ENT-06 | Store tenant-scoped entitlement status, start date and expiry date | IN PROGRESS | PR #396 migration; live migration pending |
| ENT-07 | Enforce entitlement on backend for every Hospitality data operation | IN PROGRESS | PR #396 adds tenant membership + active-date check function; all future Hospitality RPCs must enforce it |
| ENT-08 | Support approve, activate, renew, suspend, revoke and expire lifecycle | IN PROGRESS | PR #396 API actions; PR #397 partial admin UI; rejection/revocation UI and tests pending |
| ENT-09 | Audit every entitlement and payment-verification action | IN PROGRESS | PR #396 event ledger; audit completeness and live verification pending |
| ENT-10 | Ensure no website checkout/payment gateway is added; record only venue-collected payment methods | NOT IMPLEMENTED | — |

## PR and deployment log
| PR | Scope | CI | Merge | Live migration | Browser verification |
| #449 | Room Management UI: create/edit, room inventory grid, filters, status and deactivation controls | Running | Open | Existing schema/API only; live deployment not verified | Pending |
|---|---|---|---|---|---|
| #396 | Hospitality entitlement schema and protected API | Pending | Open | Pending | Pending |
| #397 | Hospitality dashboard entry and Super Admin activation UI | Pending | Open (draft) | Pending | Pending |
| #405 | Room types and tenant-scoped room inventory schema; RM-01–RM-16 in progress | Pending | Open (draft) | Pending | Pending |
| #407 | Tenant-authorized room list/create/update/status/deactivate API; depends on #396 and #405 | Pending | Open (draft) | Pending | Pending |
| #410 | Guest profile and restricted identity-document metadata schema; GM-01–GM-08 in progress | Pending | Open (draft) | Pending | Pending |
| #411 | Tenant-authorized guest profile and document metadata API; depends on #410 | Pending | Open (draft) | Pending | Pending |

## Update protocol
For every PR: list the exact requirement IDs completed/partially completed; link tests and changed files; record CI result; record migration application status; record live browser verification status. Keep incomplete IDs open. Recalculate the summary counts whenever statuses change.
