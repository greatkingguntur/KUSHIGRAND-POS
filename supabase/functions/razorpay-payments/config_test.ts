import { resolveRazorpayMode } from "./config.ts";

Deno.test("Razorpay test mode requires a test key", () => {
  if (resolveRazorpayMode("test", "rzp_test_example") !== "test") throw new Error("Expected test mode.");
});

Deno.test("Razorpay live mode accepts only a live key", () => {
  if (resolveRazorpayMode("live", "rzp_live_example") !== "live") throw new Error("Expected live mode.");
});

Deno.test("Razorpay mode fails closed for missing or mismatched configuration", () => {
  const invalid: Array<[string | undefined, string | undefined]> = [
    [undefined, "rzp_test_example"],
    ["", "rzp_test_example"],
    ["production", "rzp_live_example"],
    ["live", "rzp_test_example"],
    ["test", "rzp_live_example"],
    ["live", undefined],
    ["test", undefined],
  ];
  for (const [mode, key] of invalid) {
    if (resolveRazorpayMode(mode, key) !== null) {
      throw new Error(`Unexpected accepted Razorpay configuration: ${String(mode)} / ${String(key)}`);
    }
  }
});
