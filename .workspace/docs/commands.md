---
title: "Commands"
sidebar_position: 4
---


# Commands

One chat/console command, client-side, unrestricted at the command layer — access is enforced inside the console it opens, not by who may type the command.

## Built-in commands

### `/jobcreator`

Opens the Job Creator NUI console. An administrator (`Config.adminPermission`, default `admin`) sees the full business directory and may create/edit/delete businesses and modules. A non-admin with a boss grade for at least one business sees only the businesses they manage (balance, activity log, prices). A player with neither is told "You do not manage any business." and nothing opens.

| Field | Details |
| --- | --- |
| Context | In-game · client command (`Config.command`) |
| Arguments | No arguments. |
| Access | Anyone may run the command; what it shows depends on `kora_core` admin permission or job-boss grade, both re-checked server-side on every action inside the console. |

**Example**

```text
/jobcreator
```

**Result**

Opens the `kora_jobcreator:management` NUI app on the Businesses page (or directly on a business page if reopened mid-edit).

## Console and in-world UI

### Command summary

| Command | Access | Description |
| --- | --- | --- |
| `/jobcreator` | Everyone to run it | Opens the management console. The name is `Config.command`. An admin sees all businesses; a boss sees the businesses of their job; anyone else gets "You do not manage any business." The command is registered as unrestricted, so access is decided by the checks below. |

### Console

The console is a `kora_lib` app (id `kora_jobcreator:management`).

- **Businesses** view: searchable cards with job and staff present. Admins also get "Create business" (name and job).
- **Business** pages are separate sidebar entries:
  - **Overview** - balance, staff present, business id, job and management level. Admins can rename or reassign the business and delete it.
  - **Zones** (admin only) - add and remove multiple polygon business zones.
  - **Module pages** (admin only) - module types without a dedicated workspace page can be updated or deleted within the Appshell. There is no combined Modules page.
  - **Blips** (admin only) - add, edit and remove multiple map blips. Sprite IDs and named color IDs follow the [FiveM blip reference](https://docs.fivem.net/docs/game-references/blips/).
  - **Tills**, **Closed Shop**, **Stashes** and **Boss Menu** (admin only) - create, edit and delete these in the Appshell. Boss Menu has a dedicated page separate from tills. Tills support custom props; no-prop till and stash targets use exact-size boxes. Stash interaction range is configurable and checked server-side.
  - **Useable Items** (admin only) - choose a Sales Item and configure its status changes or package contents.
  - **Sales Items**, **Stores**, **Recipes** and **Crafters** (admin only) - manage sales stock, stores, recipes and crafting locations.
  - **Activity** - the latest log rows (up to 50 are requested).
  - **Debug** (admin only) - copy business or module data and toggle local zone and target outlines.

Create and edit actions stay inside the Appshell. Placement temporarily closes it while a raycast or zone creator captures the location, then reopens the same sidebar page. Selected prop models are spawned locally through Kora.entities.create and targeted as entities; leaving the prop blank creates a box-zone target. Business zones are polygon-only.

### In-world interactions

Target options are created from module definitions. See [Modules](./modules.md) for what each type adds. The card machine option appears on other players for anyone holding `Config.payment.item`.

Notifications use the title `Config.notifyTitle`. Dialogs and menus use `kora_lib` NUI.
