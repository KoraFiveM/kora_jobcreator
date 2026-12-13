-- The in-game business builder.
-- Everything an admin builds here goes straight to the database and out to
-- every connected client: there is no file to write, no snippet to paste and no
-- restart. The dialogs collect a module, the server validates and stores it, and
-- the sync that comes back rebuilds the world.
-- World anchors are never typed in. Zones come from kora_lib's in-world zone
-- creator, props from its placement tool, and "use what is already there" from
-- a camera raycast -- so a till sits exactly where the counter is.

KoraJobCreator = KoraJobCreator or {}

local APP_ID = 'kora_jobcreator:management'
local S = KoraJobCreator.schema
local Client = KoraJobCreator.client

local Creator = {}
KoraJobCreator.creator = Creator

local isAdmin = false

local logTones = {
    admin = 'primary',
    sale = 'success',
    stock = 'success',
    payment = 'warning',
    craft = 'primary',
    panic = 'destructive',
}

local function blipCategoryOptions()
    local names = {}
    for name in pairs(Kora.blips.getCategoryIds()) do
        names[#names + 1] = name
    end
    table.sort(names)

    local options = {}
    for _, name in ipairs(names) do
        options[#options + 1] = { value = name, label = name }
    end
    return options
end

local blipSprites = KoraJobCreator.blipSprites or {}

local function blipSpriteCards(state)
    local cards = {}
    local selected = tonumber(state.blipSprite)
    for id, sprite in pairs(blipSprites) do
        cards[#cards + 1] = {
            id = tostring(id),
            label = ('%d · %s'):format(id, sprite.name),
            description = sprite.image and 'FiveM blip sprite' or 'FiveM blip sprite · no reference thumbnail',
            image = sprite.image,
            icon = 'map-pin',
            action = 'blips:select-sprite',
            metadata = { { label = 'Sprite ID', value = id } },
            tone = selected == id and 'success' or nil,
        }
    end
    table.sort(cards, function(a, b)
        return tonumber(a.id) < tonumber(b.id)
    end)
    return cards
end

local blipColors = {
    'White',
    'Red',
    'Green',
    'Blue',
    'White',
    'Yellow',
    'Light Red',
    'Violet',
    'Pink',
    'Light Orange',
    'Light Brown',
    'Light Green',
    'Light Blue',
    'Light Purple',
    'Dark Purple',
    'Cyan',
    'Light Yellow',
    'Orange',
    'Light Blue',
    'Dark Pink',
    'Dark Yellow',
    'Dark Orange',
    'Light Gray',
    'Light Pink',
    'Lemon Green',
    'Forest Green',
    'Electric Blue',
    'Bright Purple',
    'Dark Yellow',
    'Dark Blue',
    'Dark Cyan',
    'Light Brown',
    'Light Blue',
    'Light Yellow',
    'Light Pink',
    'Light Red',
    'Beige',
    'White',
    'Blue',
    'Light Gray',
    'Dark Gray',
    'Pink Red',
    'Blue',
    'Light Green',
    'Light Orange',
    'White',
    'Gold',
    'Orange',
    'Brilliant Rose',
    'Red',
    'Medium Purple',
    'Salmon',
    'Dark Green',
    'Blizzard Blue',
    'Oracle Blue',
    'Silver',
    'Brown',
    'Blue',
    'East Bay',
    'Red',
    'Yellow Orange',
    'Mulberry Pink',
    'Alto Gray',
    'Jelly Bean Blue',
    'Dark Orange',
    'Mamba',
    'Yellow Orange',
    'Blue',
    'Blue',
    'Green',
    'Yellow Orange',
    'Yellow Orange',
    'Transparent Black',
    'Yellow Orange',
    'Blue',
    'Red',
    'Deep Red',
    'Blue',
    'Oracle Blue',
    'Transparent Red',
    'Transparent Blue',
    'Orange',
    'Light Green',
    'Purple',
    'Blue',
    'Transparent Black',
}

local function blipColorOptions()
    local options = {}
    for index, name in ipairs(blipColors) do
        options[#options + 1] = { value = index - 1, label = ('%d · %s'):format(index - 1, name) }
    end
    return options
end

local function awaitBusiness(businessId, previousRev)
    for _ = 1, 40 do
        local business = Client.definitions[businessId]
        if business and (not previousRev or business.rev ~= previousRev) then
            return business
        end
        Wait(50)
    end
    return Client.definitions[businessId]
end

---@param state table
local function loadBusinessSummary(state)
    state.balance, state.balanceError, state.logs, state.logsError = nil, nil, {}, nil
    if not state.businessId or not Client.definitions[state.businessId] then
        return
    end

    local balance, balanceError = Kora.callback.trigger('kora_jobcreator:server:balance', state.businessId)
    if balance ~= nil then
        state.balance = balance
    else
        state.balanceError = balanceError
    end

    local logs, logsError = Kora.callback.trigger('kora_jobcreator:server:logs', state.businessId, 50)
    if type(logs) == 'table' then
        state.logs = logs
    else
        state.logsError = logsError
    end

    state.recipes, state.recipesError = { business = {} }, nil
    if isAdmin then
        local recipes, recipesError = Kora.callback.trigger('kora_jobcreator:server:recipes', state.businessId)
        if type(recipes) == 'table' then
            state.recipes = recipes
        else
            state.recipesError = recipesError
        end
    end
end

---@return table[] businesses
local function manageableBusinesses()
    local businesses = {}
    for _, business in pairs(Client.definitions) do
        if isAdmin or Client.isBoss(business) then
            businesses[#businesses + 1] = business
        end
    end
    table.sort(businesses, function(a, b)
        return a.label < b.label
    end)
    return businesses
end

---@param module table
---@return string
local function anchorLabel(module)
    if module.moduleType == 'Zone' and type(module.zones) == 'table' then
        return ('%d polygon zone(s)'):format(#module.zones)
    end
    local coords = module.coords
    if not module.zoneType and type(coords) == 'table' and coords.x == nil then
        coords = coords[1]
    end
    if not coords then
        return 'No world anchor'
    end
    return ('%.1f, %.1f, %.1f'):format(coords.x or 0.0, coords.y or 0.0, coords.z or 0.0)
end

local function anchorShapeLabel(module)
    if module.zoneType == 'box' and module.size then
        return ('Box target · %.1f × %.1f × %.1f m'):format(module.size.x, module.size.y, module.size.z)
    end
    if module.zoneType == 'poly' then
        return 'Polygon target'
    end
    return module.model and 'Prop target' or 'Target anchor'
end

local appUpdate
local openManagement
local currentState

-- ---------------------------------------------------------------------------
-- Business workspace pages: Sales Items, Stores, Recipes, Crafters.
-- Every edit here uses the same validated module write path: fetch the
-- authorised private copy of the module, change it, and hand the whole module
-- back to `saveModule`, which validates it with the one schema before anything
-- is written. There is no second write path for these pages.
-- ---------------------------------------------------------------------------

---@param exclude? table<string, true>
---@return table[] options
local function itemOptions(exclude)
    local options = {}
    for _, item in ipairs(Kora.shared.all('items')) do
        local name = item.name
        if type(name) == 'string' and not (exclude and exclude[name]) then
            options[#options + 1] = { value = name, label = ('%s (%s)'):format(item.label or name, name) }
        end
    end
    table.sort(options, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return options
end

---@param business table
---@return integer|nil index, table|nil module
local function salesModule(business)
    for index, module in ipairs(business.modules) do
        if module.moduleType == 'SalesItems' then
            return index, module
        end
    end
end

---@param point table
---@return string
local function pointLabel(point)
    local coords = point.coords or point
    local text = ('%.1f, %.1f, %.1f'):format(coords.x or 0.0, coords.y or 0.0, coords.z or 0.0)
    local anchor = point.model or point.zoneType
    return anchor and ('%s · %s'):format(text, anchor) or text
end

---@param points table[]
---@return table[] options
local function locationOptions(points)
    local options = {}
    for index, point in ipairs(points or {}) do
        options[#options + 1] = { value = tostring(index), label = ('#%d · %s'):format(index, pointLabel(point)) }
    end
    return options
end

---Fetches the authorised copy of a module (or starts a new one), applies
---`mutate`, and saves the result through the normal module write path.
---@param business table
---@param index? integer nil to create
---@param mutate fun(module: table|nil): table|nil, string|nil
---@return boolean ok, string|nil err
local function changeModule(business, index, mutate)
    local module
    if index then
        local fetched, err = Kora.callback.trigger('kora_jobcreator:server:module', business.id, index)
        if not fetched then
            return false, err or 'That module no longer exists.'
        end
        module = fetched
    end
    local payload, mutateErr = mutate(module)
    if not payload then
        return false, mutateErr
    end
    local previousRev = business.rev
    local ok, err = Kora.callback.trigger('kora_jobcreator:server:saveModule', business.id, index, payload)
    if not ok then
        return false, err or 'That change was rejected.'
    end
    awaitBusiness(business.id, previousRev)
    return true
end

---@param business table
---@param mutate fun(module: table): table|nil, string|nil
---@return boolean ok, string|nil err
local function changeSales(business, mutate)
    local index = salesModule(business)
    return changeModule(business, index, function(module)
        module = module or { moduleType = 'SalesItems', label = 'Sales items', items = {}, stores = {} }
        module.items, module.stores = module.items or {}, module.stores or {}
        return mutate(module)
    end)
end

---@param list table[]
---@param id string
---@return table|nil entry, integer|nil position
local function findById(list, id)
    for position, entry in ipairs(list or {}) do
        if entry.id == id then
            return entry, position
        end
    end
end

local function nextModuleId(business)
    local used = {}
    for _, module in ipairs(business.modules or {}) do
        if module.id then
            used[module.id] = true
        end
    end
    local index = 1
    while used[('%s_%d'):format(business.job, index)] do
        index = index + 1
    end
    return ('%s_%d'):format(business.job, index)
end

---Aim at a world point and press E. Returns the hit point and the player's heading.
---@return table|nil point
local function pickPoint(model)
    local options = model and { type = 'object', object = model } or {}
    local result = Kora.raycast.getCoords(options)
    if not result or not result.coords then
        return nil
    end

    local coords = result.coords
    return {
        x = coords.x,
        y = coords.y,
        z = coords.z,
        w = coords.w or GetEntityHeading(PlayerPedId()),
    }
end

local function zoneShapeField()
    return {
        id = 'zoneShape',
        label = 'Zone shape (when no prop is used)',
        type = 'select',
        required = true,
        default = 'box',
        options = {
            { value = 'box', label = 'Box zone' },
            { value = 'poly', label = 'Polygon zone' },
        },
    }
end

local function polyCenter(points)
    points = points or {}
    local center = { x = 0.0, y = 0.0, z = 0.0 }
    for _, point in ipairs(points or {}) do
        center.x, center.y, center.z = center.x + point.x, center.y + point.y, center.z + point.z
    end
    if #points == 0 then
        return center
    end
    center.x, center.y, center.z = center.x / #points, center.y / #points, center.z / #points
    return center
end

local function plainPoint(point)
    if not point then
        return nil
    end
    return { x = point.x, y = point.y, z = point.z, w = point.w or point.heading or 0.0 }
end

local function capturedZoneLocation(zone)
    local opts = zone.opts
    if zone.type == 'box' then
        return { zoneType = 'box', coords = plainPoint(opts.coords), size = opts.size, rotation = opts.rotation }
    end
    local points = {}
    for index, point in ipairs(opts.points or {}) do
        points[index] = { x = point.x, y = point.y, z = point.z }
    end
    return { zoneType = 'poly', coords = polyCenter(points), points = points, thickness = opts.thickness }
end

local function applyCapturedAnchor(payload, anchor)
    if anchor.model then
        payload.model = { model = anchor.model, modelType = 'object', existing = anchor.spawn ~= true }
        payload.coords = { anchor.point }
        return payload
    end

    local location = capturedZoneLocation(anchor)
    for key, value in pairs(location) do
        payload[key] = value
    end
    return payload
end

local function capturedAnchorLocation(anchor)
    if anchor.model then
        anchor.point.model = anchor.model
        anchor.point.spawn = anchor.spawn == true
        return anchor.point
    end
    return capturedZoneLocation(anchor)
end

---@return table[] fields
local function recipeCreateFields()
    return {
        {
            id = 'produces',
            label = 'Produces',
            type = 'select',
            required = true,
            searchable = true,
            options = itemOptions(),
        },
    }
end

---@param recipe table
---@param field string
---@param skill string
---@return number|nil
local function recipeSkillValue(recipe, field, skill)
    for _, entry in ipairs(recipe[field] or {}) do
        if entry.skill == skill then
            return tonumber(field == 'levelRequired' and entry.level or entry.xp)
        end
    end
end

---@return table[] options
local function recipeSkillOptions()
    local options = { { value = 'none', label = 'No skill' } }
    if GetResourceState('kora_skills') ~= 'started' then
        return options
    end

    local ok, skills = pcall(function()
        return exports.kora_skills:GetSkillsData()
    end)
    if not ok or type(skills) ~= 'table' then
        return options
    end

    local names = {}
    for id, label in pairs(skills) do
        if type(id) == 'string' and type(label) == 'string' then
            names[#names + 1] = id
        end
    end
    table.sort(names)
    for _, id in ipairs(names) do
        options[#options + 1] = { value = id, label = skills[id] }
    end
    return options
end

local function progressFields(settings, label, time, maxTime)
    local fields = {}
    fields[#fields + 1] = {
        id = 'progressLabel',
        label = 'Progress label',
        type = 'text',
        maxLength = 64,
        default = settings.progressLabel or label,
    }
    fields[#fields + 1] = {
        id = 'time',
        label = 'Progress duration (ms)',
        type = 'number',
        min = 0,
        max = maxTime,
        wholeNumber = true,
        default = time,
    }
    fields[#fields + 1] = {
        id = 'animationType',
        label = 'Animation or emote',
        type = 'select',
        default = settings.animation and settings.animation.type or 'none',
        options = {
            { value = 'none', label = 'None' },
            { value = 'animation', label = 'Animation' },
            { value = 'emote', label = 'Emote' },
        },
    }
    fields[#fields + 1] = {
        id = 'dict',
        label = 'Animation dictionary',
        type = 'text',
        required = true,
        maxLength = 96,
        visibleWhen = { fieldId = 'animationType', equals = 'animation' },
        default = settings.animation and settings.animation.dict or 'mp_arresting',
    }
    fields[#fields + 1] = {
        id = 'clip',
        label = 'Animation clip',
        type = 'text',
        required = true,
        maxLength = 96,
        visibleWhen = { fieldId = 'animationType', equals = 'animation' },
        default = settings.animation and settings.animation.clip or 'a_uncuff',
    }
    fields[#fields + 1] = {
        id = 'flag',
        label = 'Animation flag',
        type = 'number',
        min = 0,
        max = 255,
        wholeNumber = true,
        visibleWhen = { fieldId = 'animationType', equals = 'animation' },
        default = settings.animation and settings.animation.flag or 47,
    }
    fields[#fields + 1] = {
        id = 'emote',
        label = 'Emote string',
        type = 'text',
        required = true,
        maxLength = 96,
        visibleWhen = { fieldId = 'animationType', equals = 'emote' },
        default = settings.animation and settings.animation.name,
    }
    return fields
end

---@param recipe table
---@return table[] fields
local function recipeSettingsFields(recipe)
    recipe = recipe or {}
    local output = recipe.give and recipe.give[1] and recipe.give[1].item
    local time = recipe.time and recipe.time > 0 and recipe.time or 5000
    local fields = progressFields(recipe, ('Crafting %s'):format(Client.itemLabel(output or 'item')), time, 600000)
    local skill = recipe.levelRequired and recipe.levelRequired[1] and recipe.levelRequired[1].skill
        or (recipe.xpGained and recipe.xpGained[1] and recipe.xpGained[1].skill)
        or 'none'
    local skills = recipeSkillOptions()
    local knownSkill = skill == 'none'
    for _, option in ipairs(skills) do
        if option.value == skill then
            knownSkill = true
            break
        end
    end
    if not knownSkill then
        skill = 'none'
    end
    fields[#fields + 1] = { id = 'skill', label = 'Required skill', type = 'select', default = skill, options = skills }
    for _, option in ipairs(skills) do
        if option.value ~= 'none' then
            fields[#fields + 1] = {
                id = 'levelRequired_' .. option.value,
                label = 'Level required',
                type = 'number',
                min = 0,
                max = 100000,
                wholeNumber = true,
                visibleWhen = { fieldId = 'skill', equals = option.value },
                default = recipeSkillValue(recipe, 'levelRequired', option.value) or 0,
            }
            fields[#fields + 1] = {
                id = 'xpGained_' .. option.value,
                label = 'XP gained',
                type = 'number',
                min = 0,
                max = 100000,
                wholeNumber = true,
                visibleWhen = { fieldId = 'skill', equals = option.value },
                default = recipeSkillValue(recipe, 'xpGained', option.value) or 0,
            }
        end
    end
    return fields
end

local function animationPayload(values)
    if values.animationType == 'animation' then
        local dict = S.str(values.dict, 96) or 'mp_arresting'
        local clip = S.str(values.clip, 96) or 'a_uncuff'
        return { type = 'animation', dict = dict, clip = clip, flag = tonumber(values.flag) or 47 }
    elseif values.animationType == 'emote' then
        return { type = 'emote', name = S.str(values.emote, 96) }
    end
end

---@param values table
---@param previous? table keeps fields the form does not edit (skills, animation)
---@return table recipe payload
local function recipePayload(values, previous)
    local recipe = previous and json.decode(json.encode(previous)) or {}
    recipe.id, recipe.usages, recipe.output = nil, nil, nil
    local produced = values.produces or (recipe.give and recipe.give[1] and recipe.give[1].item)
    if not produced then
        return nil
    end
    recipe.label = produced
    recipe.ingredients = recipe.ingredients or {}
    recipe.give = recipe.give or { { item = produced, amount = 1 } }
    if values.time ~= nil then
        recipe.time = math.floor(tonumber(values.time) or 0)
    elseif not previous then
        recipe.time = 5000
    end
    local outputLabel = Client.itemLabel(produced)
    if values.progressLabel ~= nil then
        local label = type(values.progressLabel) == 'string' and values.progressLabel:gsub('^%s+', ''):gsub('%s+$', '')
            or ''
        recipe.progressLabel = label ~= '' and label or ('Crafting %s'):format(outputLabel)
    elseif not previous then
        recipe.progressLabel = ('Crafting %s'):format(outputLabel)
    end
    if values.animationType ~= nil then
        recipe.animation = animationPayload(values)
        recipe.anim = nil
    end
    if values.skill ~= nil then
        recipe.levelRequired, recipe.xpGained = nil, nil
        if values.skill ~= 'none' then
            local level = math.floor(tonumber(values['levelRequired_' .. values.skill]) or 0)
            local xp = math.floor(tonumber(values['xpGained_' .. values.skill]) or 0)
            recipe.levelRequired = { { skill = values.skill, level = level } }
            recipe.xpGained = { { skill = values.skill, xp = xp } }
        end
    end
    return recipe
end

---@param recipe table
---@param query string|nil
---@return table[] cards
local function recipeItemCards(recipe, query)
    local used = {}
    for _, ingredient in ipairs(recipe.ingredients or {}) do
        used[ingredient.item] = true
    end
    local needle = type(query) == 'string' and query:lower():match('^%s*(.-)%s*$') or ''
    local cards = {}
    if needle == '' then
        return cards
    end

    for _, option in ipairs(itemOptions(used)) do
        local value, label = option.value, option.label
        if value:lower():find(needle, 1, true) or label:lower():find(needle, 1, true) then
            local itemLabel, itemImage = Client.itemDetails(value)
            cards[#cards + 1] = {
                id = value,
                label = itemLabel,
                description = value,
                image = itemImage,
                icon = 'package',
                actions = {
                    {
                        id = 'recipes:add-ingredient',
                        label = 'Add ingredient',
                        icon = 'plus',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'amount',
                                label = 'Required amount',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = 1000,
                                wholeNumber = true,
                                default = 1,
                            },
                        },
                    },
                },
            }
            if #cards >= 40 then
                break
            end
        end
    end
    return cards
end

---@param entries table[]|nil
---@return string
local function entrySummary(entries)
    local parts = {}
    for _, entry in ipairs(entries or {}) do
        parts[#parts + 1] = ('%dx %s'):format(entry.amount or 1, Client.itemLabel(entry.item))
    end
    return #parts > 0 and table.concat(parts, ', ') or 'Nothing'
end

---@param state table
---@return table[] options every recipe a category may reference
local function categoryRecipeOptions(state)
    local options = {}
    for _, recipe in ipairs(state.recipes and state.recipes.business or {}) do
        options[#options + 1] = { value = recipe.id, label = recipe.label }
    end
    return options
end

---@param state table
---@param id string
---@return string
local function recipeName(state, id)
    for _, recipe in ipairs(state.recipes and state.recipes.business or {}) do
        if recipe.id == id then
            return recipe.label
        end
    end
    return id
end

local function statusFields(status)
    local fields, summary = {}, {}
    for _, entry in ipairs(S.useableStatuses) do
        local amount = status and status[entry.id] or 0
        fields[#fields + 1] = {
            id = entry.id,
            label = entry.label,
            type = 'number',
            min = -100,
            max = 100,
            wholeNumber = true,
            default = amount,
        }
        if amount ~= 0 then
            summary[#summary + 1] = ('%s %+d'):format(entry.label, amount)
        end
    end
    return fields, table.concat(summary, ', ')
end

local function useableProgressFields(settings, item)
    settings = settings or {}
    local fields =
        progressFields(settings, ('Using %s'):format(Client.itemLabel(item)), settings.time or 2500, S.MAX_USEABLE_TIME)
    fields[2].required = true
    fields[2].description = 'Enter 0 for instant use.'
    return fields
end

local function useableTab(state, business, salesItems, allItems)
    local tab = { id = 'useable-items', label = 'Useable Items', icon = 'package-open' }
    local draft = state.useableDraft
    if draft and draft.businessId == business.id then
        local excluded = { [draft.item] = true }
        local rows = {}
        for _, entry in ipairs(draft.contents) do
            excluded[entry.item] = true
            local label, image = Client.itemDetails(entry.item)
            rows[#rows + 1] = {
                id = entry.item,
                label = label,
                image = image,
                description = ('Quantity %d'):format(entry.amount),
                actions = {
                    {
                        id = 'useables:amount',
                        label = 'Quantity',
                        icon = 'pencil',
                        fields = {
                            {
                                id = 'amount',
                                label = 'Quantity',
                                type = 'number',
                                min = 1,
                                max = 1000,
                                wholeNumber = true,
                                required = true,
                                default = entry.amount,
                            },
                        },
                    },
                    { id = 'useables:remove-content', label = 'Remove', icon = 'trash-2', variant = 'outline' },
                },
            }
        end
        local available = {}
        for _, option in ipairs(allItems) do
            if not excluded[option.value] then
                available[#available + 1] = option
            end
        end
        local actions = {
            {
                id = 'useables:package-save',
                label = 'Save package',
                variant = 'primary',
                icon = 'save',
                disabled = #rows == 0,
                fields = useableProgressFields(draft.progress, draft.item),
            },
            { id = 'useables:back', label = 'Back', icon = 'arrow-left', variant = 'outline' },
        }
        if #available > 0 and #rows < S.MAX_RECIPE_ENTRIES then
            table.insert(
                actions,
                1,
                {
                    id = 'useables:add-content',
                    label = 'Add item',
                    icon = 'plus',
                    fields = {
                        {
                            id = 'item',
                            label = 'Item',
                            type = 'select',
                            required = true,
                            searchable = true,
                            options = available,
                        },
                        {
                            id = 'amount',
                            label = 'Quantity',
                            type = 'number',
                            min = 1,
                            max = 1000,
                            wholeNumber = true,
                            required = true,
                            default = 1,
                        },
                    },
                }
            )
        end
        tab.content = {
            title = Client.itemLabel(draft.item),
            description = 'Using one package gives every item listed below.',
            actions = actions,
            blocks = {
                { type = 'list', id = 'useable-contents', items = rows, empty = 'Add the items this package contains.' },
            },
        }
        return tab
    end

    local configured, ownedElsewhere = {}, {}
    for _, module in ipairs(business.modules) do
        if module.moduleType == 'UseableItem' then
            configured[module.item] = module
        end
    end
    for id, other in pairs(Client.definitions) do
        if id ~= business.id then
            for _, module in ipairs(other.modules) do
                if module.moduleType == 'UseableItem' then
                    ownedElsewhere[module.item] = other.label
                end
            end
        end
    end

    local items = {}
    for _, name in ipairs(salesItems) do
        local module, owner = configured[name], ownedElsewhere[name]
        local fields, changes = statusFields(module and module.status)
        local description = 'Choose what happens when this item is used.'
        local actions = {}
        if owner then
            description = ('Already configured in %s.'):format(owner)
        else
            if module then
                if module.useType == 'status' then
                    description = changes
                elseif module.useType == 'package' then
                    description = entrySummary(module.contents)
                else
                    description = 'Uses a saved recipe or reward pool.'
                end
            end
            for _, field in ipairs(useableProgressFields(module, name)) do
                fields[#fields + 1] = field
            end
            actions = {
                {
                    id = 'useables:status',
                    label = module and module.useType == 'package' and 'Switch to status changes'
                        or 'Set status changes',
                    icon = 'heart-pulse',
                    variant = 'outline',
                    fields = fields,
                },
                {
                    id = 'useables:package',
                    label = module and module.useType == 'status' and 'Switch to package contents'
                        or 'Edit package contents',
                    icon = 'package-open',
                    variant = 'outline',
                },
            }
        end
        if module then
            actions[#actions + 1] = {
                id = 'useables:delete',
                label = 'Remove behavior',
                icon = 'trash-2',
                variant = 'destructive',
                confirm = 'Remove this item’s useable behavior?',
            }
        end
        local label, image = Client.itemDetails(name)
        items[#items + 1] = {
            id = name,
            label = label,
            image = image,
            description = description,
            actions = actions,
        }
    end
    tab.content = {
        title = 'Useable Items',
        description = 'Choose one behavior per Sales Item. Switching behavior replaces the previous settings for its effects or contents.',
        blocks = {
            {
                type = 'list',
                id = 'useable-sales-items',
                layout = 'list',
                searchable = true,
                pageSize = 16,
                searchPlaceholder = 'Search sales items',
                items = items,
                empty = 'Add items to Sales Items first.',
            },
        },
    }
    return tab
end

---@param state table
---@param business table
---@return table[] tabs
local function workspaceTabs(state, business)
    local _, sales = salesModule(business)
    local salesItems = sales and sales.items or {}
    local selling = {}
    for _, name in ipairs(salesItems) do
        selling[name] = true
    end

    -- Business zones -------------------------------------------------------
    local zoneCards = {}
    for index, module in ipairs(business.modules) do
        if module.moduleType == 'Zone' then
            for zoneNumber, zone in ipairs(module.zones or {}) do
                zoneCards[#zoneCards + 1] = {
                    id = ('%d|%d'):format(index, zoneNumber),
                    label = ('Polygon zone %d'):format(zoneNumber),
                    icon = 'pentagon',
                    description = ('%d points · %.1f m vertical thickness'):format(
                        #(zone.points or {}),
                        tonumber(zone.thickness) or 0
                    ),
                    metadata = {
                        { label = 'Center', value = anchorLabel({ moduleType = 'Blip', coords = zone.coords }) },
                    },
                    actions = {
                        {
                            id = 'zones:remove',
                            label = 'Delete zone',
                            icon = 'trash-2',
                            variant = 'destructive',
                            confirm = ('Delete polygon zone %d?'):format(zoneNumber),
                        },
                    },
                }
            end
            break
        end
    end

    -- Sales Items ---------------------------------------------------------
    local salesCards = {}
    for _, name in ipairs(salesItems) do
        local label, image = Client.itemDetails(name)
        salesCards[#salesCards + 1] = {
            id = name,
            label = label,
            description = name,
            image = image,
            icon = 'package',
            actions = { { id = 'sales:remove', label = 'Remove', icon = 'trash-2', variant = 'outline' } },
        }
    end

    -- Stores ----------------------------------------------------------------
    local allItems = itemOptions()
    local storeCards = {}
    for _, store in ipairs(sales and sales.stores or {}) do
        local children = {}
        for _, entry in ipairs(store.items) do
            local label, image = Client.itemDetails(entry.item)
            children[#children + 1] = {
                id = ('%s|%s'):format(store.id, entry.item),
                label = label,
                description = ('$%d each'):format(entry.price),
                image = image,
                icon = 'package',
                actions = {
                    {
                        id = 'stores:price-item',
                        label = 'Price',
                        icon = 'dollar-sign',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'price',
                                label = 'Price per item',
                                type = 'number',
                                required = true,
                                min = 0,
                                max = Config.pos.maxPrice,
                                wholeNumber = true,
                                default = entry.price,
                            },
                        },
                    },
                    { id = 'stores:remove-item', label = 'Remove', icon = 'trash-2', variant = 'outline' },
                },
            }
        end
        local locationsAvailable = #store.locations > 0
        storeCards[#storeCards + 1] = {
            id = store.id,
            label = store.label,
            icon = 'store',
            badge = #store.items,
            description = ('%d item(s) · %d location(s) · paid by %s'):format(
                #store.items,
                #store.locations,
                store.payFrom == 'business' and 'the business' or 'the employee'
            ),
            tone = locationsAvailable and 'neutral' or 'warning',
            metadata = {
                {
                    label = 'Locations',
                    value = locationsAvailable and #store.locations or 'None placed yet',
                    tone = locationsAvailable and 'success' or 'warning',
                },
            },
            children = children,
            actions = {
                {
                    id = 'stores:add-item',
                    label = 'Add item',
                    icon = 'plus',
                    variant = 'primary',
                    fields = {
                        {
                            id = 'item',
                            label = 'Item',
                            type = 'select',
                            required = true,
                            searchable = true,
                            options = allItems,
                        },
                        {
                            id = 'price',
                            label = 'Price per item',
                            type = 'number',
                            required = true,
                            min = 0,
                            max = Config.pos.maxPrice,
                            wholeNumber = true,
                            default = 0,
                        },
                    },
                },
                {
                    id = 'stores:place',
                    label = 'Place store',
                    icon = 'map-pin',
                    closeBeforeAction = true,
                    fields = {
                        {
                            id = 'model',
                            label = 'Prop model (optional)',
                            type = 'text',
                            maxLength = 64,
                            description = 'Enter a model to spawn at the selected location. Leave blank to draw a box target.',
                        },
                    },
                },
                {
                    id = 'stores:remove-location',
                    label = 'Remove location',
                    icon = 'map-pin-off',
                    variant = 'outline',
                    disabled = not locationsAvailable,
                    fields = locationsAvailable and {
                        {
                            id = 'location',
                            label = 'Location',
                            type = 'select',
                            required = true,
                            options = locationOptions(store.locations),
                        },
                    } or nil,
                },
                {
                    id = 'stores:edit',
                    label = 'Settings',
                    icon = 'pencil',
                    variant = 'outline',
                    fields = {
                        {
                            id = 'label',
                            label = 'Name',
                            type = 'text',
                            required = true,
                            maxLength = 64,
                            default = store.label,
                        },
                        {
                            id = 'payFrom',
                            label = 'Who pays',
                            type = 'select',
                            required = true,
                            default = store.payFrom,
                            options = {
                                { value = 'player', label = ('The employee (%s)'):format(Config.stores.account) },
                                { value = 'business', label = 'The business account' },
                            },
                        },
                    },
                },
                {
                    id = 'stores:delete',
                    label = 'Delete',
                    icon = 'trash-2',
                    variant = 'destructive',
                    confirm = ('Delete the %s store and all of its locations?'):format(store.label),
                },
            },
        }
    end

    -- Recipes -----------------------------------------------------------------
    local recipeCards = {}
    for _, recipe in ipairs(state.recipes and state.recipes.business or {}) do
        local output = recipe.give and recipe.give[1]
        local usages = recipe.usages or {}
        recipeCards[#recipeCards + 1] = {
            id = recipe.id,
            label = recipe.label,
            icon = 'chef-hat',
            image = output and Client.itemImage(output.item),
            description = ('Makes %s'):format(entrySummary(recipe.give)),
            metadata = {
                { label = 'Ingredients', value = entrySummary(recipe.ingredients) },
                { label = 'Time', value = ('%.1fs'):format((recipe.time or 0) / 1000) },
                {
                    label = 'Used by',
                    value = #usages > 0 and table.concat(usages, ', ') or 'Nothing yet',
                    tone = #usages > 0 and 'success' or 'neutral',
                },
            },
            actions = {
                { id = 'recipes:open', label = 'Edit recipe', icon = 'pencil', variant = 'outline' },
                {
                    id = 'recipes:delete',
                    label = 'Delete',
                    icon = 'trash-2',
                    variant = 'destructive',
                    disabled = #usages > 0,
                    confirm = ('Delete the %s recipe?'):format(recipe.label),
                },
            },
        }
    end

    -- Crafters ---------------------------------------------------------------
    -- Categories are cards in their own right; the Appshell no longer adds a
    -- parent crafter card above each category.
    local recipeChoices = categoryRecipeOptions(state)
    local crafterCards = {}
    for index, module in ipairs(business.modules) do
        if module.moduleType == 'Crafting' then
            local categories = module.crafters
                or {
                    { id = 'default', label = module.label, recipes = module.recipes, locations = nil },
                }
            for _, category in ipairs(categories) do
                local names = {}
                for _, id in ipairs(category.recipes or {}) do
                    names[#names + 1] = recipeName(state, id)
                end
                local actions = {}
                local placed = module.crafters and #(category.locations or {}) > 0 or false
                if #recipeChoices > 0 then
                    actions[#actions + 1] = {
                        id = 'crafters:recipes',
                        label = 'Recipes',
                        icon = 'list-checks',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'recipes',
                                label = 'Recipes',
                                type = 'multiselect',
                                searchable = true,
                                options = recipeChoices,
                                default = category.recipes or {},
                                required = not module.crafters,
                            },
                        },
                    }
                end
                if module.crafters then
                    actions[#actions + 1] = {
                        id = 'crafters:place',
                        label = 'Place location',
                        icon = 'map-pin',
                        closeBeforeAction = true,
                        fields = {
                            {
                                id = 'model',
                                label = 'Prop model (optional)',
                                type = 'text',
                                maxLength = 64,
                                description = 'Enter a model to spawn at the selected location. Leave blank to draw a zone.',
                            },
                            zoneShapeField(),
                        },
                    }
                    actions[#actions + 1] = {
                        id = 'crafters:remove-location',
                        label = 'Remove location',
                        icon = 'map-pin-off',
                        variant = 'outline',
                        disabled = not placed,
                        fields = placed and {
                            {
                                id = 'location',
                                label = 'Location',
                                type = 'select',
                                required = true,
                                options = locationOptions(category.locations),
                            },
                        } or nil,
                    }
                    actions[#actions + 1] = {
                        id = 'crafters:rename-category',
                        label = 'Rename',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'label',
                                label = 'Name',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = category.label,
                            },
                        },
                    }
                    actions[#actions + 1] = {
                        id = 'crafters:delete-category',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = ('Delete the %s category?'):format(category.label),
                    }
                else
                    actions[#actions + 1] = {
                        id = 'crafters:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = ('Delete the %s bench?'):format(module.label),
                    }
                end
                crafterCards[#crafterCards + 1] = {
                    id = ('%d|%s'):format(index, category.id),
                    label = category.label,
                    icon = 'layers',
                    badge = #(category.recipes or {}),
                    description = #names > 0 and table.concat(names, ', ')
                        or (
                            #recipeChoices == 0 and 'Create a recipe on the Recipes page first.'
                            or 'No recipes assigned yet.'
                        ),
                    metadata = module.crafters and {
                        {
                            label = 'Locations',
                            value = placed and #category.locations or 'None placed yet',
                            tone = placed and 'success' or 'warning',
                        },
                    } or { { label = 'Anchor', value = anchorLabel(module) } },
                    actions = actions,
                }
            end
        end
    end

    -- Blips, tills, closed shops and stashes -------------------------------
    local blipCards, tillCards, closedShopCards, stashCards, bossMenuCards = {}, {}, {}, {}, {}
    local itemChoices = itemOptions()
    for index, module in ipairs(business.modules) do
        if module.moduleType == 'Blip' then
            local sprite = blipSprites[tonumber(module.sprite)]
            blipCards[#blipCards + 1] = {
                id = tostring(index),
                label = module.name or module.label or 'Business blip',
                icon = 'map-pin',
                image = sprite and sprite.image,
                description = ('Sprite %s · colour %s'):format(module.sprite or 1, module.color or 1),
                metadata = {
                    { label = 'Coordinates', value = anchorLabel(module) },
                    { label = 'Map category', value = module.category or 'Business' },
                },
                actions = {
                    {
                        id = 'blips:edit',
                        label = 'Edit',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            { id = 'name', label = 'Map name', type = 'text', maxLength = 64, default = module.name },
                            {
                                id = 'category',
                                label = 'Map category',
                                type = 'select',
                                required = true,
                                options = blipCategoryOptions(),
                                default = module.category or 'Business',
                            },
                            {
                                id = 'sprite',
                                label = 'Sprite ID',
                                type = 'number',
                                required = true,
                                min = 0,
                                max = 965,
                                wholeNumber = true,
                                default = module.sprite or 1,
                            },
                            {
                                id = 'color',
                                label = 'Colour',
                                type = 'select',
                                required = true,
                                searchable = true,
                                options = blipColorOptions(),
                                default = module.color or 1,
                            },
                            {
                                id = 'scale',
                                label = 'Scale',
                                type = 'number',
                                min = 0.1,
                                max = 3,
                                step = 0.1,
                                default = module.scale or 0.7,
                            },
                        },
                    },
                    {
                        id = 'blips:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = 'Delete this blip?',
                    },
                },
            }
        elseif module.moduleType == 'POS' and module.closedShop then
            closedShopCards[#closedShopCards + 1] = {
                id = tostring(index),
                label = module.label,
                icon = 'store',
                description = 'Self-serve while no employees are in the business zone.',
                metadata = {
                    { label = 'Location', value = anchorLabel(module) },
                    { label = 'Withheld from business', value = ('%.0f%%'):format((Config.ClosedShop or 0.05) * 100) },
                },
                actions = {
                    {
                        id = 'closedshop:move',
                        label = 'Move shop',
                        icon = 'move',
                        variant = 'outline',
                        closeBeforeAction = true,
                    },
                    {
                        id = 'closedshop:settings',
                        label = 'Settings',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'label',
                                label = 'Label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = module.label,
                            },
                        },
                    },
                    {
                        id = 'closedshop:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = 'Delete this closed shop?',
                    },
                },
            }
        elseif module.moduleType == 'POS' then
            tillCards[#tillCards + 1] = {
                id = tostring(index),
                label = module.label,
                icon = 'credit-card',
                description = 'Employees charge customers for selected sales items.',
                metadata = {
                    { label = 'Location', value = anchorLabel(module) },
                    { label = 'Employee commission', value = ('%.0f%%'):format(tonumber(module.commission) or 0) },
                },
                actions = {
                    {
                        id = 'tills:settings',
                        label = 'Settings',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'label',
                                label = 'Label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = module.label,
                            },
                            {
                                id = 'commission',
                                label = 'Employee commission (%)',
                                type = 'number',
                                min = 0,
                                max = 100,
                                step = 0.1,
                                default = module.commission or 0,
                            },
                        },
                    },
                    {
                        id = 'tills:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = 'Delete this till?',
                    },
                },
            }
        elseif module.moduleType == 'Stash' then
            stashCards[#stashCards + 1] = {
                id = tostring(index),
                label = module.label,
                icon = 'archive',
                description = anchorShapeLabel(module),
                metadata = {
                    { label = 'Location', value = anchorLabel(module) },
                    {
                        label = 'Interaction range',
                        value = ('%.1f m'):format(module.distance or Config.stash.distance),
                    },
                    { label = 'Slots', value = module.slots },
                    { label = 'Max weight', value = ('%d g'):format(module.weight or 0) },
                },
                actions = {
                    {
                        id = 'stashes:settings',
                        label = 'Settings',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'label',
                                label = 'Label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = module.label,
                            },
                            {
                                id = 'slots',
                                label = 'Slots',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = 500,
                                wholeNumber = true,
                                default = module.slots,
                            },
                            {
                                id = 'weight',
                                label = 'Max weight (grams)',
                                type = 'number',
                                required = true,
                                min = 1000,
                                max = 100000000,
                                wholeNumber = true,
                                default = module.weight,
                            },
                            {
                                id = 'distance',
                                label = 'Interaction range (metres)',
                                type = 'number',
                                required = true,
                                min = 0.5,
                                max = 10,
                                step = 0.1,
                                default = module.distance or Config.stash.distance,
                            },
                        },
                    },
                    {
                        id = 'stashes:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = 'Delete this stash?',
                    },
                },
            }
        elseif module.moduleType == 'BossMenu' then
            bossMenuCards[#bossMenuCards + 1] = {
                id = tostring(index),
                label = module.label or 'Boss Menu',
                icon = 'briefcase',
                description = ('Bosses can open the business management menu · %s'):format(anchorShapeLabel(module)),
                metadata = {
                    { label = 'Location', value = anchorLabel(module) },
                    { label = 'Interaction range', value = ('%.1f m'):format(module.distance or 2.0) },
                },
                actions = {
                    {
                        id = 'bossmenu:move',
                        label = 'Move',
                        icon = 'move',
                        variant = 'outline',
                        closeBeforeAction = true,
                        fields = { zoneShapeField() },
                    },
                    {
                        id = 'bossmenu:settings',
                        label = 'Settings',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'label',
                                label = 'Label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = module.label,
                            },
                            {
                                id = 'distance',
                                label = 'Interaction range (metres)',
                                type = 'number',
                                required = true,
                                min = 0.5,
                                max = 20,
                                step = 0.1,
                                default = module.distance or 2.0,
                            },
                        },
                    },
                    {
                        id = 'bossmenu:delete',
                        label = 'Delete',
                        icon = 'trash-2',
                        variant = 'destructive',
                        confirm = 'Delete this boss menu?',
                    },
                },
            }
        end
    end

    local selectedRecipe
    if state.recipeId then
        for _, recipe in ipairs(state.recipes and state.recipes.business or {}) do
            if recipe.id == state.recipeId then
                selectedRecipe = recipe
                break
            end
        end
    end
    local recipeContent = {
        title = 'Business recipes',
        description = state.recipesError
            or 'Recipes saved for this business only. Assign them to crafter categories or useable items.',
        actions = {
            {
                id = 'recipes:create',
                label = 'Create recipe',
                icon = 'plus',
                variant = 'primary',
                fields = recipeCreateFields(),
            },
        },
        blocks = {
            {
                type = 'list',
                id = 'business-recipes',
                layout = 'cards',
                cardStyle = 'compact',
                searchable = true,
                pageSize = 12,
                searchPlaceholder = 'Search recipes…',
                items = recipeCards,
                empty = 'No business recipes yet.',
            },
        },
    }
    if selectedRecipe then
        local output = selectedRecipe.give and selectedRecipe.give[1]
        local outputLabel, outputImage
        if output then
            outputLabel, outputImage = Client.itemDetails(output.item)
        end
        local ingredients = {}
        for _, entry in ipairs(selectedRecipe.ingredients or {}) do
            local label, image = Client.itemDetails(entry.item)
            ingredients[#ingredients + 1] = {
                id = entry.item,
                label = label,
                description = entry.item,
                image = image,
                icon = 'package',
                metadata = { { label = 'Required amount', value = ('%dx'):format(entry.amount or 1) } },
                actions = {
                    {
                        id = 'recipes:update-ingredient',
                        label = 'Change amount',
                        icon = 'pencil',
                        variant = 'outline',
                        fields = {
                            {
                                id = 'amount',
                                label = 'Required amount',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = 1000,
                                wholeNumber = true,
                                default = entry.amount or 1,
                            },
                        },
                    },
                    { id = 'recipes:remove-ingredient', label = 'Remove', icon = 'trash-2', variant = 'outline' },
                },
            }
        end
        local results = recipeItemCards(selectedRecipe, state.recipeQuery)
        local blocks = {
            {
                type = 'list',
                id = 'recipe-output',
                title = 'Produces',
                layout = 'cards',
                cardStyle = 'compact',
                items = output
                        and {
                            {
                                id = output.item,
                                label = outputLabel,
                                description = output.item,
                                image = outputImage,
                                metadata = { { label = 'Amount made', value = ('%dx'):format(output.amount or 1) } },
                            },
                        }
                    or {},
                empty = 'No produced item is configured.',
            },
            {
                type = 'form',
                id = 'recipe-output-amount',
                title = 'Output amount',
                fields = {
                    {
                        id = 'amount',
                        label = 'Items produced',
                        type = 'number',
                        required = true,
                        min = 1,
                        max = 1000,
                        wholeNumber = true,
                        default = output and output.amount or 1,
                    },
                },
                action = { id = 'recipes:update-output', label = 'Save amount' },
            },
            {
                type = 'form',
                id = 'recipe-settings',
                title = 'Recipe settings',
                fields = recipeSettingsFields(selectedRecipe),
                action = { id = 'recipes:settings', label = 'Save settings' },
            },
            {
                type = 'form',
                id = 'recipe-ingredient-search',
                title = 'Find ingredients',
                fields = {
                    {
                        id = 'query',
                        label = 'Search items',
                        type = 'text',
                        required = true,
                        maxLength = 64,
                        default = state.recipeQuery or '',
                        placeholder = 'Start typing an item name…',
                    },
                },
                action = { id = 'recipes:search-ingredients', label = 'Search' },
            },
        }
        if state.recipeQuery then
            blocks[#blocks + 1] = {
                type = 'list',
                id = 'recipe-search-results',
                title = 'Matching items',
                layout = 'cards',
                cardStyle = 'compact',
                searchable = true,
                pageSize = 12,
                items = results,
                empty = 'No matching items.',
            }
        end
        blocks[#blocks + 1] = {
            type = 'list',
            id = 'recipe-ingredients',
            title = ('Ingredients · %d'):format(#ingredients),
            layout = 'cards',
            cardStyle = 'compact',
            searchable = true,
            pageSize = 16,
            searchPlaceholder = 'Search ingredients…',
            items = ingredients,
            empty = 'No ingredients yet. Search above and add the items this recipe consumes.',
        }
        recipeContent = {
            title = selectedRecipe.label,
            description = 'Choose the produced item, then search and add as many ingredients as this recipe needs.',
            actions = {
                { id = 'recipes:back', label = 'Back to recipes', icon = 'arrow-left', variant = 'outline' },
            },
            blocks = blocks,
        }
    end

    return {
        {
            id = 'zones',
            label = 'Zones',
            badge = #zoneCards,
            content = {
                title = 'Business zones',
                description = 'Add multiple polygon zones. These define where staff are present and which business fixtures are built.',
                actions = {
                    {
                        id = 'zones:add',
                        label = 'Add polygon zone',
                        icon = 'plus',
                        variant = 'primary',
                        closeBeforeAction = true,
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-zones',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 16,
                        items = zoneCards,
                        empty = 'No business zones yet. Add a polygon to define the business area.',
                    },
                },
            },
        },
        {
            id = 'tills',
            label = 'Tills',
            badge = #tillCards,
            content = {
                title = 'Tills and closed shops',
                description = 'Staffed tills take itemized payments from the Sales Items list. A closed shop is a customer shelf staff restock, usable while nobody is working.',
                actions = {
                    {
                        id = 'tills:create',
                        label = 'Place a till',
                        icon = 'plus',
                        variant = 'primary',
                        closeBeforeAction = true,
                        fields = {
                            {
                                id = 'prop',
                                label = 'Till prop',
                                type = 'select',
                                required = true,
                                default = 'none',
                                options = {
                                    { value = 'none', label = 'No prop (box target)' },
                                    { value = 'prop_till_01', label = 'prop_till_01' },
                                    { value = 'prop_till_02', label = 'prop_till_02' },
                                    { value = 'prop_till_03', label = 'prop_till_03' },
                                    { value = 'custom', label = 'Custom prop' },
                                },
                            },
                            {
                                id = 'customProp',
                                label = 'Custom prop model',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                visibleWhen = { fieldId = 'prop', equals = 'custom' },
                            },
                            {
                                id = 'commission',
                                label = 'Employee commission (%)',
                                type = 'number',
                                min = 0,
                                max = 100,
                                step = 0.1,
                                default = 0,
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-tills',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 12,
                        searchPlaceholder = 'Search tills…',
                        items = tillCards,
                        empty = 'No tills yet.',
                    },
                },
            },
        },
        {
            id = 'closed-shop',
            label = 'Closed Shop',
            badge = #closedShopCards,
            content = {
                title = 'Closed shops',
                description = ('Employees can restock these. Customers can pay with cash or card while no employees are in the business zone. Withheld from the business: %.0f%%.'):format(
                    (Config.ClosedShop or 0.05) * 100
                ),
                actions = {
                    {
                        id = 'closedshop:create',
                        label = 'Place closed shop',
                        icon = 'plus',
                        variant = 'primary',
                        closeBeforeAction = true,
                        fields = {
                            {
                                id = 'model',
                                label = 'Shop prop model',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                placeholder = 'prop_shop_counter',
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'closed-shop-list',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 12,
                        items = closedShopCards,
                        empty = 'No closed shops yet.',
                    },
                },
            },
        },
        {
            id = 'blips',
            label = 'Blips',
            badge = #blipCards,
            content = {
                title = 'Business blips',
                description = state.blipSprite
                        and ('Selected sprite %d · %s. Pick its map name and colour, then place it.'):format(
                            state.blipSprite,
                            blipSprites[state.blipSprite].name
                        )
                    or 'Add multiple map blips. Browse the official FiveM sprite images below, then choose a sprite to place. Colour options show their FiveM numbers. https://docs.fivem.net/docs/game-references/blips/',
                actions = state.blipSprite
                        and {
                            {
                                id = 'blips:place-selected',
                                label = ('Place sprite %d'):format(state.blipSprite),
                                icon = 'map-pin',
                                variant = 'primary',
                                closeBeforeAction = true,
                                fields = {
                                    { id = 'name', label = 'Map name', type = 'text', maxLength = 64 },
                                    {
                                        id = 'category',
                                        label = 'Map category',
                                        type = 'select',
                                        required = true,
                                        default = 'Business',
                                        options = blipCategoryOptions(),
                                    },
                                    {
                                        id = 'color',
                                        label = 'Colour',
                                        type = 'select',
                                        required = true,
                                        searchable = true,
                                        options = blipColorOptions(),
                                        default = 1,
                                    },
                                    {
                                        id = 'scale',
                                        label = 'Scale',
                                        type = 'number',
                                        min = 0.1,
                                        max = 3,
                                        step = 0.1,
                                        default = 0.7,
                                    },
                                },
                            },
                            {
                                id = 'blips:clear-sprite',
                                label = 'Clear selected sprite',
                                icon = 'x',
                                variant = 'outline',
                            },
                        }
                    or {},
                blocks = {
                    {
                        type = 'list',
                        id = 'business-blips',
                        title = 'Placed blips',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 16,
                        items = blipCards,
                        empty = 'No blips yet.',
                    },
                    {
                        type = 'list',
                        id = 'blip-sprite-catalog',
                        title = 'FiveM sprite images',
                        layout = 'cards',
                        cardStyle = 'compact',
                        columns = 4,
                        imageFit = 'contain',
                        searchable = true,
                        pageSize = 25,
                        searchPlaceholder = 'Search sprite name or number…',
                        items = blipSpriteCards(state),
                        empty = 'No sprites match that search.',
                    },
                },
            },
        },
        {
            id = 'stashes',
            label = 'Stashes',
            badge = #stashCards,
            content = {
                title = 'Stashes',
                description = 'Set a short interaction range so players must be close to the stash anchor. Changing these settings does not move the stash or change its contents.',
                actions = {
                    {
                        id = 'stashes:create',
                        label = 'Place a stash',
                        icon = 'plus',
                        variant = 'primary',
                        closeBeforeAction = true,
                        fields = {
                            {
                                id = 'label',
                                label = 'Stash label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = 'Stash',
                            },
                            {
                                id = 'slots',
                                label = 'Slots',
                                type = 'number',
                                min = 1,
                                max = 500,
                                wholeNumber = true,
                                default = Config.stash.slots,
                            },
                            {
                                id = 'weight',
                                label = 'Max weight (grams)',
                                type = 'number',
                                min = 1000,
                                max = 100000000,
                                wholeNumber = true,
                                default = Config.stash.weight,
                            },
                            {
                                id = 'distance',
                                label = 'Interaction range (metres)',
                                type = 'number',
                                required = true,
                                min = 0.5,
                                max = 10,
                                step = 0.1,
                                default = Config.stash.distance,
                            },
                            {
                                id = 'hasProp',
                                label = 'Spawn a prop?',
                                type = 'checkbox',
                                description = 'Leave unchecked to create a box-zone target.',
                            },
                            {
                                id = 'model',
                                label = 'Prop model',
                                type = 'text',
                                maxLength = 64,
                                visibleWhen = { fieldId = 'hasProp', equals = true },
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-stashes',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 12,
                        searchPlaceholder = 'Search stashes…',
                        items = stashCards,
                        empty = 'No stashes yet.',
                    },
                },
            },
        },
        {
            id = 'boss-menu',
            label = 'Boss Menu',
            badge = #bossMenuCards,
            content = {
                title = 'Boss menu',
                description = 'Place a boss-only target that opens this business’s boss menu. Box targets keep the exact dimensions captured by the zone creator.',
                actions = {
                    {
                        id = 'bossmenu:create',
                        label = 'Place boss menu',
                        icon = 'plus',
                        variant = 'primary',
                        closeBeforeAction = true,
                        fields = {
                            {
                                id = 'label',
                                label = 'Label',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                default = 'Boss Menu',
                            },
                            {
                                id = 'model',
                                label = 'Prop model (optional)',
                                type = 'text',
                                maxLength = 64,
                                description = 'Enter a model to spawn at the location. Leave blank to draw a target zone.',
                            },
                            zoneShapeField(),
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-boss-menus',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 12,
                        items = bossMenuCards,
                        empty = 'No boss menu locations yet.',
                    },
                },
            },
        },
        {
            id = 'sales',
            label = 'Sales Items',
            badge = #salesItems,
            content = {
                title = 'Sales items',
                description = 'Items staff may sell through itemized payments, and what a closed shop accepts when restocked. Applies to every till.',
                actions = {
                    {
                        id = 'sales:add',
                        label = 'Add an item',
                        icon = 'plus',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'item',
                                label = 'Search and select an item',
                                type = 'select',
                                required = true,
                                searchable = true,
                                options = itemOptions(selling),
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'sales-items',
                        layout = 'cards',
                        cardStyle = 'compact',
                        searchable = true,
                        pageSize = 24,
                        searchPlaceholder = 'Search sales items…',
                        items = salesCards,
                        empty = 'No sales items yet. Itemized payments need at least one.',
                    },
                },
            },
        },
        useableTab(state, business, salesItems, allItems),
        {
            id = 'stores',
            label = 'Stores',
            badge = #storeCards,
            content = {
                title = 'Employee stores',
                description = 'Priced ingredient pickups with unlimited supply. Create a store, add items, then place one or more pickup locations.',
                actions = {
                    {
                        id = 'stores:create',
                        label = 'Create store',
                        icon = 'plus',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'label',
                                label = 'Store name',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                placeholder = 'Produce, Meat, Bar supplies…',
                            },
                            {
                                id = 'payFrom',
                                label = 'Who pays',
                                type = 'select',
                                required = true,
                                default = 'player',
                                options = {
                                    { value = 'player', label = ('The employee (%s)'):format(Config.stores.account) },
                                    { value = 'business', label = 'The business account' },
                                },
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-stores',
                        layout = 'list',
                        searchable = true,
                        pageSize = 10,
                        searchPlaceholder = 'Search stores…',
                        items = storeCards,
                        empty = 'No stores yet.',
                    },
                },
            },
        },
        {
            id = 'recipes',
            label = 'Recipes',
            badge = #recipeCards,
            content = recipeContent,
        },
        {
            id = 'crafters',
            label = 'Crafters',
            badge = #crafterCards,
            content = {
                title = 'Crafters',
                description = 'Each category owns its recipe list and one or more locations. Categories are listed directly here.',
                actions = {
                    {
                        id = 'crafters:create',
                        label = 'Create category',
                        icon = 'plus',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'label',
                                label = 'Category name',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                placeholder = 'Drinks, Prep, Grill…',
                            },
                        },
                    },
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'business-crafters',
                        layout = 'list',
                        searchable = true,
                        pageSize = 16,
                        searchPlaceholder = 'Search categories…',
                        items = crafterCards,
                        empty = 'No crafter categories yet.',
                    },
                },
            },
        },
    }
end

---@param state table
---@param ok boolean
---@param err? string
---@param message string
---@return table result
local function workspaceResult(state, ok, err, message)
    if not ok then
        return { notice = { tone = 'destructive', message = err or 'That change was rejected.' } }
    end
    loadBusinessSummary(state)
    return { update = appUpdate(state), notice = { tone = 'success', message = message } }
end

---Places a world point after the console has closed, saves it, then reopens
---the console on the page the admin came from.
---@param state table
---@param business table
---@param tabId string
---@param apply fun(point: table): boolean, string|nil
local function placeAndResume(state, business, tabId, apply, model)
    CreateThread(function()
        local point = pickPoint(model)
        if point then
            local ok, err = apply(point)
            Client.notify(
                ok and 'Location saved. It is live now.' or (err or 'That location was rejected.'),
                ok and 'success' or 'error'
            )
        end
        state.businessId = business.id
        loadBusinessSummary(state)
        openManagement(state, tabId)
    end)
end

---Captures either a spawned model placement point or an editable Kora box/poly zone.
---@param state table
---@param business table
---@param tabId string
---@param model? string
---@param zoneType? string
---@param apply fun(anchor: table): boolean, string|nil
local function placeAnchorAndResume(state, business, tabId, model, zoneType, apply)
    CreateThread(function()
        local anchor
        if model then
            local point = pickPoint(model)
            if point then
                anchor = { model = model, point = point, spawn = true }
            end
        else
            local ok, result = pcall(function()
                return Kora.zones.startCreator(zoneType or 'box')
            end)
            if not ok then
                Client.notify(('Could not start the zone creator: %s'):format(tostring(result)), 'error')
            elseif result then
                anchor = result
            end
        end
        if anchor then
            local ok, err = apply(anchor)
            Client.notify(
                ok and 'Location saved. It is live now.' or (err or 'That location was rejected.'),
                ok and 'success' or 'error'
            )
        end
        state.businessId = business.id
        loadBusinessSummary(state)
        openManagement(state, tabId)
    end)
end

local function saveUseable(state, business, item, behavior, message, values)
    if behavior then
        behavior.time = values.time
        behavior.progressLabel = values.progressLabel
        behavior.animation = animationPayload(values)
    end
    local ok, err = Kora.callback.trigger('kora_jobcreator:server:saveUseable', business.id, item, behavior)
    if ok then
        awaitBusiness(business.id, business.rev)
        state.useableDraft = nil
    end
    return workspaceResult(state, ok, err, message)
end

local function useableAction(state, business, action, item, values)
    if action == 'useables:status' then
        return saveUseable(
            state,
            business,
            item,
            { useType = 'status', status = values },
            'Status changes saved.',
            values
        )
    elseif action == 'useables:delete' then
        return saveUseable(state, business, item, false, 'Useable behavior removed.')
    end

    local draft = state.useableDraft
    if action == 'useables:back' then
        state.useableDraft = nil
    elseif action == 'useables:package' then
        if not S.sellsItem(business, item) then
            return workspaceResult(state, false, 'Choose a Sales Item.')
        end
        local contents, progress = {}, nil
        for _, module in ipairs(business.modules) do
            if module.moduleType == 'UseableItem' and module.item == item then
                progress = module
                for _, entry in ipairs(module.contents or {}) do
                    contents[#contents + 1] = { item = entry.item, amount = entry.amount }
                end
                break
            end
        end
        state.useableDraft = { businessId = business.id, item = item, contents = contents, progress = progress }
    else
        if not draft or draft.businessId ~= business.id then
            return workspaceResult(state, false, 'Open an item’s package editor first.')
        end
        if action == 'useables:package-save' then
            return saveUseable(
                state,
                business,
                draft.item,
                { useType = 'package', contents = draft.contents },
                'Package saved.',
                values
            )
        end
        local position
        for index, entry in ipairs(draft.contents) do
            if entry.item == (values.item or item) then
                position = index
                break
            end
        end
        if action == 'useables:remove-content' then
            if position then
                table.remove(draft.contents, position)
            end
        else
            local amount = math.tointeger(tonumber(values.amount) or 0)
            if not amount or amount < 1 or amount > 1000 then
                return workspaceResult(state, false, 'Enter a whole quantity from 1 to 1000.')
            end
            if action == 'useables:amount' and position then
                draft.contents[position].amount = amount
            elseif action == 'useables:add-content' then
                local name = S.itemName(values.item)
                if not name or name == draft.item or position or #draft.contents >= S.MAX_RECIPE_ENTRIES then
                    return workspaceResult(state, false, 'Choose another item to add to this package.')
                end
                draft.contents[#draft.contents + 1] = { item = name, amount = amount }
            end
        end
    end
    return { update = appUpdate(state), navigate = { viewId = 'useable-items', replace = true } }
end

---@param state table
---@param business table
---@param actionId string
---@param itemId? string
---@param values table
---@return table|nil result, boolean handled
local function workspaceAction(state, business, actionId, itemId, values)
    -- World placement closes the console first, so by the time a location is
    -- saved the replicated definition may have moved on. Always edit the
    -- latest one.
    local function current()
        return Client.definitions[business.id] or business
    end
    local function modelValue()
        local model = type(values.model) == 'string' and values.model:gsub('^%s+', ''):gsub('%s+$', '') or ''
        return model ~= '' and model or nil
    end

    if actionId == 'zones:add' then
        placeAnchorAndResume(state, business, 'zones', nil, 'poly', function(anchor)
            if not anchor or anchor.type ~= 'poly' then
                return false, 'Choose a polygon zone.'
            end
            local location = capturedZoneLocation(anchor)
            local latest = current()
            for index, module in ipairs(latest.modules) do
                if module.moduleType == 'Zone' then
                    return changeModule(latest, index, function(payload)
                        payload.zones = payload.zones or {}
                        payload.zones[#payload.zones + 1] = location
                        return payload
                    end)
                end
            end
            return changeModule(latest, nil, function()
                return { moduleType = 'Zone', label = latest.label, controlDuty = true, zones = { location } }
            end)
        end)
        return nil, true
    elseif actionId == 'zones:remove' then
        local index, zoneNumber = tostring(itemId or ''):match('^(%d+)|(%d+)$')
        index, zoneNumber = tonumber(index), tonumber(zoneNumber)
        local latest = current()
        local module = index and latest.modules[index]
        if
            not module
            or module.moduleType ~= 'Zone'
            or type(module.zones) ~= 'table'
            or not module.zones[zoneNumber]
        then
            return { notice = { tone = 'destructive', message = 'That polygon zone no longer exists.' } }, true
        end
        if #module.zones == 1 then
            local previousRev = latest.rev
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
            if ok then
                awaitBusiness(business.id, previousRev)
            end
            return workspaceResult(state, ok == true, err, 'Last zone and its module deleted.'), true
        end
        local ok, err = changeModule(latest, index, function(payload)
            table.remove(payload.zones, zoneNumber)
            return payload
        end)
        return workspaceResult(state, ok, err, 'Polygon zone deleted.'), true
    end

    -- Sales Items
    if actionId == 'sales:add' then
        local ok, err = changeSales(business, function(module)
            local name = type(values.item) == 'string' and values.item or nil
            if not name then
                return nil, 'Select an item to add.'
            end
            for _, existing in ipairs(module.items) do
                if existing == name then
                    return nil, 'That item is already listed.'
                end
            end
            module.items[#module.items + 1] = name
            return module
        end)
        return workspaceResult(state, ok, err, 'Sales items updated.'), true
    elseif actionId == 'sales:remove' then
        local ok, err = changeSales(business, function(module)
            for position, name in ipairs(module.items) do
                if name == itemId then
                    table.remove(module.items, position)
                    break
                end
            end
            return module
        end)
        return workspaceResult(state, ok, err, 'Removed from sales items.'), true
    end

    if actionId:sub(1, 9) == 'useables:' then
        return useableAction(state, current(), actionId, itemId, values), true
    end

    -- Stores
    if actionId:sub(1, 7) == 'stores:' then
        local storeId, itemName = tostring(itemId or ''):match('^([^|]+)|?(.*)$')
        local function withStore(mutate)
            return changeSales(current(), function(module)
                local store, position = findById(module.stores, storeId)
                if not store then
                    return nil, 'That store no longer exists.'
                end
                return mutate(module, store, position)
            end)
        end

        if actionId == 'stores:create' then
            local ok, err = changeSales(business, function(module)
                module.stores[#module.stores + 1] =
                    { label = values.label, payFrom = values.payFrom, items = {}, locations = {} }
                return module
            end)
            return workspaceResult(state, ok, err, 'Store created. Add items, then place it.'), true
        elseif actionId == 'stores:add-item' then
            local ok, err = withStore(function(module, store)
                for _, entry in ipairs(store.items) do
                    if entry.item == values.item then
                        entry.price = values.price
                        return module
                    end
                end
                store.items[#store.items + 1] = { item = values.item, price = values.price }
                return module
            end)
            return workspaceResult(state, ok, err, 'Store item saved.'), true
        elseif actionId == 'stores:price-item' or actionId == 'stores:remove-item' then
            local ok, err = withStore(function(module, store)
                for position, entry in ipairs(store.items) do
                    if entry.item == itemName then
                        if actionId == 'stores:remove-item' then
                            table.remove(store.items, position)
                        else
                            entry.price = values.price
                        end
                        return module
                    end
                end
                return nil, 'That item is no longer in this store.'
            end)
            return workspaceResult(
                state,
                ok,
                err,
                actionId == 'stores:remove-item' and 'Store item removed.' or 'Price updated.'
            ),
                true
        elseif actionId == 'stores:edit' then
            local ok, err = withStore(function(module, store)
                store.label, store.payFrom = values.label, values.payFrom
                return module
            end)
            return workspaceResult(state, ok, err, 'Store updated.'), true
        elseif actionId == 'stores:remove-location' then
            local ok, err = withStore(function(module, store)
                local position = math.floor(tonumber(values.location) or 0)
                if not store.locations[position] then
                    return nil, 'That location no longer exists.'
                end
                table.remove(store.locations, position)
                return module
            end)
            return workspaceResult(state, ok, err, 'Location removed.'), true
        elseif actionId == 'stores:delete' then
            local ok, err = withStore(function(module, _, position)
                table.remove(module.stores, position)
                return module
            end)
            return workspaceResult(state, ok, err, 'Store deleted.'), true
        elseif actionId == 'stores:place' then
            placeAnchorAndResume(state, business, 'stores', modelValue(), values.zoneShape, function(anchor)
                return withStore(function(module, store)
                    store.locations[#store.locations + 1] = capturedAnchorLocation(anchor)
                    return module
                end)
            end)
            return nil, true
        end
    end

    -- Till and stash settings
    if
        actionId == 'tills:settings'
        or actionId == 'stashes:settings'
        or actionId == 'closedshop:settings'
        or actionId == 'bossmenu:settings'
    then
        local wanted = actionId == 'stashes:settings' and 'Stash'
            or (actionId == 'bossmenu:settings' and 'BossMenu' or 'POS')
        local ok, err = changeModule(current(), tonumber(itemId), function(module)
            if not module or module.moduleType ~= wanted then
                return nil, 'That module no longer exists.'
            end
            module.label = values.label
            if actionId == 'tills:settings' then
                module.commission = tonumber(values.commission) or 0
            elseif actionId == 'closedshop:settings' then
                -- Preserve older saved preferences; customer checkout always
                -- offers both Cash and Card regardless of this legacy value.
                module.currency = values.currency or module.currency
            elseif actionId == 'bossmenu:settings' then
                module.distance = tonumber(values.distance) or module.distance
            else
                module.slots, module.weight = values.slots, values.weight
                module.distance = tonumber(values.distance) or module.distance
            end
            return module
        end)
        return workspaceResult(state, ok, err, 'Settings saved.'), true
    elseif actionId == 'bossmenu:move' then
        local index = math.floor(tonumber(itemId) or 0)
        local module = current().modules[index]
        if not module or module.moduleType ~= 'BossMenu' then
            return { notice = { tone = 'destructive', message = 'That boss menu no longer exists.' } }, true
        end
        local model = type(module.model) == 'table' and module.model.model or nil
        local zoneType = values.zoneShape or module.zoneType or 'box'
        placeAnchorAndResume(state, business, 'boss-menu', model, zoneType, function(anchor)
            return changeModule(current(), index, function(latest)
                if not latest or latest.moduleType ~= 'BossMenu' then
                    return nil, 'That boss menu no longer exists.'
                end
                latest.model = nil
                latest.zoneType, latest.size, latest.rotation, latest.points = nil, nil, nil, nil
                latest.thickness, latest.radius, latest.coords = nil, nil, nil
                return applyCapturedAnchor(latest, anchor)
            end)
        end)
        return nil, true
    elseif actionId == 'closedshop:move' then
        local index = math.floor(tonumber(itemId) or 0)
        local module = current().modules[index]
        local model = module and module.moduleType == 'POS' and module.closedShop and module.model
        if type(model) ~= 'table' or type(model.model) ~= 'string' then
            return { notice = { tone = 'destructive', message = 'That closed shop no longer has a movable prop.' } },
                true
        end
        placeAndResume(state, business, 'closed-shop', function(point)
            return changeModule(current(), index, function(latest)
                if not latest or latest.moduleType ~= 'POS' or not latest.closedShop then
                    return nil, 'That closed shop no longer exists.'
                end
                latest.coords = { point }
                return latest
            end)
        end, model.model)
        return nil, true
    elseif
        actionId == 'tills:create'
        or actionId == 'stashes:create'
        or actionId == 'closedshop:create'
        or actionId == 'bossmenu:create'
    then
        local kind = actionId == 'tills:create' and 'POS'
            or (actionId == 'stashes:create' and 'Stash' or (actionId == 'bossmenu:create' and 'BossMenu' or 'POS'))
        local model = actionId == 'bossmenu:create' and modelValue()
            or (values.prop and values.prop ~= 'none' and values.prop or nil)
        if actionId == 'tills:create' and values.prop == 'custom' then
            model = type(values.customProp) == 'string' and values.customProp:gsub('^%s+', ''):gsub('%s+$', '') or ''
            if model == '' then
                return { notice = { tone = 'destructive', message = 'Enter a custom prop model.' } }, true
            end
        end
        if actionId == 'stashes:create' then
            model = values.hasProp and values.model or nil
            if values.hasProp and (type(model) ~= 'string' or model == '') then
                return { notice = { tone = 'destructive', message = 'Enter a prop model or choose no prop.' } }, true
            end
        end
        if actionId == 'closedshop:create' then
            model = type(values.model) == 'string' and values.model:gsub('^%s+', ''):gsub('%s+$', '') or ''
            if model == '' then
                return { notice = { tone = 'destructive', message = 'Enter a shop prop model.' } }, true
            end
        end
        local placeTab = actionId == 'tills:create' and 'tills'
            or (
                actionId == 'stashes:create' and 'stashes'
                or (actionId == 'bossmenu:create' and 'boss-menu' or 'closed-shop')
            )
        local applyAnchor = function(anchor)
            local latest = current()
            local payload = { moduleType = kind, label = values.label or (kind == 'POS' and 'Till' or 'Stash') }
            if actionId == 'closedshop:create' then
                payload.model, payload.coords = { model = model, modelType = 'object', existing = false }, { anchor }
            else
                applyCapturedAnchor(payload, anchor)
            end
            if kind == 'POS' then
                payload.id = nextModuleId(latest)
                payload.commission = actionId == 'tills:create' and (tonumber(values.commission) or 0) or 0
                payload.closedShop = actionId == 'closedshop:create'
                payload.currency = 'cash'
                payload.items = {}
                if payload.closedShop then
                    payload.hideWhenStaffed = true
                end
            elseif kind == 'Stash' then
                payload.id = nextModuleId(latest)
                payload.slots, payload.weight = values.slots, values.weight
                payload.distance = tonumber(values.distance) or Config.stash.distance
                if model then
                    payload.model = { model = model, modelType = 'object', existing = false }
                end
            else
                payload.distance = 2.0
            end
            local ok, err = changeModule(latest, nil, function()
                return payload
            end)
            return ok, err
        end
        if actionId == 'closedshop:create' then
            placeAndResume(state, business, placeTab, applyAnchor, model)
        else
            placeAnchorAndResume(state, business, placeTab, model, values.zoneShape, applyAnchor)
        end
        return nil, true
    end

    if actionId == 'blips:select-sprite' then
        local spriteId = math.floor(tonumber(itemId) or -1)
        if not blipSprites[spriteId] then
            return { notice = { tone = 'destructive', message = 'That sprite is not in the FiveM reference.' } }, true
        end
        state.blipSprite = spriteId
        return {
            update = appUpdate(state),
            navigate = { viewId = 'blips', replace = true },
            notice = {
                tone = 'success',
                message = ('Selected sprite %d · %s.'):format(spriteId, blipSprites[spriteId].name),
            },
        },
            true
    elseif actionId == 'blips:clear-sprite' then
        state.blipSprite = nil
        return { update = appUpdate(state), navigate = { viewId = 'blips', replace = true } }, true
    elseif actionId == 'blips:place-selected' then
        local spriteId = math.floor(tonumber(state.blipSprite) or -1)
        local sprite = blipSprites[spriteId]
        if not sprite then
            return { notice = { tone = 'destructive', message = 'Choose a blip sprite first.' } }, true
        end
        placeAndResume(state, business, 'blips', function(point)
            local latest = current()
            local payload = {
                moduleType = 'Blip',
                coords = point,
                category = values.category,
                name = values.name,
                label = values.name,
                sprite = spriteId,
                color = values.color,
                scale = values.scale,
            }
            local ok, err = changeModule(latest, nil, function()
                return payload
            end)
            if ok then
                state.blipSprite = nil
            end
            return ok, err
        end)
        return nil, true
    elseif actionId == 'blips:edit' then
        local ok, err = changeModule(current(), tonumber(itemId), function(module)
            if not module or module.moduleType ~= 'Blip' then
                return nil, 'That blip no longer exists.'
            end
            module.name, module.label, module.category = values.name, values.name, values.category
            module.sprite, module.color, module.scale = values.sprite, values.color, values.scale
            return module
        end)
        return workspaceResult(state, ok, err, 'Blip updated.'), true
    elseif
        actionId == 'blips:delete'
        or actionId == 'closedshop:delete'
        or actionId == 'tills:delete'
        or actionId == 'stashes:delete'
        or actionId == 'bossmenu:delete'
    then
        local index = math.floor(tonumber(itemId) or 0)
        local expected = actionId == 'blips:delete' and 'Blip'
            or (actionId == 'stashes:delete' and 'Stash' or (actionId == 'bossmenu:delete' and 'BossMenu' or 'POS'))
        local module = current().modules[index]
        if
            not module
            or module.moduleType ~= expected
            or (actionId == 'closedshop:delete' and not module.closedShop)
            or (actionId == 'tills:delete' and module.closedShop)
        then
            return { notice = { tone = 'destructive', message = 'That module no longer exists.' } }, true
        end
        local previousRev = current().rev
        local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
        if ok then
            awaitBusiness(business.id, previousRev)
        end
        local message = actionId == 'blips:delete' and 'Blip deleted.'
            or (
                actionId == 'closedshop:delete' and 'Closed shop deleted.'
                or (
                    actionId == 'tills:delete' and 'Till deleted.'
                    or (
                        actionId == 'stashes:delete' and 'Stash deleted.'
                        or (actionId == 'bossmenu:delete' and 'Boss menu deleted.' or 'Module deleted.')
                    )
                )
            )
        return workspaceResult(state, ok == true, err, message), true
    end

    -- Recipes
    if actionId == 'recipes:open' then
        state.recipeId, state.recipeQuery = itemId, nil
        return { update = appUpdate(state), navigate = { viewId = 'recipes', replace = true } }, true
    elseif actionId == 'recipes:back' then
        state.recipeId, state.recipeQuery = nil, nil
        return { update = appUpdate(state), navigate = { viewId = 'recipes', replace = true } }, true
    elseif actionId == 'recipes:search-ingredients' then
        local query = type(values.query) == 'string' and values.query:gsub('^%s+', ''):gsub('%s+$', '') or ''
        state.recipeQuery = query ~= '' and query or nil
        return { update = appUpdate(state), navigate = { viewId = 'recipes', replace = true } }, true
    elseif actionId == 'recipes:create' then
        local payload = recipePayload(values)
        if not payload then
            return { notice = { tone = 'destructive', message = 'Choose the item this recipe produces.' } }, true
        end
        local saved, err = Kora.callback.trigger('kora_jobcreator:server:saveRecipe', business.id, nil, payload)
        if saved == nil then
            return { notice = { tone = 'destructive', message = err or 'Recipe could not be created.' } }, true
        end
        loadBusinessSummary(state)
        state.recipeId = type(saved) == 'table' and saved.id or saved
        if not state.recipeId then
            for _, recipe in ipairs(state.recipes and state.recipes.business or {}) do
                if recipe.label == payload.label then
                    state.recipeId = recipe.id
                end
            end
        end
        state.recipeQuery = nil
        return {
            update = appUpdate(state),
            navigate = { viewId = 'recipes', replace = true },
            notice = { tone = 'success', message = 'Recipe created. Add its ingredients below.' },
        },
            true
    elseif
        actionId == 'recipes:settings'
        or actionId == 'recipes:update-output'
        or actionId == 'recipes:add-ingredient'
        or actionId == 'recipes:update-ingredient'
        or actionId == 'recipes:remove-ingredient'
    then
        local recipe
        for _, entry in ipairs(state.recipes and state.recipes.business or {}) do
            if entry.id == state.recipeId then
                recipe = entry
                break
            end
        end
        if not recipe then
            return { notice = { tone = 'destructive', message = 'That recipe no longer exists.' } }, true
        end
        local payload = recipePayload(values, recipe)
        if actionId == 'recipes:update-output' then
            local amount = math.floor(tonumber(values.amount) or 0)
            if not payload.give[1] or amount < 1 or amount > 1000 then
                return {
                    notice = { tone = 'destructive', message = 'Output amount must be a whole number from 1 to 1000.' },
                },
                    true
            end
            payload.give[1].amount = amount
        elseif actionId == 'recipes:add-ingredient' or actionId == 'recipes:update-ingredient' then
            local ingredient = tostring(itemId or '')
            local found
            for _, entry in ipairs(payload.ingredients) do
                if entry.item == ingredient then
                    found = entry
                    break
                end
            end
            if actionId == 'recipes:add-ingredient' and not found then
                if #payload.ingredients >= S.MAX_RECIPE_ENTRIES then
                    return {
                        notice = {
                            tone = 'destructive',
                            message = ('A recipe can have at most %d ingredients.'):format(S.MAX_RECIPE_ENTRIES),
                        },
                    },
                        true
                end
                payload.ingredients[#payload.ingredients + 1] =
                    { item = ingredient, amount = math.floor(tonumber(values.amount) or 1) }
            elseif found then
                found.amount = math.floor(tonumber(values.amount) or found.amount or 1)
            end
        elseif actionId == 'recipes:remove-ingredient' then
            for index, entry in ipairs(payload.ingredients) do
                if entry.item == itemId then
                    table.remove(payload.ingredients, index)
                    break
                end
            end
        end
        local saved, err = Kora.callback.trigger('kora_jobcreator:server:saveRecipe', business.id, recipe.id, payload)
        if saved == nil then
            return { notice = { tone = 'destructive', message = err or 'Recipe could not be updated.' } }, true
        end
        loadBusinessSummary(state)
        return {
            update = appUpdate(state),
            navigate = { viewId = 'recipes', replace = true },
            notice = { tone = 'success', message = 'Recipe updated.' },
        },
            true
    elseif actionId == 'recipes:delete' then
        local ok, err = Kora.callback.trigger('kora_jobcreator:server:deleteRecipe', business.id, itemId)
        if ok then
            state.recipeId, state.recipeQuery = nil, nil
        end
        return workspaceResult(state, ok == true, err, 'Recipe deleted.'), true
    end

    -- Crafters
    if actionId:sub(1, 9) == 'crafters:' then
        local index, categoryId = tostring(itemId or ''):match('^(%d+)|?(.*)$')
        index = tonumber(index)
        local function withCrafter(mutate)
            if not index then
                return false, 'That crafter no longer exists.'
            end
            return changeModule(current(), index, function(module)
                if not module or module.moduleType ~= 'Crafting' then
                    return nil, 'That crafter no longer exists.'
                end
                return mutate(module)
            end)
        end
        local function withCategory(mutate)
            return withCrafter(function(module)
                if categoryId == 'default' and not module.crafters then
                    return mutate(module, nil)
                end
                local category, position = findById(module.crafters, categoryId)
                if not category then
                    return nil, 'That category no longer exists.'
                end
                return mutate(module, category, position)
            end)
        end

        if actionId == 'crafters:create' then
            local ok, err = changeModule(business, nil, function()
                return {
                    moduleType = 'Crafting',
                    label = values.label,
                    crafters = {
                        { label = values.label, recipes = {}, locations = {} },
                    },
                }
            end)
            return workspaceResult(state, ok, err, 'Category created. Assign recipes and place it.'), true
        elseif actionId == 'crafters:rename' then
            local ok, err = withCrafter(function(module)
                module.label = values.label
                return module
            end)
            return workspaceResult(state, ok, err, 'Crafter renamed.'), true
        elseif actionId == 'crafters:delete' then
            if not index or not business.modules[index] then
                return { notice = { tone = 'destructive', message = 'That crafter no longer exists.' } }, true
            end
            local previousRev = business.rev
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
            if ok then
                awaitBusiness(business.id, previousRev)
            end
            return workspaceResult(state, ok == true, err, 'Crafter deleted.'), true
        elseif actionId == 'crafters:add-category' then
            local ok, err = withCrafter(function(module)
                if not module.crafters then
                    return nil, 'A single bench has no categories.'
                end
                module.crafters[#module.crafters + 1] = { label = values.label, recipes = {}, locations = {} }
                return module
            end)
            return workspaceResult(state, ok, err, 'Category added. Assign recipes and place it.'), true
        elseif actionId == 'crafters:recipes' then
            local ok, err = withCategory(function(module, category)
                local chosen = type(values.recipes) == 'table' and values.recipes or {}
                if category then
                    category.recipes = chosen
                else
                    module.recipes = chosen
                end
                return module
            end)
            return workspaceResult(state, ok, err, 'Recipes updated.'), true
        elseif actionId == 'crafters:rename-category' then
            local ok, err = withCategory(function(module, category)
                if not category then
                    return nil, 'Rename the bench instead.'
                end
                category.label = values.label
                return module
            end)
            return workspaceResult(state, ok, err, 'Category renamed.'), true
        elseif actionId == 'crafters:delete-category' then
            local module = index and current().modules[index]
            local categoryPosition
            if module then
                local _, position = findById(module.crafters, categoryId)
                categoryPosition = position
            end
            if module and module.moduleType == 'Crafting' and not categoryPosition then
                return { notice = { tone = 'destructive', message = 'That category no longer exists.' } }, true
            end
            if
                module
                and module.moduleType == 'Crafting'
                and type(module.crafters) == 'table'
                and #module.crafters <= 1
            then
                local previousRev = current().rev
                local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
                if ok then
                    awaitBusiness(business.id, previousRev)
                end
                return workspaceResult(state, ok == true, err, 'Category deleted.'), true
            end
            local ok, err = withCategory(function(module, category, position)
                if not category then
                    return nil, 'Delete the bench instead.'
                end
                table.remove(module.crafters, position)
                return module
            end)
            return workspaceResult(state, ok, err, 'Category deleted.'), true
        elseif actionId == 'crafters:remove-location' then
            local ok, err = withCategory(function(module, category)
                local position = math.floor(tonumber(values.location) or 0)
                if not category or not category.locations[position] then
                    return nil, 'That location no longer exists.'
                end
                table.remove(category.locations, position)
                return module
            end)
            return workspaceResult(state, ok, err, 'Location removed.'), true
        elseif actionId == 'crafters:place' then
            placeAnchorAndResume(state, business, 'crafters', modelValue(), values.zoneShape, function(anchor)
                return withCategory(function(module, category)
                    if not category then
                        return nil, 'A single bench is moved with Rebuild.'
                    end
                    category.locations[#category.locations + 1] = capturedAnchorLocation(anchor)
                    return module
                end)
            end)
            return nil, true
        end
    end

    return nil, false
end

---@param state table
---@return table definition
local function appDefinition(state)
    local businessCards = {}
    for _, entry in ipairs(manageableBusinesses()) do
        local actions = {}
        if isAdmin then
            actions[1] = {
                id = 'businesses:delete',
                label = 'Delete business',
                icon = 'trash-2',
                variant = 'destructive',
                confirm = ('Delete %s and every module it owns? This cannot be undone. Are you sure?'):format(
                    entry.label
                ),
            }
        end
        businessCards[#businessCards + 1] = {
            id = entry.id,
            label = entry.label,
            description = entry.job,
            icon = 'building-2',
            action = 'businesses:select',
            actions = actions,
            metadata = {
                { label = 'Job', value = entry.job },
                { label = 'Staff present', value = Client.staff[entry.id] or 0 },
            },
        }
    end

    local directoryActions = {}
    if isAdmin and #state.jobs > 0 then
        directoryActions[1] = {
            id = 'businesses:create',
            label = 'Create business',
            icon = 'plus',
            variant = 'primary',
            fields = {
                { id = 'label', label = 'Business name', type = 'text', required = true, maxLength = 128 },
                { id = 'job', label = 'Job', type = 'select', required = true, options = state.jobs },
            },
            confirm = 'Create this business?',
        }
    end

    local navigation = {
        {
            id = 'businesses',
            label = 'Businesses',
            icon = 'building-2',
            badge = #businessCards,
            content = {
                title = 'Business directory',
                description = isAdmin and 'Open a business to manage its pages and activity.'
                    or 'Businesses where your current grade has management access.',
                actions = directoryActions,
                blocks = {
                    {
                        type = 'list',
                        id = 'business-directory',
                        layout = 'cards',
                        searchable = true,
                        pageSize = 8,
                        searchPlaceholder = 'Search businesses or jobs…',
                        items = businessCards,
                        empty = isAdmin and 'No businesses exist yet.' or 'You do not manage any business.',
                    },
                },
            },
        },
    }

    if isAdmin then
        local createdJobCards = {}
        for _, job in ipairs(state.createdJobs or {}) do
            local gradeCount, bosses = 0, {}
            for _, grade in ipairs(job.grades or {}) do
                gradeCount = gradeCount + 1
                if grade.isboss then
                    bosses[#bosses + 1] = grade.name
                end
            end
            createdJobCards[#createdJobCards + 1] = {
                id = job.name,
                label = job.label,
                description = ('%d grade%s%s'):format(
                    gradeCount,
                    gradeCount == 1 and '' or 's',
                    #bosses > 0 and (' · Boss: ' .. table.concat(bosses, ', ')) or ''
                ),
                icon = 'briefcase',
                metadata = { { label = 'Job id', value = job.name }, { label = 'Type', value = job.type } },
            }
        end
        navigation[#navigation + 1] = {
            id = 'jobs',
            label = 'Jobs',
            badge = #createdJobCards,
            icon = 'briefcase',
            content = {
                title = 'Jobs and grades',
                description = 'Create jobs that are saved by Job Creator and registered with kora_core. Grade order sets the grade level, starting at 0.',
                actions = {
                    {
                        id = 'jobs:create',
                        label = 'Create job',
                        icon = 'plus',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'name',
                                label = 'Job id',
                                type = 'text',
                                required = true,
                                maxLength = 64,
                                placeholder = 'mechanic_shop',
                            },
                            { id = 'label', label = 'Job label', type = 'text', required = true, maxLength = 128 },
                            {
                                id = 'type',
                                label = 'Job type',
                                type = 'text',
                                required = true,
                                maxLength = 32,
                                default = 'civ',
                            },
                            { id = 'defaultDuty', label = 'Default on duty', type = 'checkbox', default = false },
                            { id = 'offDutyPay', label = 'Pay while off duty', type = 'checkbox', default = false },
                            {
                                id = 'grades',
                                label = 'Grades (JSON, lowest to highest)',
                                type = 'textarea',
                                required = true,
                                rows = 8,
                                maxLength = 12000,
                                default = '[{"name":"Employee","payment":0},{"name":"Manager","payment":0,"isboss":true}]',
                                description = 'Use an array of {"name":"...","payment":0,"isboss":true}. Grade levels are assigned from 0 in array order.',
                            },
                        },
                    },
                    confirm = 'Create this job and register it with kora_core?',
                },
                blocks = {
                    {
                        type = 'list',
                        id = 'created-jobs',
                        layout = 'cards',
                        searchable = true,
                        items = createdJobCards,
                        empty = 'No jobs have been created here yet.',
                    },
                },
            },
        }
    end

    local business = state.businessId and Client.definitions[state.businessId]
    if business and (isAdmin or Client.isBoss(business)) then
        local overviewActions =
            { { id = 'businesses:refresh', label = 'Refresh', icon = 'refresh-cw', variant = 'outline' } }
        if isAdmin and #state.jobs > 0 then
            overviewActions[#overviewActions + 1] = {
                id = 'businesses:edit',
                label = 'Edit business name',
                icon = 'pencil',
                fields = {
                    {
                        id = 'label',
                        label = 'Name',
                        type = 'text',
                        required = true,
                        default = business.label,
                        maxLength = 128,
                    },
                    {
                        id = 'job',
                        label = 'Job',
                        type = 'select',
                        required = true,
                        options = state.jobs,
                        default = business.job,
                    },
                },
            }
            overviewActions[#overviewActions + 1] = {
                id = 'businesses:delete',
                label = 'Delete business',
                icon = 'trash-2',
                variant = 'destructive',
                confirm = ('Delete %s and every module it owns? This cannot be undone. Are you sure?'):format(
                    business.label
                ),
            }
            local moduleOptions = {}
            for _, descriptor in ipairs(S.moduleTypes) do
                if
                    not descriptor.managed
                    and descriptor.type ~= 'Zone'
                    and descriptor.type ~= 'Crafting'
                    and descriptor.type ~= 'Blip'
                    and descriptor.type ~= 'POS'
                    and descriptor.type ~= 'Stash'
                then
                    moduleOptions[#moduleOptions + 1] = { value = descriptor.type, label = descriptor.label }
                end
            end
            overviewActions[#overviewActions + 1] = {
                id = 'modules:create',
                label = 'Add module',
                icon = 'plus',
                variant = 'primary',
                fields = {
                    {
                        id = 'moduleType',
                        label = 'Module type',
                        type = 'select',
                        required = true,
                        searchable = true,
                        options = moduleOptions,
                    },
                    {
                        id = 'data',
                        label = 'Module data (JSON)',
                        type = 'textarea',
                        required = true,
                        rows = 12,
                        maxLength = 16000,
                        default = '{}',
                        description = 'Enter this module’s fields. The selected type is applied automatically.',
                    },
                },
            }
        end

        navigation[#navigation + 1] = {
            id = 'overview',
            label = business.label,
            description = business.job,
            icon = 'layout-dashboard',
            content = {
                title = business.label,
                description = 'Business name, ownership, and live status.',
                actions = overviewActions,
                blocks = {
                    {
                        type = 'stats',
                        items = {
                            {
                                label = 'Balance',
                                value = state.balance ~= nil and Client.money(state.balance) or 'Unavailable',
                                description = state.balanceError,
                                icon = 'wallet',
                                tone = state.balance ~= nil and 'success' or 'warning',
                            },
                            { label = 'Staff present', value = Client.staff[business.id] or 0, icon = 'users' },
                        },
                    },
                    {
                        type = 'details',
                        title = 'Business details',
                        columns = 2,
                        items = {
                            { label = 'Business id', value = business.id },
                            { label = 'Job', value = business.job },
                            { label = 'Management', value = isAdmin and 'Administrator' or 'Job boss' },
                        },
                    },
                },
            },
        }

        if isAdmin then
            for _, page in ipairs(workspaceTabs(state, business)) do
                navigation[#navigation + 1] = page
            end
            for index, module in ipairs(business.modules) do
                if
                    module.moduleType ~= 'Zone'
                    and module.moduleType ~= 'Crafting'
                    and module.moduleType ~= 'Blip'
                    and module.moduleType ~= 'POS'
                    and module.moduleType ~= 'Stash'
                    and module.moduleType ~= 'BossMenu'
                    and module.moduleType ~= 'SalesItems'
                    and not S.isSalesUseable(module)
                then
                    navigation[#navigation + 1] = {
                        id = ('module-%d'):format(index),
                        label = module.label or module.moduleType,
                        description = module.moduleType,
                        icon = module.moduleType == 'Blip' and 'map-pin' or 'blocks',
                        content = {
                            title = module.label or module.moduleType,
                            description = ('%s · %s'):format(module.moduleType, anchorLabel(module)),
                            actions = {
                                {
                                    id = ('modules:save:%d'):format(index),
                                    label = 'Save module',
                                    icon = 'save',
                                    variant = 'primary',
                                    fields = {
                                        {
                                            id = 'data',
                                            label = 'Module data (JSON)',
                                            type = 'textarea',
                                            required = true,
                                            rows = 16,
                                            maxLength = 16000,
                                            default = json.encode(module),
                                        },
                                    },
                                },
                                {
                                    id = ('modules:delete:%d'):format(index),
                                    label = 'Delete module',
                                    icon = 'trash-2',
                                    variant = 'destructive',
                                    confirm = ('Delete "%s"?'):format(module.label),
                                },
                            },
                            blocks = {
                                {
                                    type = 'details',
                                    title = 'Module details',
                                    columns = 2,
                                    items = {
                                        { label = 'Type', value = module.moduleType },
                                        { label = 'Anchor', value = anchorLabel(module) },
                                        { label = 'Access', value = module.public and 'Public' or business.job },
                                    },
                                },
                            },
                        },
                    }
                end
            end
        end

        local activity = {}
        for index, row in ipairs(state.logs or {}) do
            activity[#activity + 1] = {
                id = tostring(row.id or index),
                title = row.message or 'Business activity',
                timestamp = tostring(row.created_at or ''),
                tone = logTones[row.category] or 'neutral',
                icon = row.category == 'admin' and 'settings' or 'history',
                metadata = {
                    { label = 'Category', value = row.category or 'activity' },
                    { label = 'Amount', value = row.amount and Client.money(row.amount) or '—' },
                },
            }
        end
        navigation[#navigation + 1] = {
            id = 'activity',
            label = 'Activity',
            icon = 'history',
            badge = #activity,
            content = {
                title = 'Recent activity',
                description = state.logsError,
                blocks = {
                    {
                        type = 'timeline',
                        title = 'Audit trail',
                        items = activity,
                        empty = state.logsError or 'Nothing has happened here yet.',
                    },
                },
            },
        }
        if isAdmin then
            navigation[#navigation + 1] = {
                id = 'debug',
                label = 'Debug',
                icon = 'bug',
                content = {
                    title = 'Diagnostics',
                    description = 'Inspect live state or show local world outlines.',
                    actions = {
                        {
                            id = 'businesses:toggle-debug',
                            label = Client.debug and 'Hide world debug' or 'Show world debug',
                            icon = 'bug',
                            variant = Client.debug and 'secondary' or 'outline',
                        },
                        {
                            id = 'businesses:copy-business-data',
                            label = 'Copy business data',
                            icon = 'copy',
                            variant = 'outline',
                        },
                    },
                },
            }
        end
    end

    return {
        id = APP_ID,
        title = 'Job Creator',
        description = business and business.label or 'Live business directory',
        icon = 'building-2',
        width = 1200,
        height = 800,
        layout = 'standard',
        navigation = navigation,
        footer = 'Data, permissions, and mutations are validated by the kora_jobcreator server.',
    }
end
---@param state table
---@return table update
appUpdate = function(state)
    local definition = appDefinition(state)
    return {
        title = definition.title,
        description = definition.description,
        navigation = definition.navigation,
        footer = definition.footer,
    }
end

---@param state table
---@param businessId string
---@param index? integer
---@param moduleType? string
local function createBusinessAndResume(state, values)
    CreateThread(function()
        local businessId, err = Kora.callback.trigger('kora_jobcreator:server:createBusiness', values)
        if not businessId then
            Client.notify(err or 'Could not create that business.', 'error')
            return openManagement(state, 'businesses')
        end

        local business = awaitBusiness(businessId)
        if not business then
            Client.notify('Business saved, but its live definition has not arrived yet.', 'warning')
            return openManagement(state, 'businesses')
        end

        state.businessId, state.moduleIndex = businessId, nil
        Client.notify('Business created. Add its pages from the sidebar.', 'success')
        loadBusinessSummary(state)
        openManagement(state, 'overview')
    end)
end

---@param state table
---@return function
local function actionHandler(state)
    return function(actionId, context)
        local itemId = context and context.itemId
        local values = type(context and context.value) == 'table' and context.value or {}

        if actionId == 'businesses:select' then
            local business = itemId and Client.definitions[itemId]
            if not business or not (isAdmin or Client.isBoss(business)) then
                return { notice = { tone = 'destructive', message = 'That business is no longer available.' } }
            end
            state.businessId, state.moduleIndex, state.recipeId, state.recipeQuery = business.id, nil, nil, nil
            state.useableDraft = nil
            loadBusinessSummary(state)
            return { update = appUpdate(state), navigate = { viewId = 'overview' } }
        end

        if actionId == 'businesses:create' then
            createBusinessAndResume(state, { label = values.label, job = values.job })
            return
        elseif actionId == 'jobs:create' then
            if not isAdmin then
                return { notice = { tone = 'destructive', message = 'Only administrators can create jobs.' } }
            end
            local parsed, grades = pcall(json.decode, tostring(values.grades or ''))
            if not parsed or type(grades) ~= 'table' then
                return { notice = { tone = 'destructive', message = 'Grades must be a JSON array.' } }
            end
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:createJob', {
                name = values.name,
                label = values.label,
                type = values.type,
                defaultDuty = values.defaultDuty == true,
                offDutyPay = values.offDutyPay == true,
                grades = grades,
            })
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'Could not create that job.' } }
            end

            local jobs, jobsErr = Kora.callback.trigger('kora_jobcreator:server:jobs')
            if type(jobs) == 'table' then
                state.jobs = jobs
            elseif jobsErr then
                Client.notify(jobsErr, 'warning')
            end
            local createdJobs = Kora.callback.trigger('kora_jobcreator:server:createdJobs')
            if type(createdJobs) == 'table' then
                state.createdJobs = createdJobs
            end
            return {
                update = appUpdate(state),
                notice = { tone = 'success', message = 'Job and grades created and registered with kora_core.' },
            }
        elseif actionId == 'businesses:delete' and itemId then
            if not isAdmin then
                return { notice = { tone = 'destructive', message = 'Only administrators may delete a business.' } }
            end
            local target = Client.definitions[itemId]
            if not target then
                return { notice = { tone = 'destructive', message = 'That business is no longer available.' } }
            end
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:deleteBusiness', target.id)
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'Could not delete that business.' } }
            end
            if target.id == state.businessId then
                state.businessId, state.moduleIndex, state.balance, state.logs = nil, nil, nil, {}
            end
            return {
                update = appUpdate(state),
                navigate = { viewId = 'businesses', replace = true },
                notice = { tone = 'success', message = 'Business deleted.' },
            }
        end

        local business = state.businessId and Client.definitions[state.businessId]
        if not business or not (isAdmin or Client.isBoss(business)) then
            return { notice = { tone = 'destructive', message = 'That business is no longer available.' } }
        end

        if isAdmin then
            local result, handled = workspaceAction(state, business, actionId, itemId, values)
            if handled then
                return result
            end
        end

        if actionId == 'modules:create' or actionId:match('^modules:save:%d+$') then
            local index = tonumber(actionId:match('^modules:save:(%d+)$'))
            local parsed, payload = pcall(json.decode, tostring(values.data or ''))
            if not parsed or type(payload) ~= 'table' then
                return { notice = { tone = 'destructive', message = 'Module data must be a JSON object.' } }
            end
            if actionId == 'modules:create' and type(values.moduleType) ~= 'string' then
                return { notice = { tone = 'destructive', message = 'Select a module type.' } }
            end
            payload.moduleType = values.moduleType or (business.modules[index] and business.modules[index].moduleType)
            local previousRev = business.rev
            local ok, result = Kora.callback.trigger('kora_jobcreator:server:saveModule', business.id, index, payload)
            if not ok then
                return { notice = { tone = 'destructive', message = result or 'That module was rejected.' } }
            end
            awaitBusiness(business.id, previousRev)
            state.moduleIndex = tonumber(result) or index
            return { update = appUpdate(state), notice = { tone = 'success', message = 'Module saved.' } }
        elseif actionId:match('^modules:delete:%d+$') then
            local index = tonumber(actionId:match('^modules:delete:(%d+)$'))
            if not business.modules[index] then
                return { notice = { tone = 'destructive', message = 'That module no longer exists.' } }
            end
            local previousRev = business.rev
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'Could not delete that module.' } }
            end
            awaitBusiness(business.id, previousRev)
            state.moduleIndex = nil
            return { update = appUpdate(state), notice = { tone = 'success', message = 'Module deleted.' } }
        elseif actionId == 'businesses:refresh' then
            loadBusinessSummary(state)
            return { update = appUpdate(state), notice = { tone = 'success', message = 'Business data refreshed.' } }
        elseif actionId == 'businesses:select-module' then
            local index = math.floor(tonumber(itemId) or 0)
            if not business.modules[index] then
                return { notice = { tone = 'destructive', message = 'That module no longer exists.' } }
            end
            state.moduleIndex = index
            return { update = appUpdate(state), navigate = { viewId = ('module-%d'):format(index), replace = true } }
        elseif actionId == 'businesses:toggle-debug' then
            Client.setDebug(not Client.debug)
            return {
                update = appUpdate(state),
                notice = {
                    tone = 'success',
                    message = Client.debug and 'Local world debug enabled.' or 'Local world debug hidden.',
                },
            }
        elseif actionId == 'businesses:copy-business-data' then
            Kora.nui.copyToClipboard(json.encode(business))
            return { notice = { tone = 'success', message = 'Business data copied to your clipboard.' } }
        elseif actionId == 'businesses:copy-module-data' then
            local module = business.modules[state.moduleIndex or 0]
            if not module then
                return { notice = { tone = 'warning', message = 'Select a module to copy its data.' } }
            end
            Kora.nui.copyToClipboard(json.encode(module))
            return { notice = { tone = 'success', message = 'Module data copied to your clipboard.' } }
        elseif actionId == 'businesses:remove-module' then
            local index = math.floor(tonumber(itemId) or 0)
            if not business.modules[index] then
                return { notice = { tone = 'destructive', message = 'That module no longer exists.' } }
            end
            local previousRev = business.rev
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:removeModule', business.id, index)
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'Could not delete that module.' } }
            end
            awaitBusiness(business.id, previousRev)
            state.moduleIndex = nil
            loadBusinessSummary(state)
            return { update = appUpdate(state), notice = { tone = 'success', message = 'Module deleted.' } }
        elseif actionId == 'businesses:edit' then
            local previousRev = business.rev
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:editBusiness', business.id, {
                label = values.label,
                job = values.job,
            })
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'That change was rejected.' } }
            end
            awaitBusiness(business.id, previousRev)
            loadBusinessSummary(state)
            return { update = appUpdate(state), notice = { tone = 'success', message = 'Business updated.' } }
        elseif actionId == 'businesses:delete' and isAdmin then
            local ok, err = Kora.callback.trigger('kora_jobcreator:server:deleteBusiness', business.id)
            if not ok then
                return { notice = { tone = 'destructive', message = err or 'Could not delete that business.' } }
            end
            state.businessId, state.moduleIndex, state.balance, state.logs = nil, nil, nil, {}
            return {
                update = appUpdate(state),
                navigate = { viewId = 'businesses', replace = true },
                notice = { tone = 'success', message = 'Business deleted.' },
            }
        end

        error('That business action is no longer available.')
    end
end

---@param state table
---@param viewId? string
---@param tabId? string
openManagement = function(state, viewId, tabId)
    local definition = appDefinition(state)
    definition.onAction = actionHandler(state)
    Kora.nui.registerApp(definition)
    currentState = state
    Kora.nui.openApp(APP_ID, { viewId = viewId, tabId = tabId })
    if currentState == state then
        currentState = nil
    end
end

---Refreshes an open console after the replicated business or staff snapshots
---change. It deliberately does not call the server from a net-event handler;
---the explicit Refresh action owns balance/log fetching.
---@return boolean updated
function Creator.refresh()
    if not currentState or not Kora.nui.isAppOpen(APP_ID) then
        return false
    end
    local business = currentState.businessId and Client.definitions[currentState.businessId]
    if currentState.businessId and (not business or not (isAdmin or Client.isBoss(business))) then
        currentState.businessId, currentState.moduleIndex = nil, nil
    elseif business and currentState.moduleIndex and not business.modules[currentState.moduleIndex] then
        currentState.moduleIndex = nil
    end
    return Kora.nui.updateApp(APP_ID, appUpdate(currentState))
end

function Creator.open()
    if Kora.nui.isAppOpen(APP_ID) then
        return
    end

    local businesses = manageableBusinesses()
    if not isAdmin and #businesses == 0 then
        return Client.notify('You do not manage any business.', 'error')
    end

    CreateThread(function()
        local jobs = {}
        local createdJobs = {}
        if isAdmin then
            local result, err = Kora.callback.trigger('kora_jobcreator:server:jobs')
            if type(result) == 'table' then
                jobs = result
            elseif err then
                Client.notify(err, 'error')
            end
            local saved = Kora.callback.trigger('kora_jobcreator:server:createdJobs')
            if type(saved) == 'table' then
                createdJobs = saved
            end
        end
        local state = { jobs = jobs, createdJobs = createdJobs, logs = {} }
        openManagement(state, 'businesses')
    end)
end

---@param value boolean
function Creator.setAdmin(value)
    isAdmin = value == true
    Creator.refresh()
end

RegisterCommand(Config.command, function()
    Creator.open()
end, false)
