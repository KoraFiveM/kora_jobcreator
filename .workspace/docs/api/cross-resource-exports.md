---
title: "Cross-resource exports"
sidebar_position: 7
---


# Cross-resource exports

## Client

Two client exports: the local replicated-definitions mirror, and a way to open the management console from another client script.

Namespace: `exports.kora_jobcreator` · Source: `client/main.lua`

### Functions

2 client exports.

#### `exports.kora_jobcreator:getBusinesses()`

The client's locally replicated definitions — exactly what this client has synced, keyed by business id.

**Parameters**



**Returns**

- **table&lt;string, table>** — detached businessId -> definition snapshot (webhook URLs omitted).

**Example**

```lua
local businesses = exports.kora_jobcreator:getBusinesses()
```

**Representative console output**

```text
Reflects only what has been synced to THIS client so far; see `kora_jobcreator:server:hydrate` for the server's authoritative snapshot.
```

#### `exports.kora_jobcreator:openBusinessMenu()`

Opens the same console `/jobcreator` opens.

**Parameters**



**Returns**

- **No return value.**

**Example**

```lua
exports.kora_jobcreator:openBusinessMenu()
```

**Representative console output**

```text
Equivalent to running `/jobcreator` from another client script.
```

## Server

Read access to the business registry and staff counts for other server resources, plus a way to write into this resource's own activity log/webhook feed without duplicating that plumbing.

Namespace: `exports.kora_jobcreator` · Source: `server/admin.lua`

### Functions

5 server exports.

#### `exports.kora_jobcreator:getBusinesses()`

Every public business definition as a detached copy. Module webhooks and other server-only credentials are omitted.

**Parameters**



**Returns**

- **table[]** — array of `{ id, label, job, modules, rev }`, sorted by id.

**Example**

```lua
local businesses = exports.kora_jobcreator:getBusinesses()
```

**Representative console output**

```text
Webhook URLs are omitted. Mutating the returned copy does not change live state.
```

#### `exports.kora_jobcreator:getBusiness(id)`

One public business by id, as a detached copy (safe to mutate without affecting the live registry). Webhook credentials are omitted.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `id` | string |  |

**Returns**

- **business** — table, or `nil` if unknown.

**Example**

```lua
local business = exports.kora_jobcreator:getBusiness('burgershot')
```

**Representative console output**

```text
nil for an unknown or deleted id.
```

#### `exports.kora_jobcreator:getBusinessesByJob(job)`

Every business id assigned to a given kora_core job.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `job` | string |  |

**Returns**

- **ids** — sorted array of business id strings (possibly empty).

**Example**

```lua
local ids = exports.kora_jobcreator:getBusinessesByJob('burgershot')
```

**Representative console output**

```text
{ 'burgershot' }
```

#### `exports.kora_jobcreator:getStaffCounts()`

Current staffed-presence counts for every business with at least one person present (pruned against live job/duty/proximity first).

**Parameters**



**Returns**

- **table&lt;string, integer>** — businessId -> count.

**Example**

```lua
local counts = exports.kora_jobcreator:getStaffCounts()
```

**Representative console output**

```text
{ burgershot = 2 }
```

#### `exports.kora_jobcreator:recordBusinessLog(businessId, category, message, amount?)`

Lets another server resource append a bounded, sanitized row to a business's activity log/webhook feed. Calls are limited to 20 per minute per resource.

**Parameters**

| Name | Type | Description |
| --- | --- | --- |
| `businessId` | string |  |
| `category` | string | Up to 32 letters, digits, `_` or `-`; defaults to `admin` when omitted. |
| `message` | string | Non-empty text, control characters removed, maximum 512 characters. |
| `amount?` | number | Optional finite number; rounded down to a whole number when logged. |

**Returns**

- **ok** — true on success.
- **err** — caller, rate limit, input validation, or unknown business error.

**Example**

```lua
exports.kora_jobcreator:recordBusinessLog('burgershot', 'admin', 'Reassigned a till from a linked resource.')
```

**Representative console output**

```text
Writes the row and, if a webhook is configured for this business's job (or `Config.webhooks.default`, server-only config in `server/config.lua`), posts a Discord embed.
```

### Quick reference

#### Server

| Export | Returns |
| --- | --- |
| `getBusinesses()` | Detached array of public businesses, sorted by id; module webhook fields are omitted. |
| `getBusiness(id)` | Detached public business definition, or `nil`; module webhook fields are omitted. |
| `getBusinessesByJob(job)` | Sorted array of business ids whose `job` equals the argument. |
| `getStaffCounts()` | Table of business id to number of verified on-duty staff inside. |
| `recordBusinessLog(businessId, category, message, amount)` | `true`, or `false` with a validation/rate-limit error. Writes the bounded log row, `Kora.logging` event and configured webhook. |

```lua
local ids = exports.kora_jobcreator:getBusinessesByJob('burgershot')
exports.kora_jobcreator:recordBusinessLog('burgershot', 'admin', 'Audit note', nil)
```

#### Client

| Export | Returns |
| --- | --- |
| `getBusinesses()` | Detached table keyed by business id of the replicated definitions (module `webhook` removed). |
| `openBusinessMenu()` | Opens the console, as `/jobcreator` does. |

### Limits and related APIs

Server registry exports omit webhook credentials and return detached copies. Use the client export or replicated snapshot for client-facing data.

## Customer checkout

The customer Appshell uses the server callbacks documented in [Point of sale and stashes](./pos-stash.md). Checkout uses kora_core's `transaction` for payment and item delivery and kora_inventory's `GetShopItems` and `SetShopItems` for the shelf.

Boss price editing also uses the [till price callbacks](./pos-stash.md). The **Open boss menu** till option calls `Kora.bridge.openBossMenu()`.
