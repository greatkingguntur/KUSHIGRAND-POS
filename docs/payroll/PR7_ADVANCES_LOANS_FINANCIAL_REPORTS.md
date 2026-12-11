# PR7 — Advances, Loans & Financial Reports

## Finance operations
- Employee advances are issued through a manager-authorized RPC and split into dated repayment installments.
- Employee loans support principal, annual flat interest rate, term, first due date and generated monthly repayment schedule.
- Repayments are append-only ledger entries with cash, bank, UPI or payroll-deduction method, payment date and optional reference.
- Bonus and incentive entries are recorded as pending earning adjustments for the selected payroll period; the existing PR4 approval/finalization process controls their application.
- Finance balances derive outstanding principal from scheduled installments and recorded repayments.

## Reporting
- Payroll expenditure by payroll run, department and designation.
- Department-wise gross, deductions, net, paid and pending totals.
- Pending/partially-paid/paid employee payment status.
- Monthly and annual payroll summaries, grouped by currency.
- Views are read-only and use security-invoker semantics with tenant-scoped RLS on source tables.

## Access and controls
- Creation and repayment writes are exposed through can_manage_payroll-guarded RPCs.
- Finance tables are not directly writable by authenticated clients.
- Each repayment is retained as a separate ledger event; overpayment beyond the installment balance is rejected.
- Advances and loans use restaurant-scoped employee foreign keys and unique reference numbers.
- Bonuses/incentives are queued as pending adjustments and are not included in payroll until approved and finalized through the existing payroll workflow.

## Scope note
The finance/reporting data contracts and secure RPCs are delivered in this PR. Existing Flutter payslip generation remains in PR6; these report views are available to the payroll UI/repository for presentation.
