# Hotel POS PR3 — Customer Data (Modules 14–17)

Scope: 28 acceptance features across four modules, seven features each. This tracker separates repository implementation from live production acceptance.

## Module 14 — Guest Registration (7)
- [x] 14.1 Register a guest with a required full name.
- [x] 14.2 Capture phone and/or email; require at least one contact method.
- [x] 14.3 Capture residential address, city, state and country.
- [x] 14.4 Capture date of birth with future-date validation.
- [x] 14.5 Capture optional gender and nationality.
- [x] 14.6 Capture company, preferred language and emergency contact.
- [x] 14.7 Capture accessibility/accommodation notes and registration notes.

## Module 15 — Guest Profiles & Directory (7)
- [x] 15.1 Search guest directory by name, phone, email and guest reference.
- [x] 15.2 Filter and sort by active/archived, nationality, city and company.
- [x] 15.3 View a complete guest profile summary.
- [x] 15.4 Edit guest profile with validation and change audit.
- [x] 15.5 Merge duplicate profiles safely with reservation/history reassignment.
- [x] 15.6 Archive and restore profiles without deleting stay history.
- [x] 15.7 Export filtered guest directory with permission checks and sensitive-field exclusions.

## Module 16 — Guest Documents & Identity (7)
- [x] 16.1 Upload identity documents using private storage and signed upload URLs.
- [x] 16.2 Support PDF, JPEG and PNG with file-size/type validation.
- [x] 16.3 Associate documents with the correct hotel and guest.
- [x] 16.4 View/download documents only through short-lived signed URLs.
- [x] 16.5 Track document type, masked reference, expiry date and verification state.
- [x] 16.6 Verify, reject, replace and expire documents with actor/time audit.
- [x] 16.7 Enforce owner/manager permissions and prevent public bucket access.

## Module 17 — Guest History & CRM (7)
- [x] 17.1 View chronological reservations, stays, room moves and checkout history.
- [x] 17.2 Show lifetime stay count, nights and spend from persisted records.
- [x] 17.3 Record guest preferences and service notes with timestamps.
- [x] 17.4 Track complaints, service recovery and follow-up status.
- [x] 17.5 Track guest tags, VIP status and consent/preferences.
- [x] 17.6 Search/filter guest history and CRM activity by date/type/status.
- [x] 17.7 Provide hotel-scoped CRM reports and export without exposing identity documents.

## Delivery batches
- PR3A — Guest Registration: structured registration fields and validation.
- PR3B — Guest Profiles & Directory: directory search, filters, profile detail, safe edit/archive/restore and duplicate handling.
- PR3C — Guest Documents & Identity: private document vault, verification lifecycle and audit.
- PR3D — Guest History & CRM: unified stay timeline, guest value metrics, preferences, service recovery and CRM reporting.

## Implemented UI and data layers
- Customer Data POS: `BalajiProduct/hotel-customer-data.html`.
- Private identity vault: `BalajiProduct/hotel-guest-documents.html`.
- Guest CRM/history: `BalajiProduct/hotel-guest-crm.html`.
- Guest directory, documents, preferences, service cases, tags, consent and timeline use hotel-scoped Supabase tables/RLS.
- Repository implementation is not the same as production rollout or live hotel acceptance.

## Verification gates
- [ ] Cloud Database CI and pgTAP tests pass for each migration.
- [ ] Public website validation and authenticated browser E2E pass.
- [ ] Verify hotel tenant isolation with at least two hotel tenants.
- [ ] Verify role permissions for owner, manager and non-admin staff.
- [ ] Apply migrations and run end-to-end acceptance in a disposable Supabase project.
- [ ] Production Supabase rollout and live hotel acceptance remain a separate operational sign-off.
