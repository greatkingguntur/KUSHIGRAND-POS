const DATE=/^\\d{4}-\\d{2}-\\d{2}$/;
function validDate(value){return typeof value==="string"&&DATE.test(value)&&!Number.isNaN(Date.parse(value+"T00:00:00Z"))&&new Date(value+"T00:00:00Z").toISOString().slice(0,10)===value;}
export function assertTenantReportDatasets(restaurantId,from,to,datasets){
 if(typeof restaurantId!=="string"||!restaurantId.trim())throw new TypeError("A selected restaurant is required.");
 if(!validDate(from)||!validDate(to)||to<from)throw new RangeError("A valid inclusive reporting period is required.");
 if(!datasets||typeof datasets!=="object"||Array.isArray(datasets))throw new TypeError("Reporting datasets are required.");
 for(const [name,rows] of Object.entries(datasets)){
  if(!Array.isArray(rows))throw new TypeError(name+" report data must be a list.");
  for(const row of rows){
   if(!row||row.restaurant_id!==restaurantId)throw new Error("Reporting tenant mismatch in "+name+" dataset.");
   if(!validDate(row.sales_date)||row.sales_date<from||row.sales_date>to)throw new Error("Reporting date outside selected range in "+name+" dataset.");
  }
 }
 return true;
}
