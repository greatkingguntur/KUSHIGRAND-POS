# PR3 — Food Costing & Profit Engine
- Ingredient cost is a moving weighted average updated when PR2 supplier purchase lots are received; each receipt writes immutable cost history.
- Recipe cost uses canonical Master POS recipe_components and ingredients.
- Owners/managers configure selling price, servings per menu item and target gross margin.
- Views expose item/category food cost, gross margin, low-margin/loss-making flags, recommended prices and paid-sales estimated P&L.
- Cost per serving = recipe cost / servings per menu item. Recommended price = recipe cost / (1 - target margin).
- Gross profit is before labour, rent, tax, packaging, delivery commissions and other overhead; it is not net profit.
- Historical sales P&L uses current recipes and current weighted-average costs, so it is an estimate and can change after recipe/price updates.
- Existing POS menu prices are not overwritten; owners/managers must enter and maintain the selling price in costing settings. Category totals are catalog-level, not sales-weighted category P&L.
