# Hotel POS master feature tracker — PR 1

This tracker defines the 49 feature commitments for PR 1 (modules 1–7). A feature is only complete when the UI/API, persistence, validation, permissions and relevant tests are present.

## Module 1 — Hotel Profile & Configuration (7)
- [x] 1. Create a hotel property profile linked to an existing Funtastik business membership.
- [x] 2. Store display name and legal name.
- [x] 3. Store property code and description/settings JSON.
- [x] 4. Store phone, email and website.
- [x] 5. Store address, city, state, postal code and country.
- [x] 6. Configure timezone, currency, check-in and checkout times.
- [x] 7. Configure tax registration reference and invoice prefix/footer.

## Module 2 — Buildings & Floors (7)
- [x] 8. Create and list buildings.
- [x] 9. Configure building code and description.
- [x] 10. Activate/deactivate buildings through the data model.
- [x] 11. Create floors under a building.
- [x] 12. Configure floor number and display order.
- [x] 13. Enforce building/floor ownership within the same hotel.
- [x] 14. Display building and floor inventory in the admin workspace.

## Module 3 — Room Types & Amenities (7)
- [x] 15. Create room types with unique hotel-scoped code/name.
- [x] 16. Configure room type description.
- [x] 17. Configure adult and child capacity.
- [x] 18. Configure base occupancy and bed configuration.
- [x] 19. Store room size.
- [x] 20. Create hotel amenities by category.
- [x] 21. Link amenities to room types through a hotel-scoped relation.

## Module 4 — Room Configuration (7)
- [x] 22. Create rooms with unique hotel-scoped room numbers.
- [x] 23. Assign rooms to a building and floor.
- [x] 24. Assign a room type.
- [x] 25. Configure room name and notes.
- [x] 26. Configure operational status.
- [x] 27. Configure housekeeping status.
- [x] 28. Display room inventory with floor, type and status.

## Module 5 — Tariff & Pricing Management (7)
- [x] 29. Create named tariff plans with unique hotel-scoped codes.
- [x] 30. Assign tariff plans to room types.
- [x] 31. Configure base nightly rate.
- [x] 32. Configure extra adult and child rates.
- [x] 33. Configure standard, non-refundable, corporate, seasonal and custom plans.
- [x] 34. Configure effective date ranges.
- [x] 35. Configure tax-inclusive pricing and active status.

## Module 6 — Staff & Permissions (7)
- [x] 36. Create hotel staff profiles.
- [x] 37. Store staff contact details.
- [x] 38. Store job title and department.
- [x] 39. Track employment status.
- [x] 40. Seed hotel permission catalogue.
- [x] 41. Create hotel-scoped roles.
- [x] 42. Associate roles, permissions and staff assignments with hotel-scoped foreign keys.

## Module 7 — Hotel Dashboard (7)
- [x] 43. Add a separate Hotel Master POS entry point.
- [x] 44. Provide a hotel administration overview.
- [x] 45. Show building and floor counts.
- [x] 46. Show room-type and room inventory counts.
- [x] 47. Show setup checklist and completion context.
- [x] 48. Provide navigation to all administration modules.
- [x] 49. Provide responsive desktop, tablet and mobile administration layouts.

## Delivery and verification
- Database migration: `supabase/migrations/202612220001_hotel_foundation_administration.sql`
- Admin workspace: `BalajiProduct/hotel-master-pos.html`
- Dashboard entry: `BalajiProduct/dashboard.html`
- Scope note: This PR establishes administration/configuration foundations. Operational reservations, guest stays, billing, housekeeping and laundry are assigned to later PRs.
- [ ] Apply migration in a test Supabase project and run SQL/RLS tests.
- [ ] Run website CI and browser tests.
- [ ] Verify the owner/manager access path using an actual hotel business profile.
