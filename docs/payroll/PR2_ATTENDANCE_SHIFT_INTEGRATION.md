# PR2 — Attendance & Shift Integration

PR2 extends the payroll foundation with attendance, scheduled shifts, leave and review workflows.

## Included
- Shift templates with start/end times, break duration and configurable late-arrival grace period.
- Effective-dated employee shift assignments by day of week, including weekly-off days.
- Payroll attendance records linked to employee salary profiles and source Web POS attendance rows.
- Automatic synchronization from existing Web POS clock-in/clock-out events. The employee must have a payroll salary profile linked to the same auth user and restaurant.
- Late arrival, early departure and overtime minutes calculated against the assigned shift. Overnight shifts are supported.
- Paid/unpaid leave types and employee leave requests with manager approval/rejection.
- Employee-submitted attendance corrections with manager approval/rejection.
- Restaurant-scoped foreign keys, RLS and payroll audit history.

## Security
Payroll managers use `can_manage_payroll(restaurant_id)`. Employees can read their own attendance and submit leave/correction requests only for their linked payroll profile. Approval/update paths are restricted to payroll managers.

## Notes
- Clock events are mirrored; the existing Web POS clock-in/clock-out workflow remains the source of truth.
- Payroll run calculation, salary proration, statutory/tax calculations, payslip generation and payment execution remain out of scope.
