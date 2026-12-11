import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),"../../..");
const html=await readFile(path.join(root,"BalajiProduct/payroll.html"),"utf8");
const js=await readFile(path.join(root,"BalajiProduct/payroll.js"),"utf8");
test("Payroll workspace exposes all requested web modules",()=>{
 for(const label of ["Overview","Salary Profiles","Attendance & Leave","Payroll Processing","Payments & Payslips","Reports & Exports"])assert.ok(html.includes(label),`missing ${label} module`);
});
test("Payroll workspace uses existing secure payroll data contracts",()=>{
 for(const name of ["payroll_employee_salary_profiles","payroll_attendance_records","payroll_employee_salary_breakdown","payroll_salary_payment_balances"])assert.ok(js.includes(name),`missing data contract ${name}`);
 for(const name of ["payroll_expenditure_report","payroll_department_salary_report","payroll_payment_status_report","payroll_monthly_annual_summary"])assert.ok(html.includes(`value="${name}"`),`missing report view ${name}`);
 for(const rpc of ["generate_monthly_payroll","validate_payroll_run","submit_payroll_for_approval","review_payroll_run","lock_payroll_run","record_payroll_salary_payment"])assert.ok(js.includes(rpc),`missing RPC ${rpc}`);
});
test("Payroll Management is available inside More, not on the main dashboard",async()=>{
 const dashboard=await readFile(path.join(root,"BalajiProduct/dashboard.html"),"utf8");
 const more=await readFile(path.join(root,"BalajiProduct/more.html"),"utf8");
 assert.doesNotMatch(dashboard,/href="payroll\.html"/);
 assert.match(more,/<a href="payroll\.html">💼<span>Payroll Management<\/span>/);
});
