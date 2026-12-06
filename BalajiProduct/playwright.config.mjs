import { defineConfig } from "@playwright/test";
export default defineConfig({
  testDir: "./tests/e2e",
  timeout: 30000,
  expect: { timeout: 5000 },
  fullyParallel: true,
  reporter: "list",
  use: { baseURL: "http://127.0.0.1:4173", headless: true },
  webServer: {
    command: "node scripts/serve-static.mjs",
    url: "http://127.0.0.1:4173/BalajiProduct/login.html",
    reuseExistingServer: !process.env.CI,
    timeout: 10000
  }
});
