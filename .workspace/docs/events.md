---
title: Events and callbacks
sidebar_position: 10
---

# Events and callbacks

Callbacks use `Kora.callback`. Every server callback has a rate limit, shown as maximum calls per window in milliseconds.

## Net events

| Event | Direction | Description |
| --- | --- | --- |
| `kora_jobcreator:client:sync` | server to client | Full replacement list of business definitions. The client accepts this only from the server. Sent on boot and to a player on the server-local `QBCore:Server:PlayerLoaded` event. |
| `kora_jobcreator:client:business` | server to client | One changed business definition, or its id with no definition when deleted. The client accepts this only from the server. |
| `kora_jobcreator:client:useableVitals` | server to client | Applies validated saved health and armor changes to the player after the server consumes a status item. |
| `kora_jobcreator:client:staff` | server to client | Table of business id to staff count; the client accepts this only from the server. |
| `kora_jobcreator:server:leaveAll` | client to server | Sent when a client stops this resource; clears only the network caller's presence. Limited to 2 calls per 10 seconds per player. |

`GlobalState.kora_jobcreator` holds the current public business snapshot for clients
initializing or reconnecting. Each business includes a server-computed `rev`.
Live edits publish the latest snapshot and send only the changed business to
already connected clients. Clients compare module data directly, keep unchanged
props, zones, and targets, and rebuild only changed modules.

## Handled events

| Event | Where | Use |
| --- | --- | --- |
| `QBCore:Server:PlayerLoaded` | server | Accepts only a local event from `kora_core`; sends the current snapshot to the loaded player. |
| `QBCore:Server:OnPlayerUnload`, `playerDropped` | server | `kora_core`'s local unload event clears presence; `playerDropped` clears presence and pending payment state. |
| `QBCore:Server:OnJobUpdate`, `QBCore:Server:SetDuty` | server | Accepts only local events from `kora_core`; re-validates presence, and going off duty clears it. |
| `QBCore:Client:OnJobUpdate` | client | Accepts the local `kora_core` compatibility event or server-originated net event, then re-sends enter or leave for businesses the player is inside. |
| `kora_inventory:server:sessionClosed` | server | Accepts only local events from `kora_inventory`; legacy intake stash compatibility. |
| `kora_inventory:server:audit` | server | Accepts only local events from `kora_inventory`; action `purchase` credits the business and pays commission. |
| `onClientResourceStop` | client | Tears down props and targets. |

The resource also registers a `swapItems` hook for legacy intake stash compatibility. Current Stock Shop transfers are initiated in Appshell and validate accepted items server-side.

## Server callbacks

| Callback | Arguments | Limit | Purpose |
| --- | --- | --- | --- |
| `kora_jobcreator:server:hydrate` | none | 5 per 10000 | Snapshot, staff counts, admin flag, ready flag. |
| `kora_jobcreator:server:jobs` | none | 5 per 10000 | Admin: job list for selects. |
| `kora_jobcreator:server:createdJobs` | none | 5 per 10000 | Admin: list jobs created and persisted by Job Creator. |
| `kora_jobcreator:server:createJob` | payload | 3 per 30000 | Admin: validate and persist a job and its ordered grades, then register it with `kora_core`. |
| `kora_jobcreator:server:createBusiness` | payload | 5 per 30000 | Admin: create a business. |
| `kora_jobcreator:server:editBusiness` | businessId, payload | 10 per 30000 | Admin: rename or reassign. |
| `kora_jobcreator:server:deleteBusiness` | businessId | 5 per 30000 | Admin: delete and mark as deleted. |
| `kora_jobcreator:server:module` | businessId, index | 10 per 10000 | Admin: one module for editing. |
| `kora_jobcreator:server:saveModule` | businessId, index or nil, payload | 20 per 30000 | Admin: add or replace a module. |
| `kora_jobcreator:server:saveUseable` | businessId, item, behavior | 20 per 30000 | Admin: set status changes or package contents, or remove behavior with `false`. |
| `kora_jobcreator:server:removeModule` | businessId, index | 20 per 30000 | Admin: remove a module. |
| `kora_jobcreator:server:recipes` | businessId | 10 per 10000 | Admin: list recipes saved for that business. |
| `kora_jobcreator:server:saveRecipe` | businessId, id, recipe | 20 per 30000 | Admin: create or update a business recipe. |
| `kora_jobcreator:server:deleteRecipe` | businessId, id | 10 per 30000 | Admin: delete a recipe unused by that business. |
| `kora_jobcreator:server:benchRecipes` | businessId, moduleIndex, categoryId | 20 per 10000 | Return recipes assigned to that category for an authorized player. |
| `kora_jobcreator:server:logs` | businessId, limit | 10 per 10000 | Admin or boss: recent log rows (1 to 100, default 25). |
| `kora_jobcreator:server:balance` | businessId | 10 per 10000 | Admin or boss: balance from `kora_banking`. |
| `kora_jobcreator:server:enter`, `kora_jobcreator:server:leave` | businessId | 20 per 10000 | Staff presence. |
| `kora_jobcreator:server:setDuty` | businessId, onDuty | 10 per 10000 | Automatic duty. |
| `kora_jobcreator:server:openStash` | stashId | 10 per 10000 | Open a stash. |
| kora_jobcreator:server:openShop | shopId | 10 per 10000 | Return a nearby closed-shop catalog to the customer Appshell. |
| `kora_jobcreator:server:purchaseShopItem` | shopId, item, amount, account, price | 20 per 10000 | Buy a quantity of the selected item across shelf stacks at the current business price. |
| `kora_jobcreator:server:openStock` | shopId | 10 per 10000 | Return the authorized employee's accepted inventory items for the Stock Shop Appshell. |
| kora_jobcreator:server:stockItem | shopId, slot, amount | 20 per 10000 | Revalidate and deposit an employee inventory stack at the existing shelf price. |
| `kora_jobcreator:server:storeCatalog` | businessId, categoryId | 10 per 10000 | Return a store category's pickup list to an employee near one of its locations. |
| `kora_jobcreator:server:purchaseStoreItem` | businessId, categoryId, itemName, amount | 10 per 10000 | Employee pickup with server checks for job, location, funds and capacity; store supply is unlimited. |
| `kora_jobcreator:server:tillPrices` | shopId | 10 per 10000 | Job boss near a staffed till: list every Sales Item and its price. |
| `kora_jobcreator:server:setTillPrice` | shopId, item, price | 20 per 10000 | Job boss near a staffed till: save a business price for a Sales Item. |
| `kora_jobcreator:server:panic` | businessId, shopId | 3 per 30000 | Send a dispatch call. |
| `kora_jobcreator:server:craft` | businessId, moduleIndex, categoryId, recipeId | 20 per 10000 | Craft a recipe assigned to that category and verify proximity to one of its locations. |
| `kora_jobcreator:server:saleCatalog` | businessId, optional till id | 10 per 10000 | Return Sales Items and their current prices for customer charges. |
| `kora_jobcreator:server:requestPayment` | target, business id, optional till id, itemized sale | 5 per 15000 | Verify Sales Items and seller inventory, then request buyer approval and payment choice. |

## Client callbacks

Asked by the server during a flow.

| Callback | Purpose |
| --- | --- |
| `kora_jobcreator:client:useableProgress` | Runs the saved progress bar for a useable item and returns whether it completed. |
| `kora_jobcreator:client:approveSale` | Itemized Appshell invoice; buyer chooses cash, card, or decline. |
