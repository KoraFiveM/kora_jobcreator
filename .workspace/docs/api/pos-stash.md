---
title: "Point of sale & stashes"
sidebar_position: 4
---


# Point of sale & stashes

Policy around a till: which items it accepts, what they cost, employee Appshell restocking, customer purchase payouts, the portable panic alarm, and plain employee/public stashes. Stock itself is NOT stored by this resource — kora_inventory already owns and durably persists shop inventories, so duplicating it here would create two sources of truth for the same shelf.

Namespace: `Kora.callback (server)` · Source: `server/pos.lua, server/register.lua`

## How it works

Sales are credited from kora_inventory's post-commit `kora_inventory:server:audit` purchase event (never a pre-commit hook, which could pay out for a sale that still fails afterwards). Stock Shop Appshell shows accepted items from the employee's live inventory. On each transfer the server rechecks authorization, proximity, item, amount and shelf capacity; it removes the selected stack and then writes the shelf, restoring the item if the shelf write fails. Stock attribution is server-only inventory metadata and never client-trusted.

## Terms used on this page

| Term | Meaning |
| --- | --- |
| fixedPrices | Defaults from the configured shop lists. A saved business price takes priority. Restock requires a business, configured or existing shelf price. |
| stock transfer | A Stock Shop Appshell action moves a selected accepted item stack from the employee inventory to the shelf after server checks. |

## Config.pos (config.lua)

Pass an options table as the final argument to a play function. Omit the table or any field to use its default.

| Option | Type | Description |
| --- | --- | --- |
| `shopSlots / shopWeight` | integer | Default slots/weight for a till's customer-facing shop (50 / 1,000,000 g); a POS module may override `shopSlots`. |
| `stockSlots / stockWeight` | integer | Default slots/weight for the intake stash. |
| `currency` | string | Legacy POS inventory registration field. Customers select their payment method at checkout. |
| maxPrice | integer | Hard cap (default 1,000,000) on manager-set prices and store prices. |

## Functions

### `Kora.callback.trigger('kora_jobcreator:server:openShop', shopId)`

Returns the closed shop's customer-facing catalog for Appshell. Customers can search stocked items, choose a quantity and pay with cash or card. This callback does not open an inventory menu. It requires the customer to be near the shop and the in-zone employee count to be below Config.MaxEmployeesForClosedShop.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `src` | integer | Player server id. Supplied automatically as the first argument of a `Kora.callback.register` handler — never passed by the client. |
| `shopId` | string | The POS module's `id`. |

**Returns**

- **catalog** - { shopId, label, items: [{ name, label, amount, price }] }, or nil and a reason when access is denied.

**Example**

```lua
Kora.callback.trigger('kora_jobcreator:server:openShop', 'burgershot_till')
```

**Representative console output**

```text
Rate-limited to 10 per 10s.
```

### `Kora.callback.trigger('kora_jobcreator:server:purchaseShopItem', shopId, item, amount, account, price)`

The server rechecks shop access, employee count, customer distance and available stock. The catalog shows one entry per item with the combined quantity across its stacks. The server rounds down legacy shelf prices to whole dollars per item, checks the displayed price against the current price, and reserves the quantity across shelf slots.

Checkout reserves stock through the existing kora_inventory shelf API. It uses the same kora_core transaction as a player-funded employee Store pickup to charge the selected account and deliver the items. If the transaction fails, the server restores the reserved stock. The business is credited after successful delivery.

- `account` is `cash` or `bank` (shown as Cash or Card).
- Returns `true, 'Purchase complete.'` or `false, reason`.
- Rate limited to 20 calls per 10 seconds.

### `Kora.callback.trigger('kora_jobcreator:server:openStock', shopId)`

Returns the accepted items in the employee's inventory for the Stock Shop Appshell. Requires the caller to work the business and be near the till (`State.employeeAt`).

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `src` | integer | Player server id. Supplied automatically as the first argument of a `Kora.callback.register` handler — never passed by the client. |
| `shopId` | string |  |

**Returns**

- **catalog** — { shopId, label, items: [{ slot, name, label, amount, price? }] }, or nil and an error when access is denied.

**Example**

```lua
Kora.callback.trigger('kora_jobcreator:server:openStock', 'burgershot_till')
```

**Representative console output**

```text
Rate-limited to 10 calls per 10 seconds.
```

### Kora.callback.trigger('kora_jobcreator:server:stockItem', shopId, slot, amount)

Transfers an item from the authorized employee's inventory to the closed-shop shelf. The server checks the selected slot, amount, accepted item, known shelf price and caller proximity. Employees do not provide a price; the server uses the saved business price, a configured price, or the existing shelf price and refuses items without one. The transfer is rate-limited to 20 calls per 10 seconds.

### `Kora.callback.trigger('kora_jobcreator:server:tillPrices', shopId)`

Returns the business's Sales Items to a boss of that job who is near the staffed till. The result is `{ label, max, items: [{ name, label, price }] }`, or nil and an access error. Items without stock are included. New Sales Items get a saved $1 price unless one already exists. Rate limited to 10 calls per 10 seconds.

### `Kora.callback.trigger('kora_jobcreator:server:setTillPrice', shopId, item, price)`

Rounds the price down to whole dollars before saving it for a Sales Item. The same boss and proximity checks apply. The resulting price must be at least 1 and no greater than the lower of `Config.pos.maxPrice` and `Config.payment.maxAmount`. The saved price overrides defaults for customer charges, closed shop checkout, and future restocks at that business. Returns true or false and a reason. Rate limited to 20 calls per 10 seconds.

```lua
Kora.callback.trigger('kora_jobcreator:server:setTillPrice', 'burgershot_till', 'burger', 15)
```

### `Kora.callback.trigger('kora_jobcreator:server:panic', businessId, shopId)`

The silent alarm on a till configured with `panicButton = true`. Requires the caller to be an on-duty employee of the business (`State.employeeAt(src, business, record, true)`) and `kora_dispatch` to be running.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `src` | integer | Player server id. Supplied automatically as the first argument of a `Kora.callback.register` handler — never passed by the client. |
| `businessId` | string |  |
| `shopId` | string |  |

**Returns**

- **ok, recipients** — true and whatever `exports.kora_dispatch:createCall` returns for who was dispatched.
- **err** — `'This till has no panic button.'`, an `employeeAt` rejection, or `'No dispatch service is available.'` (kora_dispatch not started) — unclear: the exact shape of `recipients` depends on kora_dispatch and was not inspected here.

**Example**

```lua
local ok, recipients = Kora.callback.trigger('kora_jobcreator:server:panic', 'burgershot', 'burgershot_till')
```

**Representative console output**

```text
Anchors the call at whichever of the till's placed coordinates is closest to the caller. Logged as a `panic` activity row. Rate-limited to 3 per 30s.
```

### `Kora.callback.trigger('kora_jobcreator:server:openStash', stashId)`

Opens a plain `Stash` module (not a till's intake stash). kora_inventory already gates the stash on its own `groups`; this callback exists so a player who cannot open it is TOLD why, rather than watching nothing happen.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `src` | integer | Player server id. Supplied automatically as the first argument of a `Kora.callback.register` handler — never passed by the client. |
| `stashId` | string | The Stash module's `id`. |

**Returns**

- **ok** — true, or false with a reason.
- **err** — `'Unknown stash.'`, `'Unknown business.'`, or `'You do not work here.'` for a non-`public` stash.

**Example**

```lua
Kora.callback.trigger('kora_jobcreator:server:openStash', 'burgershot_fridge')
```

**Representative console output**

```text
Rate-limited to 10 per 10s.
```

## Limits and related APIs

A till id shared by two different businesses keeps whichever business registered it first and logs a console warning; conflicting commission/tax on a shared id is also only a console warning, not a hard error. Panic requires `kora_dispatch`. The business share of a sale is credited through `kora_banking`.

## Related guides

- [Business registry & admin console](./registry-admin.md)
- [Staff presence & duty](./staff-duty.md)
- [Crafting](./crafting.md)
