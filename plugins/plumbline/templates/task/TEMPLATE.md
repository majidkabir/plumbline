# ORD-142: Reject orders for products that are out of stock

## Goal

Customers can currently place an order for a product with no stock left, and
the warehouse cancels it by hand the next day. Reject such orders when they are
placed.

## Acceptance criteria

- AC-1: Given a product with 0 in stock, when a customer places an order for it, then the API answers 409 with error code OUT_OF_STOCK and no order is saved.
- AC-2: Given a product with 3 in stock, when a customer orders 4, then the API answers 409 with error code OUT_OF_STOCK.
- AC-3: Given a product with 3 in stock, when a customer orders 3, then the order is saved and the stock becomes 0.

## Out of scope

- Reserving stock for orders that are not paid yet.

## Notes

Stock lives in the `inventory` module (`InventoryService`).
