# Hotel POS master feature tracker — PR 1 completion

PR1 defines 49 acceptance features across modules 1–7. A feature is complete only when its workflow is usable end-to-end, persisted, validated, protected by the correct permissions, and covered by a relevant automated test. A schema column or table alone is not completion.

**Current honest status:** The merged PR #510 provides the initial schema and create/list administration foundation. It does not complete all 49 acceptance features. The unchecked items below remain open until implementation and verification are delivered by the PR1 completion series.

## Module 1 — Hotel Profile & Configuration (7)
- [ ] 1. Create a hotel property profile linked to an existing Funtastik business membership (create path exists; real owner/manager workflow needs integration verification).
- [ ] 2. Store and edit display name and legal name.
- [ ] 3. Store and edit property code and description/settings JSON (description/settings form workflow missing).
- [ ] 4. Store and edit phone, email and website.
- [ ] 5. Store and edit address, city, state, postal code and country.
- [ ] 6. Configure and validate timezone, currency, check-in and checkout times.
- [ ] 7. Configure and validate tax registration reference and invoice prefix/footer.

## Module 2 — Buildings & Floors (7)
- [ ] 8. Create, list and edit buildings.
- [ ] 9. Configure and edit building code and description.
- [ ] 10. Activate/deactivate buildings through a usable admin workflow (data column exists; UI missing).
- [ ] 11. Create, list and edit floors under a building.
- [ ] 12. Configure floor number and display order (display-order UI missing).
- [ ] 13. Enforce building/floor ownership within the same hotel (composite foreign keys exist; RLS integration tests pending).
- [ ] 14. Display building and floor inventory with management actions.

## Module 3 — Room Types & Amenities (7)
- [ ] 15. Create, list and edit room types with unique hotel-scoped code/name.
- [ ] 16. Configure and edit room type description.
- [ ] 17. Configure and validate adult and child capacity.
- [ ] 18. Configure and edit base occupancy and bed configuration.
- [ ] 19. Store and edit room size.
- [ ] 20. Create, list, edit and deactivate hotel amenities by category.
- [ ] 21. Assign and remove amenities from room types (relation table exists; assignment UI missing).

## Module 4 — Room Configuration (7)
- [ ] 22. Create, list and edit rooms with unique hotel-scoped room numbers.
- [ ] 23. Assign rooms to a building and floor and support reassignment safely.
- [ ] 24. Assign and change a room type.
- [ ] 25. Configure and edit room name and notes.
- [ ] 26. Configure all operational statuses: Available, Reserved, Occupied, Cleaning and Maintenance.
- [ ] 27. Configure all housekeeping statuses: Clean, Dirty, Inspected, In Progress and Out of Order.
- [ ] 28. Display room inventory with floor, type and operational/housekeeping status.

## Module 5 — Tariff & Pricing Management (7)
- [ ] 29. Create, list and edit named tariff plans with unique hotel-scoped codes.
- [ ] 30. Assign and change tariff plans for room types.
- [ ] 31. Configure and validate base nightly rate.
- [ ] 32. Configure and validate extra adult and child rates.
- [ ] 33. Configure standard, non-refundable, corporate, seasonal and custom plans.
- [ ] 34. Configure, validate and enforce effective date ranges.
- [ ] 35. Configure tax-inclusive pricing, active status and days-of-week applicability.

## Module 6 — Staff & Permissions (7)
- [ ] 36. Create, list and edit hotel staff profiles.
- [ ] 37. Store and validate staff contact details.
- [ ] 38. Store and edit job title and department.
- [ ] 39. Track and change employment status.
- [ ] 40. Seed and expose the hotel permission catalogue safely.
- [ ] 41. Create, edit and deactivate hotel-scoped roles.
- [ ] 42. Assign permissions to roles and roles to staff, with hotel-scoped authorization (schema exists; UI/workflow missing).

## Module 7 — Hotel Dashboard (7)
- [ ] 43. Add a separate Hotel Master POS entry point (implemented; regression verification remains).
- [ ] 44. Provide a usable hotel administration overview.
- [ ] 45. Show accurate building and floor counts.
- [ ] 46. Show accurate room-type and room inventory counts, including status breakdowns.
- [ ] 47. Provide a setup checklist based on actual required configuration, not record counts alone.
- [ ] 48. Provide working navigation to all administration modules.
- [ ] 49. Provide responsive and accessible desktop, tablet and mobile administration layouts.

## PR1 completion delivery plan
- PR1A: correct acceptance tracker and add repeatable schema/migration smoke checks.
- PR1B: complete profile/building/floor/room-type/amenity/room/tariff CRUD and status workflows.
- PR1C: complete staff, role, permission and assignment workflows; harden hotel dashboard and RLS tests.
- PR1D (if required): close remaining browser/accessibility/integration defects found by CI and live test-project verification.

## Verification gates
- [ ] Validate migration ordering and apply the migration in a disposable/test Supabase project.
- [ ] Run SQL schema, constraints and RLS isolation tests using two separate hotel tenants.
- [ ] Verify owner, manager and non-admin membership access paths.
- [ ] Run website validation, auth E2E, database CI and Flutter regression CI.
- [ ] Perform browser-level CRUD tests for all seven modules.
- [ ] Verify existing Restaurant POS behavior remains unchanged.

## Scope boundary
Reservations, guest stays, front-desk check-in/out, guest billing, housekeeping task operations, laundry and online booking are not PR1 features; they belong to later Hotel POS modules.
