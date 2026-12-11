# PR4 — Payroll Calculation Engine

## Included
- Idempotent payroll run creation by restaurant and pay period.
- Monthly salary proration for explicitly recorded unpaid absences and half-days; daily salary uses payable attendance units; hourly salary uses clocked minutes.
- Paid leave is payable only when an approved paid leave request overlaps the attendance date.
- Overtime pay uses recorded overtime minutes, derived hourly rate and configurable multiplier (default 1.5x).
- Active employee salary components calculate fixed or percentage earnings and deductions.
- Approved bonuses, incentives, adjustments, advances and loan installments apply to their configured payroll period.
- Draft recalculation, validation and explicit finalization. Finalization marks approved adjustments as applied and prevents recalculation.
- Tenant-scoped foreign keys, RLS and manager-only execution.

## Calculation rules
- Monthly basic pay = monthly basic salary / period calendar days × (period days − recorded unpaid day units).
- Daily basic pay = daily rate × recorded payable attendance units.
- Hourly basic pay = hourly rate × (clocked minutes − overtime minutes) / 60.
- Overtime = overtime minutes / 60 × derived hourly rate × configured multiplier.
- Net pay = max(0, gross pay − deductions).
- Missing attendance rows do not create automatic absence deductions; attendance must be complete before validation.
- Tax, statutory deductions, payslips, disbursement and bank exports are outside PR4.

## Workflow
1. Create or recalculate a draft using calculate_payroll_run(restaurant_id, period_start, period_end).
2. Review employee lines and totals.
3. Call validate_payroll_run(run_id). False leaves the run in draft with validation errors.
4. Call finalize_payroll_run(run_id) only after review.
