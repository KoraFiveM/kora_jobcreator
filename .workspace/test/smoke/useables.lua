-- Actual state/admin edits and inventory use dispatch, with inert host and SQL boundaries.
local H = dofile('.workspace/test/harness.lua')
local check = H.ok
local source = arg[1] or 'server'
local function noop() end
local function copy(value)
    if type(value) ~= 'table' then return value end
    local out = {}; for key, item in pairs(value) do out[key] = copy(item) end; return out
end
local env = {}; for name, value in pairs(_G) do env[name] = value end
local handlers, callbacks, native, logs, notify, registrations = {}, {}, {}, {}, {}, {}
local counts = { box = 20, box2 = 20, ingredient = 20 }
local itemNames = { 'box', 'box2', 'old_reward', 'new_reward', 'other_reward', 'ingredient', 'recipe_old', 'recipe_new' }
local definitions = {}
for _, name in ipairs(itemNames) do
    definitions[name] = { name = name, label = name, weight = 1, type = 'item' }
end
local player = {
    citizenid = 'CID7', name = 'Player 7', items = {}, job = { name = 'shop', onduty = true },
    metadata = { hunger = 5, thirst = 90, stress = 40 },
}
local function rebuildItems()
    player.items = {}; local slot = 0
    for _, name in ipairs(itemNames) do
        if (counts[name] or 0) > 0 then slot = slot + 1; player.items[slot] = { name = name, amount = counts[name], slot = slot, info = {} } end
    end
end
rebuildItems()
local core = {
    getShared = function(_, _, name) return definitions[name] end,
    allShared = function() return {} end,
    getPlayerData = function(_, _, path)
        local value = player
        for _, key in ipairs(path or {}) do value = value and value[key] end
        return value
    end,
    setPath = function(_, _, path, value)
        check(path[1] == 'items' and #path == 1, 'atomic craft commits the whole inventory')
        player.items = copy(value)
        counts = {}
        for _, item in pairs(player.items) do counts[item.name] = (counts[item.name] or 0) + item.amount end
        return true
    end,
    getMetaData = function() return player.metadata end,
    isPhysicalCash = function() return false end,
    incrementMetaData = function(_, _, key, delta, min, max)
        player.metadata[key] = math.min(max, math.max(min, player.metadata[key] + delta))
        return player.metadata[key]
    end,
    hasPermission = function() return true end,
    getItemCount = function(_, _, name) return counts[name] or 0 end,
    canCarry = function() return true end,
    removeItem = function(_, _, name, amount)
        if (counts[name] or 0) < amount then return false end
        counts[name] = counts[name] - amount; rebuildItems(); return true
    end,
    addItem = function(_, _, name, amount) counts[name] = (counts[name] or 0) + amount; rebuildItems(); return true end,
}
env.KoraLang = function(key) return key end
env.GlobalState = {}
env.GetCurrentResourceName = function() return 'kora_inventory' end
local inventoryCaller = 'kora_jobcreator'
env.GetInvokingResource = function() return inventoryCaller end
env.GetGameTimer = function() return 1000 end
env.GetPlayerRoutingBucket = function() return 0 end
env.CreateThread, env.Wait, env.RegisterCommand = noop, noop, noop
env.AddEventHandler = function(name, callback) handlers[name] = handlers[name] or {}; handlers[name][#handlers[name] + 1] = callback end
env.RegisterNetEvent = env.AddEventHandler
env.TriggerClientEvent, env.TriggerEvent = noop, noop
local clientEvents = {}
env.Kora = {
    resources = {}, compat = { isCallable = function(value) return type(value) == 'function' end },
    callback = { register = noop }, sql = {}, util = {},
    logging = { warn = noop, error = noop },
}
-- Cfx's exports boundary requires table resource access and callable registration.
env.exports = setmetatable({ kora_core = core }, { __call = function(_, name, fn) native[name] = fn end })
local function load(path, target) assert(loadfile(path, 't', target or env))() end
local function sibling(name)
    local path = '../' .. name .. '/'
    local manifest = io.open(path .. 'fxmanifest.lua', 'r')
    if not manifest then return '../../[pre]/' .. name .. '/' end
    manifest:close()
    return path
end

local libDir, inventoryDir = sibling('kora_lib'), sibling('kora_inventory')
load(libDir .. 'local/resources/server.lua')
load(libDir .. 'modules/util/shared.lua')
load(inventoryDir .. 'config.lua')
load(inventoryDir .. 'shared.lua')
load(inventoryDir .. 'server.lua')
load(inventoryDir .. 'server/crafting.lua')
local inventory = env.KoraInventory
local job = {}; for name, value in pairs(env) do job[name] = value end
job.GetCurrentResourceName = function() return 'kora_jobcreator' end
local clock = 1000
job.GetGameTimer = function() return clock end
job.TriggerClientEvent = function(name, target, ...) clientEvents[#clientEvents + 1] = { name, target, ... } end
job.KoraJobCreator = {
    logs = { record = function(business, entry) logs[#logs + 1] = { business = business, entry = entry } end, recent = noop },
    pos = { register = noop, resetBusiness = noop, newSalePriceStatement = noop },
    staff = { counts = function() return {} end },
}
local encoded, serial, failWrite, delayWrite = {}, 0, false, false
job.json = {
    encode = function(value) serial = serial + 1; local token = tostring(serial); encoded[token] = copy(value); return token end,
    decode = function(token) return copy(encoded[token]) end,
}
job.Kora = {
    blips = { getCategoryIds = function() return {} end },
    util = { fnv1a = function(value) return value end },
    sql = { execute = function()
        if delayWrite then coroutine.yield() end
        if failWrite then return nil, 'controlled failure' end
        return true
    end },
    shared = { get = function(kind, name)
        if kind == 'items' then return definitions[name] end
        return { name = 'shop', grades = {} }
    end, all = function() return {} end },
    logging = { warn = noop, error = noop },
    callback = { register = function(name, callback) callbacks[name] = callback end },
    bridge = { sendNotify = function(src, payload) notify[#notify + 1] = { src = src, payload = payload } end },
    rewards = { generate = function(pool, options)
        local result = {}; for _ = 1, options.rolls do result[#result + 1] = copy(pool[1]) end; return result
    end },
}
job.Kora.sql.transaction = function() return not failWrite end
local inventoryExports = {}
for name, fn in pairs(native) do inventoryExports[name] = function(_, ...) return fn(...) end end
local create = inventoryExports.createUseable
inventoryExports.createUseable = function(_, name, callback)
    registrations[name] = (registrations[name] or 0) + 1; return create(nil, name, callback)
end
job.exports = setmetatable({ kora_core = core, kora_inventory = inventoryExports }, { __call = noop })
load('config.lua', job); load('shared/schema.lua', job)
for _, name in ipairs({ 'state', 'functions', 'recipes', 'crafting', 'register', 'admin' }) do
    load(source .. '/' .. name .. '.lua', job)
end
local State, Crafting = job.KoraJobCreator.state, job.KoraJobCreator.crafting
State.ready = true
local function call(name, ...) return callbacks['kora_jobcreator:server:' .. name](7, ...) end
local function module(item, reward, consume, rolls)
    return { moduleType = 'UseableItem', item = item, consume = consume or 1, useType = 'reward',
        rewards = { { item = reward, amount = 1, chance = 1 } }, rolls = rolls or 1 }
end
local function use(name) return inventory.api.useItem(7, name) end
check(call('createBusiness', { id = 'a', label = 'Original A', job = 'shop' }) == 'a', 'actual admin creates business')
local first = job.KoraJobCreator.recipes.save(State.get('a'), nil, {
    label = 'First', ingredients = { { item = 'ingredient', amount = 2 } }, give = { { item = 'recipe_old', amount = 1 } },
})
local second = job.KoraJobCreator.recipes.save(State.get('a'), nil, {
    label = 'Second', ingredients = { { item = 'ingredient', amount = 3 } }, give = { { item = 'recipe_new', amount = 2 } },
})
H.ok(first and second, 'private recipes save using their server-generated IDs')
check(call('saveModule', 'a', nil, module('box', 'old_reward')), 'actual admin creates useable module')
check(use('box'), 'native use dispatch executes initial registered callback')
check(counts.old_reward == 1 and counts.box == 19, 'initial definition consumes and grants once')
check(call('saveModule', 'a', 1, module('box', 'new_reward', 2, 2)), 'actual admin edits same item definition')
check(use('box'), 'native dispatch runs after edit')
check(counts.new_reward == 2 and counts.old_reward == 1 and counts.box == 17, 'edited definition updates consumption/rewards/rolls')
check(registrations.box == 1, 'same-item edit reuses one global handler')
check(call('editBusiness', 'a', { label = 'Renamed A' }), 'actual business edit succeeds')
check(use('box') and logs[#logs].business.label == 'Renamed A', 'current business metadata reaches use logs')
check(call('saveModule', 'a', 1, { moduleType = 'UseableItem', item = 'box', consume = 1, useType = 'recipe', recipe = first }),
    'actual admin switches reward item to first recipe')
local boxBefore, ingredientBefore, rewardsBefore = counts.box, counts.ingredient, counts.new_reward
check(use('box') and counts.box == boxBefore - 1 and counts.ingredient == ingredientBefore - 2 and counts.recipe_old == 1,
    'first recipe uses current consume/ingredients/output through actual capacity query')
check(counts.new_reward == rewardsBefore and notify[#notify].payload.message == 'You made 1x recipe_old.', 'reward-to-recipe switch uses recipe outcome')
check(call('saveModule', 'a', 1, { moduleType = 'UseableItem', item = 'box', consume = 3, useType = 'recipe', recipe = second }),
    'actual admin edits current recipe reference and consume')
boxBefore, ingredientBefore = counts.box, counts.ingredient
check(use('box') and counts.box == boxBefore - 3 and counts.ingredient == ingredientBefore - 3
    and counts.recipe_new == 2 and counts.recipe_old == 1, 'recipe edit replaces prior recipe and consumption')
check(notify[#notify].payload.message == 'You made 2x recipe_new.' and logs[#logs].business.label == 'Renamed A',
    'current recipe outcome and business metadata reach notification/log')
check(registrations.box == 1, 'reward/recipe edits retain stable handler')
check(call('saveModule', 'a', 1, module('box', 'new_reward', 2, 2)), 'actual admin switches recipe back to reward')

failWrite = true
check(call('saveModule', 'a', 1, module('box', 'other_reward')) == false, 'failed persistence rejects edit')
failWrite = false
local before = counts.new_reward
check(use('box') and counts.new_reward == before + 2 and not counts.other_reward, 'failed edit leaves live binding unchanged')
check(call('createBusiness', { id = 'b', label = 'Business B', job = 'shop' }) == 'b', 'second business exists')
H.nope(call('saveModule', 'b', nil, module('box', 'other_reward')), 'a duplicate is rejected before it can persist')
H.equal(#State.get('b').modules, 0, 'the losing business gets no duplicate definition')
before = counts.new_reward
check(use('box') and counts.new_reward == before + 2 and not counts.other_reward, 'the original handler keeps its behavior')
check(call('saveModule', 'a', 1, module('box2', 'other_reward')), 'edit item name succeeds')
local oldCount, oldReward, notificationCount, logCount = counts.box, counts.new_reward, #notify, #logs
check(use('box') == false, 'renamed item old handler becomes inactive')
check(counts.box == oldCount and counts.new_reward == oldReward and #notify == notificationCount and #logs == logCount,
    'inactive handler consumes/grants/notifies/logs nothing')
check(use('box2') and counts.other_reward == 1, 'new item is registered and works')
check(call('removeModule', 'a', 1), 'remove module succeeds')
local box2Before, rewardBefore = counts.box2, counts.other_reward
check(use('box2') == false and counts.box2 == box2Before and counts.other_reward == rewardBefore, 'deleted module becomes inert')
check(call('saveModule', 'b', nil, module('box2', 'old_reward')), 'other business can now bind inactive item')
check(use('box2') and counts.old_reward == 2, 'reassigned item resolves new business/module')
check(registrations.box2 == 1, 'reassignment preserves stable global handler')
failWrite = true
check(call('deleteBusiness', 'b') == false, 'failed delete rejects before removing live binding')
failWrite = false
box2Before, rewardBefore = counts.box2, counts.old_reward
check(State.get('b') and use('box2') and counts.box2 == box2Before - 1 and counts.old_reward == rewardBefore + 1,
    'failed delete retains current business and item behavior')

check(call('deleteBusiness', 'b'), 'delete business succeeds')
box2Before, rewardBefore = counts.box2, counts.old_reward
check(use('box2') == false and counts.box2 == box2Before and counts.old_reward == rewardBefore, 'deleted business becomes inert')
local status = {
    useType = 'status', status = { hunger = -10, thirst = 20, stress = -25, health = 5, armor = -10 },
    time = 2500, progressLabel = 'Taking the item', animation = { type = 'emote', name = 'clipboard' },
}
H.nope(call('saveUseable', 'a', 'box', status), 'a new useable must be in Sales Items')
check(call('saveModule', 'a', nil, { moduleType = 'SalesItems', items = { 'box', 'box2' } }), 'sales list saved')
check(call('createBusiness', { id = 'b', label = 'Business B', job = 'shop' }), 'second business recreated')
check(call('saveModule', 'b', nil, { moduleType = 'SalesItems', items = { 'box', 'box2' } }), 'both businesses can sell it')

delayWrite = true
local claimed
local save = coroutine.create(function() claimed = call('saveUseable', 'a', 'box', status) end)
assert(coroutine.resume(save))
delayWrite = false
H.nope(call('saveUseable', 'b', 'box', status), 'an in-flight assignment reserves the item for its business')
assert(coroutine.resume(save))
H.ok(claimed, 'the first assignment commits')
H.nope(call('saveUseable', 'b', 'box', status), 'the other business cannot overwrite the saved assignment')
H.nope(call('saveModule', 'a', 1, { moduleType = 'SalesItems', items = { 'box2' } }),
    'Sales Items cannot remove an item with an active behavior')
H.equal(registrations.box, 1, 'new behavior reuses the existing item handler')

boxBefore = counts.box
local progressResult, progressElapsed = false, 0
job.Kora.callback.trigger = function(src, name, item, settings)
    H.equal(src, 7, 'the progress request goes to the player using the item')
    H.equal(name, 'kora_jobcreator:client:useableProgress', 'the use starts its progress callback')
    H.equal(item, 'box', 'the server passes the configured item')
    H.equal(settings.time, 2500, 'the server sends the saved duration')
    H.equal(settings.progressLabel, 'Taking the item', 'the server sends the saved label')
    H.equal(settings.animation.name, 'clipboard', 'the server sends the saved emote')
    clock = clock + progressElapsed
    return progressResult
end
H.nope(use('box'), 'cancellation rejects the use')
H.equal(counts.box, boxBefore, 'cancellation preserves the item')
H.equal(player.metadata.stress, 40, 'cancellation leaves statuses alone')
progressResult = true
H.nope(use('box'), 'a result before the configured duration is rejected')
H.equal(counts.box, boxBefore, 'early completion does not consume the item')
progressElapsed = 2500
H.ok(use('box'), 'the inventory runs the status behavior after the full duration')
H.equal(counts.box, boxBefore - 1, 'status use removes one item')
H.equal(player.metadata.hunger, 0, 'negative Food change lowers hunger and clamps at zero')
H.equal(player.metadata.thirst, 100, 'positive thirst change clamps at 100')
H.equal(player.metadata.stress, 15, 'negative stress change is applied')
H.equal(clientEvents[#clientEvents][1], 'kora_jobcreator:client:useableVitals', 'ped vitals use a server-issued event')
H.equal(clientEvents[#clientEvents][2], 7, 'vitals are sent to the player using the item')
H.equal(clientEvents[#clientEvents][3], 5, 'health is passed as a signed delta')
H.equal(clientEvents[#clientEvents][4], -10, 'armor is passed as a signed delta')

local replacements = { useType = 'package', time = 3000, animation = {
    type = 'animation', dict = 'mp_arresting', clip = 'a_uncuff', flag = 47,
}, contents = {
    { item = 'recipe_old', amount = 2 }, { item = 'recipe_new', amount = 1 }, { item = 'ingredient', amount = 3 },
} }
local mixed = copy(replacements)
mixed.status = { stress = -20 }
H.nope(call('saveUseable', 'a', 'box', mixed), 'the server rejects mixed status and package behaviors')
job.Kora.callback.trigger = function(_, _, _, settings)
    H.equal(settings.time, 3000, 'package progress uses its saved duration')
    H.equal(settings.animation.flag, 47, 'package progress uses its saved animation flag')
    clock = clock + settings.time
    return progressResult
end
H.nope(call('saveUseable', 'a', 'box', { useType = 'package', contents = { { item = 'not_registered', amount = 1 } } }),
    'the server rejects unknown package outputs')
H.ok(call('saveUseable', 'a', 'box', replacements), 'an owner can change statuses into a package')
boxBefore, ingredientBefore = counts.box, counts.ingredient
local oldOutput, newOutput = counts.recipe_old, counts.recipe_new
progressResult = false
H.nope(use('box'), 'cancelling package progress keeps it closed')
H.equal(counts.box, boxBefore, 'the cancelled package is still in the inventory')
H.equal(counts.recipe_old, oldOutput, 'a cancelled package grants nothing')
progressResult = true
local previousWeight = env.Config.kora_inventory.playerMaxWeight
env.Config.kora_inventory.playerMaxWeight = 1
H.nope(use('box'), 'the package stays unopened when the inventory cannot carry its contents')
H.equal(counts.box, boxBefore, 'failed opening retains the original package')
H.equal(counts.recipe_old, oldOutput, 'failed opening does not grant any output')
env.Config.kora_inventory.playerMaxWeight = previousWeight
H.ok(use('box'), 'native inventory opens the package as one transaction')
H.equal(counts.box, boxBefore - 1, 'one package is consumed')
H.equal(counts.recipe_old, oldOutput + 2, 'first output is delivered')
H.equal(counts.recipe_new, newOutput + 1, 'second output is delivered')
H.equal(counts.ingredient, ingredientBefore + 3, 'third output is delivered')

H.ok(call('saveUseable', 'a', 'box', false), 'the owner can remove the behavior')
H.ok(call('saveUseable', 'b', 'box', status), 'another seller can claim the item after removal')
inventoryCaller = 'existing_resource'
local function externalHandler() return true end
native.createUseable('box2', externalHandler)
inventoryCaller = 'kora_jobcreator'
H.nope(call('saveUseable', 'a', 'box2', status), 'a registered external use handler is protected')
H.equal(native.getUseable('box2').resource, 'existing_resource', 'the earlier handler remains the owner')
H.ok(call('saveUseable', 'b', 'box', false), 'reassigned item can be removed')

-- Drive the real creator sidebar and actions against the same server callbacks.
local client = {}; for name, value in pairs(_G) do client[name] = value end
local app, clientHandlers
local inGameProgress, inventoryClosed
clientHandlers = {}
client.Config, client.json = job.Config, job.json
client.KoraJobCreator = { schema = job.KoraJobCreator.schema, Business = { create = noop, destroy = noop } }
client.GetCurrentResourceName, client.RegisterCommand, client.AddEventHandler = job.GetCurrentResourceName, noop, noop
client.CreateThread, client.Wait = noop, noop
client.GetResourceState = function() return 'missing' end
client.RegisterNetEvent = function(name, handler) clientHandlers[name] = handler end
client.exports = setmetatable({ kora_core = { getPlayerData = function(_, path)
    return player[path[1]]
end }, kora_inventory = { closeInventory = function() inventoryClosed = true end } }, { __call = noop })
client.Kora = {
    shared = { get = job.Kora.shared.get, all = function(kind)
        local out = {}
        if kind == 'items' then for _, item in pairs(definitions) do out[#out + 1] = item end end
        return out
    end },
    progressbar = { start = function(options) inGameProgress = options; return true end },
    callback = { register = function(name, handler) clientHandlers[name] = handler end, trigger = function(name, ...)
        if name == 'kora_jobcreator:server:balance' then return 0 end
        local result, err = callbacks[name](7, ...)
        clientHandlers['kora_jobcreator:client:sync'](State.snapshot())
        return result, err
    end },
    nui = { isAppOpen = function() return false end, registerApp = function(value) app = value end, openApp = noop },
}
load('client/state.lua', client)
load('client/functions.lua', client)
load('client/creator.lua', client)
load('client/main.lua', client)
clientHandlers['kora_jobcreator:client:sync'](State.snapshot())
client.CreateThread = function(fn) fn() end
client.KoraJobCreator.creator.setAdmin(true)
client.KoraJobCreator.creator.open()

local function act(action, item, values)
    local result = app.onAction(action, { itemId = item, value = values })
    H.ok(result and result.update, ('Creator action %s applies: %s'):format(action, result and result.notice and result.notice.message or ''))
    app.navigation = result.update.navigation
end

local function useablePage()
    for _, view in ipairs(app.navigation) do
        if view.id == 'useable-items' then return view.content end
    end
end

act('businesses:select', 'a')
H.equal(#useablePage().blocks[1].items, 2, 'the Useable Items sidebar lists only this business Sales Items')
act('useables:status', 'box', { hunger = -10, stress = -25, time = 1200,
    progressLabel = 'Using status item', animationType = 'emote', emote = 'mechanic' })
H.equal(State.get('a').modules[2].status.hunger, -10, 'the status form saves the selected item')
H.equal(State.get('a').modules[2].time, 1200, 'the status form saves its progress duration')
H.equal(State.get('a').modules[2].animation.name, 'mechanic', 'the status form saves its emote string')
act('useables:package', 'box')
act('useables:add-content', nil, { item = 'recipe_new', amount = 2 })
act('useables:add-content', nil, { item = 'ingredient', amount = 3 })
act('useables:amount', 'recipe_new', { amount = 4 })
H.equal(#useablePage().blocks[1].items, 2, 'the package editor keeps a list of all contents')
act('useables:package-save', nil, { time = 1600,
    progressLabel = 'Opening package', animationType = 'animation', dict = 'mp_arresting', clip = 'a_uncuff', flag = 49 })
local savedPackage = State.get('a').modules[2]
H.equal(savedPackage.contents[1].amount, 4, 'the package saves the edited quantity')
H.equal(savedPackage.status, nil, 'switching to package replaces the previous status behavior')
H.ok(clientHandlers['kora_jobcreator:client:useableProgress']('box', savedPackage), 'the client returns bar completion')
H.ok(inventoryClosed, 'the progress bar closes the inventory first')
H.equal(inGameProgress.duration, 1600, 'the saved duration reaches kora_lib')
H.equal(inGameProgress.label, 'Opening package', 'the saved label reaches kora_lib')
H.equal(inGameProgress.anim.dict, 'mp_arresting', 'the dictionary reaches kora_lib')
H.equal(inGameProgress.anim.clip, 'a_uncuff', 'the clip reaches kora_lib')
H.equal(inGameProgress.anim.flag, 49, 'the animation flag reaches kora_lib')
H.equal(inGameProgress.emote, nil, 'an animation sends no emote option')
act('businesses:select', 'b')
H.equal(#useablePage().blocks[1].items[1].actions, 0, 'another business cannot edit a claimed item')
act('businesses:select', 'a')
act('useables:delete', 'box')
H.equal(#State.get('a').modules, 1, 'remove behavior leaves the sales list intact')

client.PlayerPedId = function() return 1 end
client.IsEntityDead = function() return false end
client.GetEntityMaxHealth = function() return 200 end
client.GetEntityHealth = function() return 196 end
client.GetPedArmour = function() return 5 end
local health, armor
client.SetEntityHealth = function(_, value) health = value end
client.SetPedArmour = function(_, value) armor = value end
client.source = 7
clientHandlers['kora_jobcreator:client:useableVitals'](10, -10)
H.equal(health, nil, 'local callers cannot apply vitals through the server event')
client.source = 65535
clientHandlers['kora_jobcreator:client:useableVitals'](10, -10)
H.equal(health, 200, 'health is capped at the living maximum for the ped')
H.equal(armor, 0, 'armor is capped at zero')

Crafting.registerUseable({ id = 'direct', label = 'Direct helper' }, module('box', 'other_reward', 0))
rewardBefore = counts.other_reward
check(use('box') and counts.other_reward == rewardBefore + 1, 'direct two-argument helper remains compatible')
for _, callback in ipairs(handlers.onResourceStop or {}) do callback('kora_jobcreator') end
rewardBefore = counts.other_reward
check(use('box') == false and counts.other_reward == rewardBefore, 'existing provider owner-stop cleanup still applies')
H.finish('useables')
