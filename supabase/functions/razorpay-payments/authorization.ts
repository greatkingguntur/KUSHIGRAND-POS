/** Only these terminal roles may initiate or verify customer payments. */
export function isPaymentTerminalRole(appRole: unknown): boolean {
  return appRole === "master" || appRole === "billing";
}
