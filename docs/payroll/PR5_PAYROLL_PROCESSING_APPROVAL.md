# PR5 — Payroll Processing & Approval

## Scope
- Generate monthly payroll periods using the PR4 calculation engine.
- Present employee-wise salary details through `payroll_employee_salary_breakdown`.
- Submit validated payroll for review; approve or reject with reviewer note.
- Lock approved payroll and reopen locked payroll only through an authorized payroll-manager RPC with a mandatory reason.
- Bulk-generate monthly payroll for a selected set of restaurant tenants, returning per-tenant success/error results.
- Preserve an append-only processing history for generation, submission, review, locking and reopening.

## Safety and consistency
- Calculation values remain in PR4 calculation-run/item records; this workflow does not duplicate or mutate salary totals.
- A payroll run cannot be submitted until PR4 validation succeeds.
- Only submitted runs can be reviewed; only approved runs can be locked; only locked runs can be reopened.
- Reopening records actor, timestamp and reason, and preserves prior approval/lock history.
- All reads are tenant-scoped through `can_manage_payroll`; state transitions are security-definer RPCs with explicit permission checks.
- Bulk generation reports individual tenant failures without hiding successful results.

## Out of scope
Payslip rendering, bank transfer/payment execution, statutory tax filing and accounting exports.
