import { isPaymentTerminalRole } from "./authorization.ts";

Deno.test("Master and Billing terminals may use Razorpay checkout", () => {
  if (!isPaymentTerminalRole("master") || !isPaymentTerminalRole("billing")) {
    throw new Error("Master and Billing roles must be allowed.");
  }
});

Deno.test("Waiter, Kitchen, unknown and missing roles cannot use Razorpay checkout", () => {
  for (const role of ["waiter", "kitchen", "owner", "manager", "", null, undefined]) {
    if (isPaymentTerminalRole(role)) {
      throw new Error(`Unexpected payment access for role: ${String(role)}`);
    }
  }
});
