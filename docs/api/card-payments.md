---
title: "Item sales and payments"
sidebar_position: 5
---

# Item sales and payments

## Client

The till's **Take a payment** option opens an Appshell sale builder. It lists the business's Sales Items, shows the employee's on-hand quantity and item image, and shows the business price and lets the employee choose a quantity. The portable `cardmachine` player target opens the same builder with the selected customer prefilled. The seller chooses a customer from the player list, including themselves.

The buyer receives an itemized Appshell invoice and chooses to pay with cash, pay by card, or decline. Cash debits the `cash` account and card debits the `bank` account. Different players must remain within `Config.payment.distance` when the sale is completed. A till sale requires the employee to be at that till; a portable sale requires the employee to carry the configured card machine item.

Namespace: `Kora.callback` · Source: `client/payment.lua`

## Server

The server validates that the business belongs to the seller's current job, every item is on the business Sales Items list, the seller still has the selected quantities, and the buyer approves the exact invoice. After approval, it charges the buyer and transfers the sold items into the buyer's inventory. If the buyer is the seller, the items return to that same inventory while the selected account is charged. Failed payment restores seller items; failed business-account credit attempts also try to remove delivered items before restoring the seller and refunding the buyer.

Namespace: `Kora.callback` · Source: `server/payment.lua`

### Config.payment (`config.lua`)

| Option | Type | Description |
| --- | --- | --- |
| `item` | string | Item required for the portable player target (default `cardmachine`). The till option does not require it. |
| `commission` | number | Portable card machine commission as a fraction (default `0.10`). Staffed tills use their own percentage. |
| `distance` | number | Maximum distance between different seller and buyer players (default `5.0`). |
| `maxAmount` | integer | Hard cap on one sale (default 1,000,000). |

### `Kora.callback.trigger('kora_jobcreator:server:saleCatalog', businessId, moduleId)`

Returns Sales Items with their current prices. Requires the business job and proximity to the staffed till, or a portable card machine when `moduleId` is omitted. New Sales Items start at $1 unless the business already has a saved price for that item. Rate limited to 10 calls per 10 seconds.

### `Kora.callback.trigger('kora_jobcreator:server:requestPayment', target, businessId, moduleId, items)`

Request an item sale. The buyer can be the seller. The client sends item names, quantities and displayed unit prices. The server computes the total from the current whole-dollar business prices and rejects a stale quote before charging.

| Parameter | Type | Description |
| --- | --- | --- |
| `src` | integer | Seller's server id, supplied automatically to the callback. |
| `target` | integer | Buyer's server id. |
| `businessId` | string | Business id whose Sales Items list applies; its job must match the seller's current job. |
| `moduleId` | string or `false` | Till id for an in-world till sale; pass `false` for a portable card machine sale. |
| `items` | table[] | Array of `{ item, amount, unitPrice }` sale lines. |

Returns `true` after a completed sale, otherwise `false, error`. After approval, sold items transfer to the buyer's inventory. The selected till's commission percentage determines the employee's bank payout, rounded down to whole dollars. The remainder goes to the job account in `kora_banking`. Portable sales use `Config.payment.commission`. The buyer may be the seller. The callback is rate-limited to 5 calls per 15 seconds.

```lua
Kora.callback.trigger('kora_jobcreator:server:requestPayment', 47, 'burgershot', 'burgershot_till', {
    { item = 'burger', amount = 2, unitPrice = 12 },
})
```

### Related guides

- [Point of sale & stashes](./pos-stash.md)
