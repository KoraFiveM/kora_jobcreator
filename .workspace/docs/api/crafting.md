---
title: "Crafting"
sidebar_position: 6
---


# Crafting

Crafting benches and legacy recipe useables use `Crafting.craft` with private business recipes. The Useable Items page also supports status changes and packages used directly from the player's inventory, with configurable progress bars.

Namespace: `Kora.callback (server)` · Source: `server/crafting.lua`

## How it works

A crafter holds recipe **ids**, not recipes: either one list on a single anchored bench, or one list per category on a crafter with categories. Each id resolves only to the business's own SQL recipe (see [Recipes and stores](./job-recipes.md)). The client never sends a recipe, only a business id, a module index, a category id and a recipe id; the server looks the recipe up itself.

Server-side order in `kora_jobcreator:server:craft` (`server/crafting.lua`):

1. The business and module must exist and the module must be a `Crafting` module.
2. The caller must work the business's job. `public` does not open a crafter.
3. The category must exist on that module (`default` names a single bench).
4. The recipe id must be in that category's list, not merely a recipe that exists anywhere.
5. **Proximity**: `State.nearModule` must pass against every location of the category (or every anchor point of a single bench), or the call fails with `'You are not at the bench.'`.
6. `Crafting.craft` runs the transaction.

**Crafting.craft** (shared by the bench callback and `UseableItem` recipe-type useables) checks `levelRequired` (only when `Config.skills.enabled`), rejects a recipe that produces nothing, checks ingredients and room for every output, double-checks combined capacity with `exports.kora_inventory:CanCraftItems`, then removes ingredients one at a time and adds every output one at a time. If an ingredient removal fails partway, the ingredients already removed are refunded; if granting an output fails, every removed ingredient is refunded. On success `xpGained` is awarded (when skills are enabled) and the craft is logged as `craft`.

A legacy **`UseableItem`** module either runs a `recipe` (same `Crafting.craft` path, resolved against that business's recipes first) or rolls a `rewards` pool with `Kora.rewards.generate({ mode = 'weighted', rolls })`. The item is consumed up front and refunded if the outcome fails for any reason.

For **status** useables, the server consumes one item, adjusts hunger, thirst and stress through kora_core, and tells the player's client to apply any health or armor changes. For **packages**, kora_inventory commits the input removal and every output together after checking capacity. Both behaviors are configured from the same business's Sales Items. When a duration is set, the server requests a cancellable progress bar from that player and rechecks elapsed time, the item and its saved definition before applying either behavior.

## Terms used on this page

| Term | Meaning |
| --- | --- |
| State.nearModule | The server-authoritative proximity check (`server/state.lua`): true if the caller is within range of any saved coordinate. For a single bench the radius covers its zone shape plus the module's `distance`; category locations include their box/polygon extent plus twice the module's `distance`. Prop locations use the same server-side distance check as their entity anchor. |
| CanCraftItems | A combined pre-flight capacity check against `exports.kora_inventory`, run before any ingredient is actually removed, so the vastly more common failure (not enough room, not enough ingredients) never has to be unwound. |

## Business recipe fields

Pass an options table as the final argument to a play function. Omit the table or any field to use its default. A `?` after a name means the option is optional.

| Option | Type | Description |
| --- | --- | --- |
| `label` | string | Shown in the crafting menu. |
| `time / progressLabel` | integer / string | `time` (ms) drives the client progress bar; omit for an instant craft. The Appshell defaults time to 5000 ms and the label to `Crafting {item.label}`. |
| `animation` | table | `{ type = 'animation', dict, clip, flag }` or `{ type = 'emote', name }` for the progress bar. The Appshell defaults an animation to `mp_arresting`, `a_uncuff`, flag `47`; animation and emote are optional. |
| `ingredients / give` | table[] | `{ item, amount }` consumed / produced. Enforced and applied server-side regardless of what the client's progress bar showed. |
| `levelRequired / xpGained?` | table[] | `{ skill, level }` / `{ skill, xp }` — only enforced/awarded when `Config.skills.enabled` is true. The Appshell lists skills from `kora_skills` and defaults to no skill. |

## Functions

2 server callbacks. `Crafting.registerUseable`, `Crafting.craft` and `Crafting.entries` are internal Lua functions on `KoraJobCreator.crafting`, not callbacks or exports.

### `Kora.callback.trigger('kora_jobcreator:server:craft', businessId, moduleIndex, categoryId, recipeId)`

Runs one recipe for the caller. The older three-argument form `(businessId, moduleIndex, recipeId)` still crafts at a single bench.

| Name | Type | Description |
| --- | --- | --- |
| `src` | integer | Player server id, supplied automatically to the handler. |
| `businessId` | string | |
| `moduleIndex` | integer | The Crafting module's 1-based position in the business. |
| `categoryId` | string | A category id on that crafter, or `default` for a single bench. |
| `recipeId` | string | Must be in that category's (or bench's) recipe list. |

**Returns** `true, message` on success with a generic success message, otherwise `false` and one of: `'Unknown business.'`, `'Unknown crafting bench.'`, `'You do not work here.'`, `'Unknown crafting station.'`, `'That is not made here.'`, `'Unknown recipe.'`, `'You are not at the bench.'`, `'You need <skill> level <n>.'`, `'That recipe produces nothing.'`, `'You are missing ingredients.'`, `'You do not have room for that.'`. Rate-limited to 20 per 10 s.

```lua
local ok, message = Kora.callback.trigger('kora_jobcreator:server:craft', 'diner', 6, 'prep', 'salad')
```

### `Kora.callback.trigger('kora_jobcreator:server:benchRecipes', businessId, moduleIndex, categoryId)`

Returns the recipes one category (or a single bench, `default`) offers, in order, each with its `id` and an `output` entry (its first `give` item) for the menu image. Requires the caller's job to match the business. Rate-limited to 20 per 10 s.

## Limits and related APIs

Recipes are private to each business. Create and edit them in that business’s Appshell; changes take effect immediately. Skill gating is entirely inert unless `Config.skills.enabled = true` and the integration functions in `config.lua` are backed by a real skills system.

## Related guides

- [Point of sale & stashes](./pos-stash.md)
- [Business registry & admin console](./registry-admin.md)
