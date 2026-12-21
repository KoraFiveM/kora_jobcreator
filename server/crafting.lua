-- Crafting benches and useable items.
-- The client sends only a business id, module index, crafter category and
-- recipe id. The server resolves the recipe from that business's private SQL
-- recipes and checks ingredients and capacity before changing inventory.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local State = KoraJobCreator.state
local Logs = KoraJobCreator.logs
local Recipes = KoraJobCreator.recipes

local Crafting = {}
KoraJobCreator.crafting = Crafting

---@param id any
---@param businessId? string
---@return table|nil recipe
function Crafting.recipe(id, businessId)
    return (Recipes.get(businessId, id))
end

---@param recipe table
---@param field 'ingredients'|'give'
---@return table[]
local function entries(recipe, field)
    local out = {}
    for _, raw in ipairs(recipe[field] or {}) do
        local name = type(raw) == 'table' and (raw.item or raw.name) or nil
        if type(name) == 'string' then
            out[#out + 1] = {
                item = name:lower(),
                amount = math.max(math.floor(tonumber(raw.amount or raw.count) or 1), 1),
                info = type(raw.info or raw.metadata) == 'table' and (raw.info or raw.metadata) or nil,
            }
        end
    end
    return out
end
Crafting.entries = entries

---@param src integer
---@param recipe table
---@return boolean ok, string|nil err
local function meetsSkills(src, recipe)
    if not Config.skills.enabled then
        return true
    end
    for _, requirement in ipairs(recipe.levelRequired or {}) do
        local skill = requirement.skill
        local needed = tonumber(requirement.level) or 0
        local have = tonumber(Config.skills.getLevel(src, skill)) or 0
        if have < needed then
            return false, ('You need %s level %d.'):format(tostring(skill), needed)
        end
    end
    return true
end

---Runs one craft. Callers must have already established that `src` is entitled
---to this recipe (a bench they are standing at, or an item they just used).
---@param src integer
---@param recipe table
---@param business? table
---@return boolean ok, string|nil err
function Crafting.craft(src, recipe, business)
    local ok, err = meetsSkills(src, recipe)
    if not ok then
        return false, err
    end

    local needed, produced = entries(recipe, 'ingredients'), entries(recipe, 'give')
    if #produced == 0 then
        return false, 'That recipe produces nothing.'
    end

    for _, ingredient in ipairs(needed) do
        if exports.kora_core:getItemCount(src, ingredient.item) < ingredient.amount then
            return false, 'You are missing ingredients.'
        end
    end

    for _, product in ipairs(produced) do
        if not exports.kora_core:canCarry(src, product.item, product.amount) then
            return false, 'You do not have room for that.'
        end
    end

    local capacity, capacityErr = exports.kora_inventory:CanCraftItems(src, needed, produced)
    if not capacity then
        if type(capacityErr) == 'string' and capacityErr:find('ingredient', 1, true) then
            return false, 'You are missing ingredients.'
        end
        return false, 'You do not have room for that.'
    end

    -- Retain the existing ingredient refund when a removal fails.
    local removed = {}
    for _, ingredient in ipairs(needed) do
        local taken = exports.kora_core:removeItem(src, ingredient.item, ingredient.amount)
        if not taken then
            for _, undo in ipairs(removed) do
                exports.kora_core:addItem(src, undo.item, undo.amount, nil, undo.info)
            end
            return false, 'You are missing ingredients.'
        end
        removed[#removed + 1] = ingredient
    end

    local given = {}
    for _, product in ipairs(produced) do
        local added = exports.kora_core:addItem(src, product.item, product.amount, nil, product.info)
        if not added then
            -- CanCraftItems already checked combined capacity, so this should not
            -- happen -- but if it does, the ingredients are already gone. Refund
            -- them rather than silently destroying items the player paid with.
            for _, ingredient in ipairs(removed) do
                exports.kora_core:addItem(src, ingredient.item, ingredient.amount, nil, ingredient.info)
            end
            return false, 'You do not have room for that.'
        end
        given[#given + 1] = ('%dx %s'):format(product.amount, product.item)
    end

    if Config.skills.enabled then
        for _, gain in ipairs(recipe.xpGained or {}) do
            local amount = tonumber(gain.xp) or 0
            if gain.skill and amount > 0 then
                Config.skills.addXp(src, gain.skill, amount)
            end
        end
    end

    if business then
        Logs.record(business, {
            category = 'craft',
            src = src,
            message = ('Crafted %s.'):format(table.concat(given, ', ')),
        })
    end
    return true, ('You made %s.'):format(table.concat(given, ', '))
end

---Accepts `(businessId, moduleIndex, categoryId, recipeId)`. The older
---three-argument form `(businessId, moduleIndex, recipeId)` still crafts at a
---single-anchor bench.
Kora.callback.register('kora_jobcreator:server:craft', function(src, businessId, moduleIndex, categoryId, recipeId)
    if recipeId == nil then
        categoryId, recipeId = nil, categoryId
    end
    if type(recipeId) == 'number' then
        recipeId = tostring(math.floor(recipeId))
    end
    if type(recipeId) ~= 'string' then
        return false, 'Unknown recipe.'
    end

    local business = State.get(businessId)
    if not business then
        return false, 'Unknown business.'
    end

    local module = State.module(business, moduleIndex)
    if not module or module.moduleType ~= 'Crafting' then
        return false, 'Unknown crafting bench.'
    end
    -- Crafting is staff work: `public` never opens a business's benches.
    if not State.worksFor(src, business.job) then
        return false, 'You do not work here.'
    end

    local offeredIds, boundary = Recipes.category(module, categoryId)
    if not offeredIds then
        return false, 'Unknown crafting station.'
    end

    -- The recipe must be one THIS category offers, not merely a recipe that exists.
    local offered = false
    for _, id in ipairs(offeredIds) do
        if id == recipeId then
            offered = true
            break
        end
    end
    if not offered then
        return false, 'That is not made here.'
    end

    local recipe = Crafting.recipe(recipeId, business.id)
    if not recipe then
        return false, 'Unknown recipe.'
    end

    -- Every placed location of the category (or every anchor point of a
    -- single bench) is checked with the same boundary rule every other module
    -- uses, so a station placed in several spots works from any of them.
    if not State.nearModule(src, boundary) then
        return false, 'You are not at the bench.'
    end

    return Crafting.craft(src, recipe, business)
end, { rateLimit = { max = 20, window = 10000 } })

local pendingUses = {}
AddEventHandler('playerDropped', function()
    pendingUses[source] = nil
end)

local function completeUseableProgress(src, binding, module, item)
    if pendingUses[src] then
        return false
    end
    if not module.time or module.time == 0 then
        return true
    end
    if not item or not item.slot then
        return false
    end

    local core = exports.kora_core
    local character = core:getPlayerData(src, { 'citizenid' })
    if not character then
        return false
    end

    local use = {}
    pendingUses[src] = use
    local startedAt = GetGameTimer()
    local called, completed = pcall(Kora.callback.trigger, src, 'kora_jobcreator:client:useableProgress', module.item, {
        time = module.time,
        progressLabel = module.progressLabel,
        animation = module.animation,
    })
    if pendingUses[src] ~= use then
        return false
    end
    pendingUses[src] = nil

    if not called or completed ~= true or GetGameTimer() - startedAt < module.time or binding.module ~= module then
        return false
    end
    if core:getPlayerData(src, { 'citizenid' }) ~= character then
        return false
    end

    local metadata = core:getMetaData(src)
    if type(metadata) ~= 'table' or metadata.isdead or metadata.inlaststand then
        return false
    end
    local current = core:getPlayerData(src, { 'items', item.slot })
    return current ~= nil and current.name == module.item and (current.amount or 0) >= 1
end

local function applyItemStatuses(src, module, item)
    local core = exports.kora_core
    local metadata = core:getMetaData(src)
    if type(metadata) ~= 'table' or metadata.isdead or metadata.inlaststand then
        return false, 'You cannot use that right now.'
    end
    if not item or not item.slot or not core:removeItem(src, module.item, 1, item.slot, 'business useable') then
        return false, 'You do not have that item.'
    end
    local status = module.status
    for _, need in ipairs({ 'hunger', 'thirst', 'stress' }) do
        if status[need] then
            core:incrementMetaData(src, need, status[need], 0, 100)
        end
    end
    if status.health or status.armor then
        TriggerClientEvent('kora_jobcreator:client:useableVitals', src, status.health, status.armor)
    end
    return true, 'Item used.'
end

local function openPackage(src, binding)
    local ok, err = exports.kora_inventory:CraftItem(src, binding.packageId)
    if not ok then
        return false, err or 'You could not carry the contents.'
    end
    return true, 'Package opened.'
end

local function reportUse(src, business, module, ok, message)
    message = message or 'Nothing happened.'
    Kora.bridge.sendNotify(src, { title = Config.notifyTitle, message = message, type = ok and 'success' or 'error' })
    if ok then
        Logs.record(business, { category = 'craft', src = src, message = ('Used %s: %s'):format(module.item, message) })
    end
    return ok
end

---@param business table
---@param module table
---@param binding? table
function Crafting.registerUseable(business, module, binding)
    binding = binding or { business = business, module = module }
    exports.kora_inventory:createUseable(module.item, function(src, item)
        -- Keep one item handler while edits replace its active definition.
        local business, module = binding.business, binding.module
        if not business or not module then
            return false
        end
        if S.isSalesUseable(module) then
            if not completeUseableProgress(src, binding, module, item) then
                return false
            end
            local ok, message
            if module.useType == 'status' then
                ok, message = applyItemStatuses(src, module, item)
            else
                ok, message = openPackage(src, binding)
            end
            return reportUse(src, business, module, ok, message)
        end

        local consume = module.consume
        if consume > 0 and not exports.kora_core:removeItem(src, module.item, consume) then
            return Kora.bridge.sendNotify(
                src,
                { title = Config.notifyTitle, message = 'You do not have that.', type = 'error' }
            )
        end

        local ok, message
        if module.useType == 'recipe' then
            local recipe = Crafting.recipe(module.recipe, business.id)
            if not recipe then
                ok, message = false, 'That recipe no longer exists.'
            else
                ok, message = Crafting.craft(src, recipe, business)
            end
        else
            local rewards = Kora.rewards.generate(module.rewards, { mode = 'weighted', rolls = module.rolls })
            local given = {}
            for _, reward in ipairs(rewards) do
                local name = reward.item or reward.name
                local amount = math.max(math.floor(tonumber(reward.amount) or 1), 1)
                if name and exports.kora_core:addItem(src, name, amount) then
                    given[#given + 1] = ('%dx %s'):format(amount, name)
                end
            end
            ok = #given > 0
            message = ok and ('You got %s.'):format(table.concat(given, ', ')) or 'You could not carry the contents.'
        end

        -- The item is refunded when the outcome failed, so a full inventory or a
        -- broken recipe never silently eats it.
        if not ok and consume > 0 then
            exports.kora_core:addItem(src, module.item, consume)
        end

        reportUse(src, business, module, ok, message)
    end)
end
