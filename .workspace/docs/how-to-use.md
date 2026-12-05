---
title: "How to use"
sidebar_position: 3
---


# How to use

Kora Job Creator separates WHAT a business is made of (modules, recipes, shop lists — this resource's schema) from WHERE it physically lives (placed in-game, never hand-authored coordinates). Read this page before adding a business; the burgershot seed is the shape every concept below refers to.

## Business and module concepts

- A **business** is `{ id, label, job, modules[] }`. `id` is a slug (lowercase, punctuation stripped) and the primary key; `job` is the kora_core job name staff and tills are gated by. Every mutation (`createBusiness`, `editBusiness`, `saveModule`, `removeModule`, `deleteBusiness`) re-validates and re-persists the WHOLE business as one row — there is no partial update path — so a rejected edit always leaves the database and the live server exactly as they were.
- A **module** is one placed thing: `Zone` (perimeter), `Blip`, `StaticEntity` (decorative prop/ped), `BossMenu`, `POS` (till or closed shop), `Stash`, `Crafting` (a single bench, or a crafter with categories), `UseableItem` (server-only, no world anchor) or `SalesItems` (the business-wide sales list and employee stores, one per business). Each module type declares what kind of world anchor it accepts via `interaction`: `zone` (trigger volume only), `model` (a spawned or adopted entity), `any` (builder's choice) or `none`.
- A business perimeter is one Zone module with an array of polygon locations. Other modules can use box, sphere or polygon zones, or one or more model coordinates (`{ model, modelType, existing?, anim?, freeze? }` placed at up to 32 points). Tills, stashes and stores use box zones when no prop is selected. `S.normaliseModule` in `shared/schema.lua` is the ONE validator for both realms: the server runs it before anything is written or broadcast, and the client re-runs it on receipt so a malformed module only skips itself instead of failing the whole business.
- **Startup vs. dynamic**: `Zone` and `Blip` modules build immediately. Any module or category location anchored to a model also builds at startup and keeps its prop and entity target across Zone exits. Modules anchored only to a zone are built when a player enters the business perimeter and cleared on exit. A business with no `Zone` module builds all of its modules at startup.
- `public` on a module skips the job lock for supported target options, such as a public stash. Crafting and employee stores always require the player's job to match the business. A closed shop exposes only **Open Shop** and **Stock Shop**. Open Shop is available while the in-zone employee count is below `Config.MaxEmployeesForClosedShop`.

## Adding a new business

1. **In-game (recommended)** — Run `/jobcreator` (`Config.command`). An administrator sees **Jobs** and the full business directory; anyone with a boss grade sees only the businesses they manage. Create a job with an ordered grade array (grade levels start at 0); Job Creator saves it and registers it with kora_core, then restores it on later starts. Create a business using any registered job. Creating a business opens its Overview page. Add one or more business perimeters from the **Zones** sidebar page; it accepts polygons only. Admin pages are in the Appshell sidebar: Business name, Zones, Blips, Tills, Closed Shop, Stashes, Boss Menu, Sales Items, Stores, Recipes, Crafters, Activity and Debug, plus pages for other module types. There is no separate Modules page or revision number (see [Commands](./commands.md#console)). For world placement the Appshell closes first: a selected model is placed at a raycast point and spawned locally through Kora.entities.create; without a model, placement uses kora_lib's in-world box or polygon zone creator. The Appshell then reopens on the same sidebar page. The Closed Shop page includes **Move shop** to re-place its prop. Coordinates are never typed in by hand. Business name, module, till, stash, boss menu, sales item, store, recipe and crafter edits use Appshell forms.

   - **Blips** supports multiple map entries. Choose from a searchable gallery of FiveM sprite thumbnails and named colour numbers, then place each blip in-world. Entries whose thumbnail is missing or is a red error tile are omitted; the remaining previews follow the [Cfx blip reference](https://docs.fivem.net/docs/game-references/blips/).
   - **Sales Items** lists what staff may sell through itemized payments (and what a closed shop accepts). Items are picked from the shared item registry and start at $1 unless they already have a saved price.
   - **Stores** are employee pickup lists: create a store, add items with a price, choose whether the employee or the business account pays, then **Place store** at one or more props or box-zone targets. Staff pick a quantity from an Appshell catalog; supply is unlimited and no `kora_inventory` shop is involved.
   - **Recipes** are saved in SQL for that business only. Search for the produced item and ingredients, then edit optional progress text (default `Crafting {item.label}`), time (default 5000 ms), animation or emote, and a skill requirement/reward. Animation defaults are `mp_arresting`, `a_uncuff` and flag `47`. Skills come from `kora_skills`; no skill is selected by default. The produced item supplies the recipe id; duplicate outputs receive suffixes such as `lockpick2`. There is no shared recipe picker or completion message.
   - **Crafters** list categories such as Drinks, Prep and Grill directly, without an extra crafter parent card. Each category owns its recipe ids and placed prop, box or polygon locations. A single anchored bench also appears here.
   - **Tills** are employee-only checkout points. Set an employee commission percentage; the remainder goes to the company. Choose one of the three built-in till props, a custom prop model, or no prop (box-zone target). **Stashes** get an automatic `job_index` id, optional prop or box-zone target, slots, weight and an interaction range. Box targets use the exact dimensions and rotation captured by the zone creator; the range is also checked on the server before opening. **Boss Menu** has its own sidebar page, separate from tills, for placing, moving, editing and deleting boss-only targets. A separate **Closed Shop** page places a prop-backed customer shelf; its **Move shop** action lets an admin adjust the prop position later. Employees use **Stock Shop** and customers use **Open Shop** only while the in-zone employee count is below `Config.MaxEmployeesForClosedShop`. Customer checkout offers both cash and card. `Config.ClosedShop` is a float such as `0.05` or `0.10` withheld from the business sale.

2. **As a first-boot seed (for a server you are provisioning)** — Add a file under `shared/businesses/` (loaded by the `shared/businesses/*.lua` glob) that appends to `Config.seeds`. A seed is inserted only if no business AND no deletion marker with that id exists yet, so it never overwrites an admin's in-game edits or resurrects something they deleted. A seed may optionally carry `jobDefinition`, registered via `exports.kora_core:registerShared('jobs', ...)` ONLY if no job with that name is already registered — this runs every boot (kora_core's shared registries are rebuilt from scratch each start) but never overrides a server's own job of the same name.

   ```lua title="shared/businesses/burgershot.lua"
   -- shared/businesses/burgershot.lua — a worked FIRST-BOOT seed.
   -- Seeds are inserted only if no business or deletion marker with this id
   -- exists yet. An admin who edits or deletes it in-game is never overwritten
   -- on the next restart.
   Config.seeds[#Config.seeds + 1] = {
       id = 'burgershot', label = 'Burger Shot', job = 'burgershot',

       -- Registered at boot ONLY if no job by this name exists yet.
       jobDefinition = {
           label = 'Burger Shot', type = 'civ', defaultDuty = false, offDutyPay = false,
           grades = {
               { name = 'Trainee', payment = 30 },
               { name = 'Cook', payment = 45 },
               { name = 'Shift Lead', payment = 60 },
               { name = 'Manager', payment = 85, isboss = true },
           },
       },

       modules = {
           { moduleType = 'Zone', label = 'Burger Shot', controlDuty = true, zones = {
               { zoneType = 'poly', coords = { x = -1193.0, y = -893.0, z = 13.9 }, thickness = 8.0,
                 points = {
                   { x = -1210.0, y = -910.0, z = 13.9 },
                   { x = -1175.0, y = -910.0, z = 13.9 },
                   { x = -1175.0, y = -875.0, z = 13.9 },
                   { x = -1210.0, y = -875.0, z = 13.9 },
                 } },
               { zoneType = 'poly', coords = { x = -1284.0, y = -825.0, z = 17.1 }, thickness = 8.0,
                 points = {
                   { x = -1290.0, y = -831.0, z = 17.1 },
                   { x = -1278.0, y = -831.0, z = 17.1 },
                   { x = -1278.0, y = -819.0, z = 17.1 },
                   { x = -1290.0, y = -819.0, z = 17.1 },
                 } },
             } },
           { moduleType = 'Blip', label = 'Burger Shot', category = 'Restaurant',
             coords = { x = -1193.0, y = -893.0, z = 13.9 }, sprite = 106, color = 1 },
           { moduleType = 'POS', label = 'Front Till', id = 'burgershot_till', items = { 'burgershot' },
             commission = 5, tax = 10, hideWhenStaffed = true, panicButton = true,
             zoneType = 'box', coords = { x = -1194.1, y = -899.4, z = 13.9 },
             size = { x = 2.0, y = 1.2, z = 1.5 }, rotation = 34.0 },
           { moduleType = 'Stash', label = 'Walk-in Fridge', id = 'burgershot_fridge', slots = 80, weight = 400000,
             zoneType = 'box', coords = { x = -1198.5, y = -896.0, z = 13.9 },
             size = { x = 1.5, y = 1.5, z = 2.0 }, rotation = 34.0 },
           { moduleType = 'Crafting', label = 'Grill',
             recipes = { 'bs_beef', 'bs_slicedonion', 'bs_slicedpotato', 'bs_burger', 'bs_fries' },
             zoneType = 'box', coords = { x = -1197.0, y = -900.5, z = 13.9 },
             size = { x = 2.5, y = 1.2, z = 1.5 }, rotation = 34.0 },
           { moduleType = 'SalesItems', label = 'Sales items',
             items = { 'burger', 'fries', 'water_bottle', 'sprunk' } },
           { moduleType = 'BossMenu', label = 'Manager Desk',
             zoneType = 'sphere', coords = { x = -1200.5, y = -894.0, z = 13.9 }, radius = 1.0 },
       },
   }
   ```

3. **Give it recipes and stock** — Add recipes from the business's Recipes page. Each recipe belongs to one business. Choose what staff may sell on the Sales Items page. A `POS` module may reference `Config.shopItems` (`shared/shopitems/*.lua`) for default prices. A boss can use **Adjust prices** at a staffed till to set business prices for all Sales Items.

   ```lua title="shared/shopitems/burgershot.lua"
   -- Employees cannot set shelf prices. Configure item prices before
   -- stocking them; items without a known price cannot be deposited.
   Config.shopItems['burgershot'] = {
       { item = 'burger', price = 12 },
       { item = 'fries', price = 8 },
       { item = 'water_bottle', price = 5 },
       { item = 'sprunk' },
   }
   ```

4. **Delete it if you would rather build from scratch** — Seed files are optional worked examples. Remove `shared/businesses/burgershot.lua` (and its matching recipe/shop-item files, if unused elsewhere) and nothing is created; `/jobcreator` builds the same structure in-world without any file.

## The crafting flow, precisely

This is the part most worth reading carefully: the proximity check and the ingredient-refund behavior described here reflect a recent fix and are the current, verified behavior of the code in this resource.

- Each crafting category (or a single bench's `recipes` list) holds recipe **ids**, not recipes. The server looks up the id only in that business's SQL recipe library. The client never sends recipe data — only the business, module, category and recipe IDs — so clients cannot supply their own ingredients or outputs.
- Server-side order in `Kora.callback.register('kora_jobcreator:server:craft', ...)` (`server/crafting.lua`): (1) the business and module must exist and the module must be a `Crafting` module; (2) the caller must work the business's job; (3) the recipe id must be assigned to the selected category; (4) the caller must be near one of that category's saved locations (or the single bench's anchor); (5) `Crafting.craft` checks skill, ingredients, and capacity before changing inventory. Categories hold their own recipe arrays and location arrays, so each bar, prep table, or grill opens the matching set of recipes.
- **Crafting.craft** (shared by the bench callback and `UseableItem` recipe-type useables): checks `levelRequired` when `Config.skills.enabled`; rejects if the recipe produces nothing; checks the caller holds enough of every ingredient and has room for every output; double-checks combined capacity with `exports.kora_inventory:CanCraftItems`; then removes ingredients one at a time and finally adds every output one at a time.
- **Ingredient refund**: if removing an ingredient fails partway through, every ingredient already removed in that craft is refunded. If granting the output fails after ingredients were removed, the server refunds those ingredients too. On success, `xpGained` is awarded when `Config.skills.enabled`, and the craft is logged as a `craft` category entry.
- A legacy **`UseableItem`** module (consumed from the inventory) either runs a `recipe` (same `Crafting.craft` path, business-logged) or rolls a `rewards` pool with `Kora.rewards.generate({ mode = 'weighted', rolls })`. The item is consumed up front and refunded if the outcome fails for any reason (recipe gone, inventory full, nothing could be carried).

### Useable Items

1. Add the item to the business's **Sales Items** list.
2. Open **Useable Items** and choose **Set status changes** or **Edit package contents** for that item.
3. For statuses, enter signed changes. For example, Food `-10` and Stress `-20` both lower those values. For a package, add the burger, drink, toy, or other contents with their quantities, then select **Save package**.

Set a progress duration and label on the status form or when saving package contents. Choose no animation, an emote name, or an animation dictionary, clip and flag. The server applies the selected behavior and consumes one item only after the bar completes. Set the duration to zero for instant use. Package contents are all granted together. If another business or resource already has a use handler for that item, its handler stays in place. Use **Remove behavior** to release a business's claim or before removing the item from Sales Items.

## Permissions model

- **Admin**: `State.isAdmin(src)` is `exports.kora_core:hasPermission(src, Config.adminPermission)` (default permission string `'admin'`). Admin is required to create, rename/reassign or delete a business, and to add, edit or remove any module (`authorise(src, businessId, true)` in `server/admin.lua`).
- **Boss**: `State.isBoss(src, job)` checks the caller's current job equals the business's job AND their job grade has `isboss = true` in that job's definition. `State.canManage` is `isAdmin OR isBoss`; it gates read-only business management (viewing logs and balance or opening the management console) and the admin-only mutations above have separate checks. The job boss grade is required to edit prices near a staffed till.
- **Employee**: `State.worksFor(src, job)` is true for ANY grade of that job (not just boss). `State.employeeAt(src, business, module?, requireDuty?)` is the shared gate for presence-sensitive actions: it requires the caller's job to match, optionally requires on-duty, and requires proximity — to the given module if one is passed, otherwise to any of the business's `Zone` modules (`State.nearBusiness`).
- Nothing here is purely a UI convenience: every one of these checks is re-run server-side inside the callback that performs the action, independent of what the client's NUI happened to show or gate.

## Replication and live editing

The server is the only writer. It publishes the public business snapshot in `GlobalState.kora_jobcreator` so new clients can initialize from the current definitions. Each definition has a server-computed business `rev`. On a live edit, the server sends only the changed business through `kora_jobcreator:client:business`; clients compare module data directly, keep unchanged modules' props, zones and targets, and rebuild only changed modules. Boot and player-load synchronization still use the full `kora_jobcreator:client:sync` snapshot. Module webhook URLs are server-only and stripped from every client-facing snapshot (`State.snapshot()` without `includePrivate`).

Entity-anchored props and their entity targets are built as soon as a client loads the business definition. They remain alive when that client exits a business Zone; zone-only targets still use the dynamic scope and are cleared on exit.

## Till economics: tax, commission, payment commission

- A **closed-shop sale** uses the same player payment transaction as an employee Store pickup. Customers choose Cash or Card in Appshell. The server reserves the shelf stock and restores it if the payment or delivery fails. After delivery, `Config.ClosedShop` (default `0.05`) is withheld from the gross and the rest is credited to the business account.
- A **closed-shop restock** (employee uses Stock Shop): Appshell lists accepted items in the employee's inventory and lets them deposit a quantity. The shelf uses the saved business price, a configured default or the existing shelf price; an item with no known price cannot be deposited. The server rechecks authorization, location, inventory, accepted item and shelf capacity, then writes only the item name, amount and shelf price to kora_inventory. If the shelf write fails, it attempts to return the item.
- An **item sale** (from a till's Take a payment option or the portable `cardmachine` item): the employee selects items from the business Sales Items list, sees their carried quantity, and enters quantities at the current business prices in Appshell. They choose the buyer from the nearby player list, including themselves. The buyer reviews the itemized invoice and chooses cash or card, then accepts or declines. The server rechecks the Sales Items list, seller inventory, buyer funds and distance between different players; after approval it charges the buyer and transfers the sold items into their inventory; if the buyer is the seller, the items return to that inventory while the selected account is charged. The selected till's commission percentage goes to the employee's bank, rounded down to whole dollars. The remainder goes to the job account in `kora_banking`. If payment fails, seller items are restored. If business credit fails, the resource attempts to remove delivered items, restore the seller, and refund the buyer.
