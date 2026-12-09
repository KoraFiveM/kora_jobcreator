---
title: Modules
sidebar_position: 6
---

# Modules

Every module is plain JSON. All modules are validated by `shared/schema.lua` before they are saved or replicated; an invalid module is rejected (when loading from the database, it is skipped with a console warning and the rest of the business still loads).

## Common fields

| Field | Type | Notes |
| --- | --- | --- |
| `moduleType` | string | Required. One of the types below. |
| `label` | string | Up to 64 characters. Defaults to the type's label (for a Blip, to its `name`). |
| `icon` | string | Icon key for the target option, up to 48 characters. |
| `public` | boolean | Removes the job lock from supported module target options and server checks, such as stash access. Crafting and employee stores always require the player's job to match the business. |
| `distance` | number | Interaction distance, 0.5 to 20, default 2.0. |
| `blip` | table | Optional. `enabled`, `category`, `name`, `sprite` (0-965), `color` (0-85), `scale` (0.1-3), `display` (0-11), `shortRange`, `coords`. `category` must be a category known to `Kora.blips.getCategoryIds()` and defaults to `Business`. Without `coords` the module's own anchor is used. A legacy `label` is accepted as `name`. `enabled = false` drops it. |

## Anchors

Each type accepts a zone anchor, an entity anchor, both or neither:

| Type | Anchor |
| --- | --- |
| Zone | zone only |
| Blip | none |
| StaticEntity | entity only |
| BossMenu, POS, Stash | zone or entity |
| Crafting | zone or entity for a single bench; none for a crafter with categories (each category carries its own locations) |
| UseableItem, SalesItems | none |

**Business Zone** - A business perimeter is one Zone module with a `zones` array of one to 16 polygons. The Zone page creates polygons only; new sphere and box perimeters are rejected, while legacy single sphere or box definitions are converted to polygons on load. A polygon entry has `zoneType = 'poly'`, `coords`, `points` and `thickness`.

Other zone-backed module anchors can use `sphere`, `box` or `poly`:

| `zoneType` | Fields |
| --- | --- |
| `sphere` | `coords`, `radius` (0.1-100, default 1.5) |
| `box` | `coords`, `size` with `x`, `y`, `z` (each 0.05-200, required), `rotation` (default 0) |
| `poly` | `points` (3 to 64 points), `thickness` (0.1-100, default 4.0), `coords` (anchor used for blips and proximity checks) |

**Entity** - `model` with `model` (name), `modelType` (`ped`, `object` or `vehicle`, default `object`), optional `existing`, `anim` (`dict`, `clip`, `flag`, applied to peds) and `freeze`; plus `coords`, an array of up to 32 positions. Models are spawned locally through `Kora.entities.create`, which detects whether the model is a ped, object or vehicle. `existing = true` adopts a matching map prop; if it is missing, the configured model is spawned at its saved coordinates. Coordinates are `x`, `y`, `z` and optional `w` heading.

Crafter and store locations can spawn a model at a raycast point or use a box/polygon zone. Newly placed models are spawned locally through `Kora.entities.create` and targeted as entities; legacy locations without `spawn = true` still attach to a matching map object. Box locations store `zoneType`, `coords`, `size` and `rotation`; polygon locations store `zoneType`, `coords` (a proximity-check anchor), `points` and `thickness`. The server checks the actual saved shape and interaction distance for callbacks; box and polygon access is not approximated by a circle around the anchor. Free-standing locations register targets on the selected shape.

## Types

### Zone

The business perimeter. A single Zone module contains a `zones` array, allowing one business to cover multiple locations. Each entry must be a polygon with 3 to 64 points; up to 16 polygons are allowed. `controlDuty` (default `true`) clocks staff on when they enter and off when they leave (also subject to `Config.duty`). If a business has a Zone, all other modules except Zone and Blip are built only while the player is inside any of its polygons and torn down after leaving the last one. A business with no Zone builds everything as soon as it is known.

### Blip

A map marker: `coords` (required), `category` (default `Business`), optional `name`, `sprite`, `color`, `scale`, `display`, `shortRange`. Always built at startup.

### StaticEntity

A decorative prop, ped or vehicle. No interaction.

### BossMenu

Configured from its own **Boss Menu** Appshell sidebar page, separate from tills. Add, move, edit the label and interaction range, or delete boss-menu targets there. Box targets keep the exact dimensions and rotation captured by the zone creator. The target calls `openBossMenu` on `kora_bossmenu` and is only shown to a boss of the business job (the grade has `isboss`).

### POS

A point-of-sale fixture. Create staffed tills on the **Tills** Appshell page and closed shops on their separate **Closed Shop** page. Their settings are edited in the same Appshell.

- **Staffed tills** are for employees to charge customers from the Sales Items list. The employee receives the selected till’s commission in their bank. The remainder goes to the job account in `kora_banking`. Bosses of the job also get **Open boss menu** and **Adjust prices** at the till.
- **Closed shops** are prop-backed shelves. The target has exactly **Open Shop** and **Stock Shop**. Open Shop presents customers with a searchable Appshell catalog; they choose an item, quantity and cash or card, then buy it. Each item appears once with its combined stock. Stock Shop opens Appshell with the employee's carried items; employees choose a quantity and deposit it directly to the shelf. A populated Sales Items list controls what appears; otherwise the till's Config.shopItems rules apply. Open Shop is available only while the in-zone employee count is below Config.MaxEmployeesForClosedShop (default 2, meaning zero or one employee present). Config.ClosedShop is the fraction of each sale withheld from the business, such as 0.05 or 0.10. A business Zone is required. Admins can use **Move shop** on the Closed Shop page to adjust the prop position later.
- Till placement supports `prop_till_01`, `prop_till_02`, `prop_till_03`, a custom prop model, or no prop. Selected models spawn locally through `Kora.entities.create` and receive an entity target; no-prop tills use a box-zone target. Stashes and stores follow the same model-or-box behavior. Closed shops require a prop model, which is spawned locally.

| Field | Notes |
| --- | --- |
| `id` | Required in seeded data. The Appshell generates a unique `job_index` id. |
| `closedShop` | `true` for a customer shelf. Default `false`. |
| items | Optional shop-item lists for default prices and allowed items. A populated Sales Items list controls what the closed shop accepts. |
| `commission` | Staffed tills pay this percentage of each employee sale to the employee; the remainder goes to the business. |
| `currency` | Legacy POS inventory registration field. The customer selects Cash or Card in Appshell. |
| `shopSlots`, `stockSlots` | Inventory capacity, 1 to 500, default from `Config.pos`. |

Closed-shop stock transfers use only the employee's item name and amount; item metadata is not copied to the shelf. The server rechecks job, distance, allowed items, available amount, known shelf price and capacity before removing anything. Bosses set shared prices in Adjust prices. Stocking requires a saved business price, a configured default or an existing shelf price. On a committed purchase, Config.ClosedShop is withheld and the rest is credited to the business account.

### Stash

Without a prop, the Appshell creates a box-zone target using the exact width, length, height and rotation captured by the zone creator. The Stashes page shows the target dimensions and lets you set an interaction range in metres from the box edge (default `Config.stash.distance`, 2.0 m). The same range is checked server-side before opening the stash, preventing a client from bypassing the target range. Stashes can be deleted from the page.

A stash id is required in seeded data; the Appshell generates a unique `job_index` id. Choose whether to spawn a prop, then enter slots, weight and range. Change these settings without moving the stash or changing its contents. Prop placement uses a raycast point and `Kora.entities.create`; without a prop, the Appshell creates a box-zone target. Job-locked; contents are stored by `kora_inventory`.

### Crafting

Both shapes are managed from the **Crafters** Appshell page. Category cards are shown directly; the UI does not add a parent crafter card around each category:

- **Crafter with categories** has one category map per crafter. Each category owns its recipe ids and locations directly; there is no duplicated nested category level. Each category has up to 100 business recipe ids and 16 locations.
- **Single bench** has one list of business recipe ids at its anchor.

Recipe ids resolve only to recipes created for that business. The recipe editor searches for the output and ingredient items; when a recipe is open, its output amount and settings stay visible in the editor rather than behind a separate action. Output amounts range from 1 to 1000. Optional progress settings include a label (default `Crafting {item.label}`) and duration (default 5000 ms). Animation can be none, an animation dictionary/clip/flag (defaults `mp_arresting`, `a_uncuff`, `47`), or an emote string. A skill can be selected from `kora_skills`; no skill is selected by default, and choosing one reveals its required level and XP reward. Duplicate output ids get numeric suffixes such as `lockpick2`. The menu shows ingredient counts and disables recipes the player cannot make. See [Crafting](./api/crafting.md).

### SalesItems

One per business, built from the **Sales Items** and **Stores** Appshell pages. A second one is refused.

| Field | Notes |
| --- | --- |
| `items` | Up to 200 item names staff may sell through itemized payments. Also what a closed shop accepts when non-empty. |
| `stores` | Up to 32 employee stores, each `{ id, label, payFrom, items, locations }`. |
| `stores[].payFrom` | `player` (default; charged from `Config.stores.account`) or `business` (debited from the business account through `kora_banking`). |
| `stores[].items` | Up to 100 `{ item, price }` entries; `price` is 0 to `Config.pos.maxPrice`. |
| `stores[].locations` | Up to 16 points, placed at a prop or at a box-zone target. |

A store location shows "Browse (store)" to employees. The Appshell catalog lists its items and prices; the employee enters a quantity (up to `Config.stores.maxQuantity`) and receives the items. Supply is unlimited and no `kora_inventory` shop or stock count is used. The server checks job, proximity to one of the store's locations, the saved price and carrying capacity, and logs the pickup as `stock`. See [Recipes and stores](./api/job-recipes.md).

### UseableItem

Binds an item to an inventory use handler. On the **Useable Items** creator page, choose a Sales Item and set either status changes or package contents. Items already claimed by another business or registered by another resource are unavailable. Remove the useable behavior before taking the item off the sales list.

| Field | Notes |
| --- | --- |
| `item` | Required, lower-cased. One business can define the behavior for each item. |
| `consume` | `status` and `package` consume one item. Existing `reward` and `recipe` definitions accept 0 to 100, default 1. |
| `useType` | `status`, `package`, `reward` (legacy default) or `recipe`. |
| `status` | For `status`: signed whole-number changes from -100 to 100 for `health`, `hunger` (Food), `armor`, `thirst` or `stress`. Zero leaves a status unchanged. |
| `time` | Progress duration in milliseconds, from 0 to 20000. New items default to 2500 in the creator. Zero or an omitted duration gives instant use. |
| `progressLabel` | Label shown while using the item. Defaults to `Using` followed by the item label. |
| `animation` | Optional. Select an emote name or enter an animation dictionary, clip and flag. |
| `contents` | For `package`: up to 16 distinct registered items with an `item` name and `amount` from 1 to 1000. One use grants all contents in one inventory transaction. |
| `rewards` | For `reward`: non-empty list of `item` (or `name`), `amount` (1-1000, default 1), `chance` (relative weight, default 1). |
| `rolls` | For `reward`: picks per use, 1 to 20, default 1. Uses `Kora.rewards.generate` in weighted mode. |
| `recipe` | For `recipe`: id from the business's Recipes page. Recipes are private to each business. |

Anyone with the item can use it through the inventory. Status or package effects apply after the progress bar completes. Cancelling leaves the item intact. A package also stays intact if the player cannot carry all its contents.

## Card machine

The till's "Take a payment" option opens the Appshell sale builder. The portable player target is also available to employees holding `Config.payment.item`; it opens the same sale builder with the targeted customer prefilled. The seller sees items selected in Sales Items, their on-hand quantities and images. The seller chooses quantities at the current business prices, then chooses the buyer from the player list. The buyer may be the seller.

The buyer reviews the invoice and chooses cash, card, or decline. The server rechecks the catalog, seller inventory, buyer funds, and distance between different players. Cash debits the buyer's `cash` account; card debits `bank`. After approval, the seller's items are removed and transferred into the buyer's inventory as part of the payment transaction. This also supports selling to yourself: the item returns to your inventory while the selected account is charged. The employee receives the till’s configured percentage rounded down to whole dollars. Portable payments use `Config.payment.commission`. The remainder goes to the job account in `kora_banking`. If payment fails, seller items are restored. If business credit fails, the resource attempts to remove delivered items, restore the seller's inventory, and refund the buyer.

Only items on the business's Sales Items list and currently carried by the seller can be sold. New Sales Items start at $1 unless they already have a saved price. A boss can change prices in the searchable grid at a staffed till. Saved prices apply to customer charges and closed shops. A sale is capped at `Config.payment.maxAmount`. One sale per employee and one invoice per buyer may be in flight at a time.
