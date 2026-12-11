# PR3 — Salary Structure Management

## Included
- Monthly, daily and hourly salary basis on employee salary profiles.
- Existing basic salary, gross salary, salary structures and configurable earning, allowance, deduction and employer-contribution components retained.
- Employee-specific component amounts and percentage settings retained through the existing employee component assignments.
- Effective-dated salary revision history, automatically captured when salary basis, structure, pay frequency, basic/gross salary, currency or effective date changes.
- Revision snapshots include the employee's effective component assignments at the revision date.
- Department-level salary defaults with salary structure, salary basis, default basic salary and currency.
- Department-level component defaults support fixed amounts and percentages.
- Restaurant-scoped foreign keys, RLS and manager-only configuration access.

## Compatibility
- Existing salary profiles default to monthly basis.
- Existing payroll foundation tables and attendance/shift integration are extended additively.
- Payroll calculation, payslip generation, statutory/tax calculations and payment execution remain outside PR3.

## Validation
- pgTAP coverage checks salary basis, revision capture, department defaults, indexes, RLS and tenant-scoped relationships.
