-- Business recipes.
-- Recipes are saved in SQL against one business. Only that business's crafters
-- and useable items can reference them. The client supplies ids; the server
-- resolves each id from the owning business's private recipe list.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local State = KoraJobCreator.state
local Functions = KoraJobCreator.functions
local Logs = KoraJobCreator.logs

local Recipes = {}
KoraJobCreator.recipes = Recipes

---@type table<string, table<string, table>> businessId -> recipeId -> recipe
local cache = {}

---@return boolean ok, string|nil err
function Recipes.load()
    local rows, err = Kora.sql.query('SELECT `business`, `id`, `data` FROM `kora_jobcreator_business_recipes`')
    if err then
        return false, err
    end
    cache = {}
    for _, row in ipairs(rows or {}) do
        local ok, decoded = pcall(json.decode, row.data or '')
        local recipe, recipeErr = S.normaliseRecipe(ok and decoded or nil)
        if recipe then
            cache[row.business] = cache[row.business] or {}
            cache[row.business][row.id] = recipe
        else
            Kora.logging.warn('recipes.rejected', 'Skipped a business recipe that failed validation', {
                businessId = tostring(row.business),
                recipeId = tostring(row.id),
                error = tostring(recipeErr),
            })
        end
    end
    return true
end

---Resolves a recipe id from this business's private SQL recipe library.
---@param businessId? string
---@param id any
---@return table|nil recipe, boolean isBusinessRecipe
function Recipes.get(businessId, id)
    if type(id) == 'number' then
        id = tostring(math.floor(id))
    end
    if type(id) ~= 'string' then
        return nil, false
    end
    local own = businessId and cache[businessId] and cache[businessId][id]
    if own then
        return own, true
    end
    return nil, false
end

---@param businessId string
---@return table[] recipes sorted by label, each carrying its `id`
function Recipes.list(businessId)
    local list = {}
    for id, recipe in pairs(cache[businessId] or {}) do
        local entry = Functions.copy(recipe)
        entry.id = id
        list[#list + 1] = entry
    end
    table.sort(list, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return list
end

---Every place in a business that references a recipe id.
---@param business table
---@param id string
---@return string[] usages
function Recipes.usages(business, id)
    local found = {}
    for _, module in ipairs(business.modules or {}) do
        if module.moduleType == 'Crafting' then
            for _, ref in ipairs(module.recipes or {}) do
                if ref == id then
                    found[#found + 1] = module.label
                end
            end
            for _, category in ipairs(module.crafters or {}) do
                for _, ref in ipairs(category.recipes or {}) do
                    if ref == id then
                        found[#found + 1] = ('%s / %s'):format(module.label, category.label)
                    end
                end
            end
        elseif module.moduleType == 'UseableItem' and module.recipe == id then
            found[#found + 1] = ('useable %s'):format(module.item)
        end
    end
    return found
end

local itemsCache
---@param name string
---@return boolean
local function knownItem(name)
    if not itemsCache then
        itemsCache = Functions.sharedItems() or false
    end
    -- Without an item registry to ask, the inventory itself rejects unknown
    -- items at craft time; refusing every recipe here would be worse.
    if not itemsCache then
        return true
    end
    return itemsCache[name] ~= nil
end

---@param recipe table
---@return string|nil err
local function unknownItems(recipe)
    itemsCache = nil
    for _, field in ipairs({ 'ingredients', 'give' }) do
        for _, entry in ipairs(recipe[field]) do
            if not knownItem(entry.item) then
                return ('"%s" is not a registered item.'):format(entry.item)
            end
        end
    end
end

---@param businessId string
---@param outputItem string
---@return string|nil id
local function newId(businessId, outputItem)
    local base = S.slug(outputItem)
    if not base then
        return nil
    end
    base = base:sub(1, 56)
    local id, suffix = base, 2
    local existing = cache[businessId] or {}
    while existing[id] do
        id = ('%s%d'):format(base, suffix)
        suffix = suffix + 1
    end
    return id
end

---@param business table
---@param id? string nil to create
---@param raw any
---@return string|nil id, string|nil err
function Recipes.save(business, id, raw)
    local recipe, err = S.normaliseRecipe(raw)
    if not recipe then
        return nil, err
    end
    local unknown = unknownItems(recipe)
    if unknown then
        return nil, unknown
    end

    if id ~= nil then
        id = type(id) == 'string' and id or nil
        if not id or not (cache[business.id] and cache[business.id][id]) then
            return nil, 'That recipe no longer exists.'
        end
    else
        id = newId(business.id, recipe.give[1].item)
        if not id then
            return nil, 'That produced item cannot be used as a recipe id.'
        end
    end

    local _, writeErr = Kora.sql.execute(
        [[INSERT INTO `kora_jobcreator_business_recipes` (`business`,`id`,`data`) VALUES (?,?,?)
        ON DUPLICATE KEY UPDATE `data` = VALUES(`data`)]],
        { business.id, id, json.encode(recipe) }
    )
    if writeErr then
        return nil, 'Could not save the recipe.'
    end

    cache[business.id] = cache[business.id] or {}
    cache[business.id][id] = recipe
    return id
end

---@param business table
---@param id any
---@return boolean ok, string|nil err
function Recipes.delete(business, id)
    if type(id) ~= 'string' or not (cache[business.id] and cache[business.id][id]) then
        return false, 'That recipe no longer exists.'
    end
    local usages = Recipes.usages(business, id)
    -- A recipe cannot be deleted while a business module references it.
    if #usages > 0 then
        return false, ('That recipe is still used by %s.'):format(table.concat(usages, ', '))
    end
    local _, writeErr = Kora.sql.execute(
        'DELETE FROM `kora_jobcreator_business_recipes` WHERE `business` = ? AND `id` = ?',
        { business.id, id }
    )
    if writeErr then
        return false, 'Could not delete the recipe.'
    end
    cache[business.id][id] = nil
    return true
end

---Deleting a business takes its private recipe library with it.
---@param businessId string
function Recipes.removeBusiness(businessId)
    cache[businessId] = nil
    local _, err =
        Kora.sql.execute('DELETE FROM `kora_jobcreator_business_recipes` WHERE `business` = ?', { businessId })
    if err then
        Kora.logging.warn('recipes.cleanup_failed', 'Could not delete recipes of a deleted business', {
            businessId = businessId,
            error = tostring(err),
        })
    end
end

---Resolves which recipe ids and which boundary a crafter category uses.
---A category id of nil or `default` on a single-anchor bench means the bench
---itself.
---@param module table
---@param categoryId any
---@return string[]|nil recipes, table|nil boundary, table|nil category
function Recipes.category(module, categoryId)
    if module.crafters then
        for _, category in ipairs(module.crafters) do
            if category.id == categoryId then
                -- The server checks each saved entity or zone location directly.
                return category.recipes, { locations = category.locations, distance = module.distance }, category
            end
        end
        return nil
    end
    if categoryId ~= nil and categoryId ~= 'default' then
        return nil
    end
    return module.recipes, module, { id = 'default', label = module.label, recipes = module.recipes }
end

---@param business table
---@param ids string[]
---@return table[] recipes in category order, ready for the client menu
local function present(business, ids)
    local list = {}
    for _, id in ipairs(ids or {}) do
        local recipe = Recipes.get(business.id, id)
        if recipe then
            local entry = Functions.copy(recipe)
            entry.id = id
            entry.output = entry.give and entry.give[1] or nil
            list[#list + 1] = entry
        end
    end
    return list
end

---@param src integer
---@param businessId any
---@return table|nil business, string|nil err
local function adminBusiness(src, businessId)
    if not State.ready then
        return nil, 'Businesses are still loading.'
    end
    if not State.isAdmin(src) then
        return nil, 'You cannot edit businesses.'
    end
    local business = State.get(businessId)
    if not business then
        return nil, 'Unknown business.'
    end
    return business
end

Kora.callback.register('kora_jobcreator:server:recipes', function(src, businessId)
    local business, err = adminBusiness(src, businessId)
    if not business then
        return nil, err
    end
    local list = Recipes.list(business.id)
    for _, recipe in ipairs(list) do
        recipe.usages = Recipes.usages(business, recipe.id)
    end
    return { business = list }
end, { rateLimit = { max = 10, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:saveRecipe', function(src, businessId, id, payload)
    local business, err = adminBusiness(src, businessId)
    if not business then
        return nil, err
    end
    local saved, saveErr = Recipes.save(business, id, payload)
    if not saved then
        return nil, saveErr
    end
    Logs.record(business, {
        category = 'admin',
        src = src,
        message = ('%s recipe "%s".'):format(
            id and 'Updated' or 'Created',
            tostring(payload and payload.label or saved)
        ),
    })
    return saved
end, { rateLimit = { max = 20, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:deleteRecipe', function(src, businessId, id)
    local business, err = adminBusiness(src, businessId)
    if not business then
        return false, err
    end
    local recipe = type(id) == 'string' and Recipes.get(business.id, id) or nil
    local ok, deleteErr = Recipes.delete(business, id)
    if not ok then
        return false, deleteErr
    end
    Logs.record(
        business,
        {
            category = 'admin',
            src = src,
            message = ('Deleted recipe "%s".'):format(recipe and recipe.label or tostring(id)),
        }
    )
    return true
end, { rateLimit = { max = 10, window = 30000 } })

---The recipes one crafter category offers, resolved server-side so a client
---only ever renders what it could actually craft there.
Kora.callback.register('kora_jobcreator:server:benchRecipes', function(src, businessId, moduleIndex, categoryId)
    local business = State.get(businessId)
    if not business then
        return nil, 'Unknown business.'
    end
    local module = State.module(business, moduleIndex)
    if not module or module.moduleType ~= 'Crafting' then
        return nil, 'Unknown crafting station.'
    end
    if not State.worksFor(src, business.job) then
        return nil, 'You do not work here.'
    end
    local ids = Recipes.category(module, categoryId)
    if not ids then
        return nil, 'Unknown crafting station.'
    end
    return present(business, ids)
end, { rateLimit = { max = 20, window = 10000 } })
