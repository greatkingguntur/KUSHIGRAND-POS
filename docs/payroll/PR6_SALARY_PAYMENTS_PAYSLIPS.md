# PR6 — Salary Payments & Payslips

## Scope
- Record salary disbursements using cash, bank transfer or UPI.
- Support multiple partial payments and full settlement against each employee's approved payroll line.
- Show paid, partially paid and pending balances.
- Capture payment reference, payment date, notes and recording user.
- Expose employee salary/payment history and payment balances.
- Generate, download and print employee payslips from the Flutter PDF utility.

## Data contract
- `payroll_salary_payments` is an append-only payment ledger. Each row is one disbursement; do not overwrite earlier partial payments.
- `record_payroll_salary_payment` validates payroll manager access, requires the PR5 workflow to be locked, verifies employee/run membership, and rejects amounts above the remaining net salary.
- `payroll_salary_payment_balances` calculates paid and pending amounts and a pending/partially_paid/paid status.
- `payroll_employee_salary_history` exposes payroll-period totals and each payment reference/date/method.
- RLS is tenant-scoped through `can_manage_payroll`. Payment rows are read-only to authenticated clients; writes go through the validated RPC.

## Payslip
The Flutter `PayrollPayslipPdf` utility builds a branded PDF from a salary breakdown and payment ledger supplied by the caller. It supports preview/print and share/download via the platform printing/share sheet. The PDF shows earnings, deductions, net pay, paid-to-date, pending amount, and payment entries. It does not invent statutory tax deductions; it prints the amounts already calculated by PR4.

## Operational rules
- Only locked/approved payroll can be paid.
- Each partial payment is retained as a separate ledger event.
- Total payments cannot exceed the employee's net pay.
- Use a bank/UPI reference where available; references are unique per restaurant and payment channel.
