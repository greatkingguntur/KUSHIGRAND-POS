# PR8 — Web POS Payroll UI

## Delivered
- Payroll dashboard with active employee, attendance, approval and outstanding-payment indicators.
- Employee salary profile creation, editing, search, employment status and effective-dated salary revisions through the existing profile trigger.
- Attendance history with date filters, pending leave requests and attendance correction review.
- Monthly payroll generation, employee salary breakdown, validation, submission, approval/rejection and locking using the existing PR4/PR5 RPCs.
- Salary payment entry using the PR6 append-only ledger RPC, partial/pending/paid tracking and printable payslips with payment history.
- Payroll expenditure, department salary, payment status, monthly and annual report views with CSV export.
- Dashboard navigation entry, public-site validation and automated Web POS contract tests.

## Data and security
- Uses the existing PR1–PR7 payroll schema and RPC contracts; no duplicate payroll calculation or payment logic is introduced.
- The page resolves the signed-in user's active restaurant membership and requires owner/manager or explicit payroll.manage/payroll.admin permission.
- All reads are filtered to the selected restaurant and remain subject to the database's tenant-scoped RLS.
- Payroll generation, approval, locking and salary payment use the existing permission-checked database functions.
- Attendance remains sourced from the existing Web POS attendance clock events mirrored into payroll attendance records.
- Payslips are rendered from persisted calculation and payment values; the browser print dialog can save them as PDF.

## Validation
- Public-site validation includes payroll.html and its Payroll Management workspace heading.
- Web POS CI includes static contract tests for page modules, data contracts, workflow RPCs and dashboard navigation.
- Required release checks: Cloud Database CI, Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages, Web POS CI.
