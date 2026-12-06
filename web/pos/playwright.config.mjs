import { defineConfig } from "@playwright/test";
export default defineConfig({
 testDir:"./tests",
 testMatch:"browser-auth.spec.mjs",
 fullyParallel:true,
 reporter:"list",
 use:{baseURL:"http://127.0.0.1:4173",browserName:"chromium"},
 webServer:{command:"node tests/static-server.mjs",url:"http://127.0.0.1:4173/web/pos/index.html",reuseExistingServer:!process.env.CI,timeout:30000}
});
