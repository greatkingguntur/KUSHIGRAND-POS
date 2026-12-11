# PR1 — Payroll Foundation & Database

This PR establishes the tenant-scoped database foundation. Payroll runs, payslips, tax calculations, statutory filings and payment execution are later phases.

## Included
- Employee salary profiles with employee code, identity/contact, department, designation, joining/status, effective dates, basic/gross salary and currency.
- Salary structures with pay frequency and currency.
- Reusable earning, allowance, deduction and employer-contribution components.
- Effective-dated employee-to-component assignments.
- Restaurant-scoped composite foreign keys and uniqueness constraints.
- RLS on all payroll tables. Owners/managers and members explicitly granted payroll.manage or payroll.admin can manage payroll data; only these users can read payroll audit history.
- Automatic insert/update/delete audit records.

## Tables
- payroll_employee_salary_profiles
- payroll_salary_structures
- payroll_salary_components
- payroll_employee_salary_components
- payroll_audit_history

## Validation
Supabase migration test checks table creation, RLS enablement, permission helper and audit trigger.
