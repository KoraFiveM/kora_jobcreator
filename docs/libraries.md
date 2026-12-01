---
title: Libraries and seeds
sidebar_position: 8
---

# Libraries and seeds

Two shared Lua libraries are loaded from `shared/` (see `fxmanifest.lua`): shop-item lists and first-boot business seeds. Recipes are created per business in the Job Creator Appshell and stored in SQL.

## Shop-item lists

`shared/shopitems/*.lua` fills `Config.shopItems`, keyed by list name. A POS module names lists in `items`.

```lua
Config.shopItems['burgershot'] = {
    { item = 'burger', price = 12 },
    { item = 'sprunk' },
}
```

An entry with `price` is fixed (it cannot be repriced, and the employee is not asked). An entry without `price` is allowed and priced by the employee on first stocking; the price is remembered. If a list is referenced, only its items may be stocked.

## Seeds

`shared/businesses/*.lua` appends business definitions to `Config.seeds`. A seed is an ordinary business definition (`id`, `label`, `job`, `modules`) plus an optional seed-only `jobDefinition`.

- A business is inserted only if no business with that id exists and no deletion marker exists in `kora_jobcreator_deleted`. Deleting or editing it in-game always wins; an admin can still recreate the same id by hand.
- A `jobDefinition` is registered with `kora_core` (`registerShared('jobs', ...)`) on every boot when no job of that name exists yet, because the job registry is rebuilt in memory each start. A server that already defines the job keeps its own.

The shipped seed is `burgershot`: a job with grades Trainee, Cook, Shift Lead and Manager (boss); and modules Zone (sphere, radius 22), Blip, POS `burgershot_till` (a staffed till with a panic button), Stash `burgershot_fridge`, SalesItems (burger, fries, water_bottle, sprunk) and BossMenu "Manager Desk". Create its recipes in the business Recipes page. To avoid it, delete `shared/businesses/burgershot.lua`.
