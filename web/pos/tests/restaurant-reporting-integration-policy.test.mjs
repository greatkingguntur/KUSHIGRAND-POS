import test from "node:test";
import assert from "node:assert/strict";
import {assertTenantReportDatasets} from "../js/restaurant-reporting-integration-policy.js";

const datasets={daily:[{restaurant_id:"r1",sales_date:"2026-12-01",paid_orders:2}],hourly:[{restaurant_id:"r1",sales_date:"2026-12-01",sales_hour:10}],payments:[{restaurant_id:"r1",sales_date:"2026-12-02",payment_method:"cash"}]};
test("accepts all reporting datasets for the selected tenant and inclusive range",()=>assert.equal(assertTenantReportDatasets("r1","2026-12-01","2026-12-02",datasets),true));
test("rejects missing restaurant context and malformed datasets",()=>{assert.throws(()=>assertTenantReportDatasets("","2026-12-01","2026-12-02",datasets));assert.throws(()=>assertTenantReportDatasets("r1","2026-12-02","2026-12-01",datasets));assert.throws(()=>assertTenantReportDatasets("r1","2026-12-01","2026-12-02",{daily:{}}));});
test("rejects cross-tenant rows even when the query returned them",()=>assert.throws(()=>assertTenantReportDatasets("r1","2026-12-01","2026-12-02",{daily:[{restaurant_id:"r2",sales_date:"2026-12-01"}]}),/tenant mismatch/));
test("rejects rows outside the selected inclusive date range",()=>assert.throws(()=>assertTenantReportDatasets("r1","2026-12-01","2026-12-02",{daily:[{restaurant_id:"r1",sales_date:"2026-12-03"}]}),/outside selected range/));
test("accepts an empty dataset without fabricating activity",()=>assert.equal(assertTenantReportDatasets("r1","2026-12-01","2026-12-02",{daily:[]}),true));
