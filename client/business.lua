-- The client half of a business: zones, blips, props and target options built
-- from the replicated definition.
-- A business owns two scopes. The STATIC scope holds its perimeter, map blips,
-- and all entity-anchored props and targets for the business lifetime. The DYNAMIC
-- scope holds zone-only interactions, built on perimeter entry and cleared on exit.
-- A business with no perimeter has nothing to trigger that, so all of its
-- modules live in the static scope instead.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local Client = KoraJobCreator.client

local Business = {}
KoraJobCreator.Business = Business
local openCraftingMenu

local function runInThread(callback)
    return function(...)
        local args = table.pack(...)
        CreateThread(function()
            callback(table.unpack(args, 1, args.n))
        end)
    end
end

-- All player-facing interactions are registered through kora_target.
local target = exports.kora_target

local function spawnEntity(business, scope, model, coords, options, moduleType)
    local entity, err = Kora.entities.create(model, coords, options)
    if not entity then
        Kora.logging.warn('business.entity_spawn_failed', 'Could not spawn a business entity', {
            businessId = business.id,
            moduleType = moduleType,
            model = tostring(model),
            error = tostring(err),
        })
        return nil
    end

    scope.entities[#scope.entities + 1] = entity
    return entity
end

---Spawn and target a configured model, or target the selected zone shape.
---@param scope table
---@param location table
---@param options table[]
---@param distance number
---@return boolean attached
local function attachLocation(business, scope, location, options, distance)
    local coords = location and (location.coords or location)
    if not coords then
        return false
    end

    for _, option in ipairs(options) do
        option.distance = option.distance or distance
    end

    if type(location.model) == 'string' and location.model ~= '' then
        local entity
        if location.spawn == true then
            entity =
                spawnEntity(business, scope, location.model, Client.vec4(coords), { preset = 'static' }, 'Location')
        else
            entity =
                GetClosestObjectOfType(coords.x, coords.y, coords.z, 1.5, joaat(location.model), false, false, false)
            if entity == 0 then
                entity =
                    spawnEntity(business, scope, location.model, Client.vec4(coords), { preset = 'static' }, 'Location')
            end
        end
        if entity and entity ~= 0 then
            local id = target:addEntity(entity, options)
            if id then
                scope.targets[#scope.targets + 1] = { kind = 'entity', entity = entity, id = id }
                return true
            end
        end

        -- A configured model is an entity anchor. Do not silently turn it into
        -- a box target when its entity could not be found or spawned.
        return false
    end

    if location.zoneType == 'poly' then
        local id = target:addPolyZone({
            points = location.points,
            thickness = location.thickness,
            options = options,
            distance = distance,
            debug = Client.debug,
        })
        if id then
            scope.targets[#scope.targets + 1] = { kind = 'zone', id = id }
            return true
        end
        return false
    elseif location.zoneType == 'box' then
        local id = target:addBoxZone({
            coords = Client.vec3(coords),
            size = vector3(location.size.x, location.size.y, location.size.z),
            rotation = location.rotation or coords.w or 0.0,
            options = options,
            distance = distance,
            debug = Client.debug,
        })
        if id then
            scope.targets[#scope.targets + 1] = { kind = 'zone', id = id }
            return true
        end
        return false
    end

    local id = target:addBoxZone({
        coords = Client.vec3(coords),
        size = vector3(1.0, 1.0, 1.0),
        rotation = coords.w or 0.0,
        options = options,
        distance = distance,
        debug = Client.debug,
    })
    if id then
        scope.targets[#scope.targets + 1] = { kind = 'zone', id = id }
        return true
    end
    return false
end

local function newScope()
    return { zones = {}, blips = {}, entities = {}, targets = {}, modules = {} }
end

local function zoneOccupantId(moduleIndex, zoneIndex)
    return ('%d:%d'):format(moduleIndex, zoneIndex)
end

local function controlDutyFor(definition)
    local controlDuty
    for _, module in ipairs(definition.modules or {}) do
        if module.moduleType == 'Zone' then
            controlDuty = module.controlDuty
        end
    end
    return controlDuty
end

local function sameDefinition(left, right)
    if left == right then
        return true
    end
    if type(left) ~= type(right) or type(left) ~= 'table' then
        return false
    end
    for key, value in pairs(left) do
        if not sameDefinition(value, right[key]) then
            return false
        end
    end
    for key in pairs(right) do
        if left[key] == nil then
            return false
        end
    end
    return true
end

---@param scope table
local function clearScope(scope)
    for _, moduleScope in pairs(scope.modules or {}) do
        clearScope(moduleScope)
    end
    for _, zone in ipairs(scope.zones) do
        pcall(zone.remove)
    end
    for _, blip in ipairs(scope.blips) do
        Kora.blips.remove(blip)
    end
    for _, registration in ipairs(scope.targets) do
        if registration.kind == 'entity' then
            target:removeEntity(registration.entity, registration.id)
        else
            target:removeZone(registration.id)
        end
    end
    -- Entities last: a target registration still points at them.
    for _, entity in ipairs(scope.entities) do
        Kora.entities.remove(entity)
    end
    scope.zones, scope.blips, scope.entities, scope.targets, scope.modules = {}, {}, {}, {}, {}
end

local function buildModule(business, scope, index, module)
    local moduleScope = newScope()
    scope.modules[index] = moduleScope

    local ok, err = pcall(Business.setup, business, moduleScope, index, module)
    if not ok then
        clearScope(moduleScope)
        scope.modules[index] = nil
        Kora.logging.warn('business.module_setup_failed', 'Business module setup failed', {
            businessId = business.id,
            moduleIndex = index,
            moduleType = module.moduleType,
            error = tostring(err),
        })
    end
end

---@param definition table
---@return table
function Business.create(definition)
    local business = {
        id = definition.id,
        label = definition.label,
        job = definition.job,
        definition = definition,
        hasPerimeter = S.hasPerimeter(definition),
        controlDuty = controlDutyFor(definition),
        static = newScope(),
        dynamic = newScope(),
        inside = false,
    }
    Business.build(business, business.static, true)
    return business
end

---@param business table
---@param definition table
function Business.update(business, definition)
    local previous = business.definition
    local hasPerimeter = S.hasPerimeter(definition)
    local perimeterChanged = business.hasPerimeter ~= hasPerimeter
    local moduleCount = math.max(#previous.modules, #definition.modules)
    local zoneChanged = false

    for index = 1, moduleCount do
        local oldModule, newModule = previous.modules[index], definition.modules[index]
        local changed = not oldModule or not newModule or not sameDefinition(oldModule, newModule)
        if
            changed
            and ((oldModule and oldModule.moduleType == 'Zone') or (newModule and newModule.moduleType == 'Zone'))
        then
            zoneChanged = true
        end
    end

    -- Replacing the final perimeter invalidates the inside/outside transition.
    -- Let newly created polygon zones decide whether dynamic modules are needed.
    if business.inside and perimeterChanged then
        Business.leave(business)
    end

    business.id, business.label, business.job = definition.id, definition.label, definition.job
    business.definition, business.hasPerimeter = definition, hasPerimeter
    business.controlDuty = controlDutyFor(definition)

    if perimeterChanged then
        clearScope(business.dynamic)
        clearScope(business.static)
        Business.build(business, business.static, true)
        return
    end

    for index = 1, moduleCount do
        local oldModule, newModule = previous.modules[index], definition.modules[index]
        local changed = not oldModule or not newModule or not sameDefinition(oldModule, newModule)
        local oldScope = oldModule and (S.isStartupModule(previous, oldModule) and business.static or business.dynamic)
        local newScope = newModule
            and (S.isStartupModule(definition, newModule) and business.static or business.dynamic)
        local moved = oldScope ~= nil and newScope ~= nil and oldScope ~= newScope

        if oldModule and (changed or moved) then
            if oldModule.moduleType == 'Zone' and changed and business.zoneOccupants then
                for zoneIndex in ipairs(oldModule.zones or {}) do
                    business.zoneOccupants[zoneOccupantId(index, zoneIndex)] = nil
                end
            end
            local moduleScope = oldScope.modules[index]
            if moduleScope then
                clearScope(moduleScope)
                oldScope.modules[index] = nil
            end
        end

        if newModule and (changed or moved) and (newScope == business.static or business.inside) then
            buildModule(business, newScope, index, newModule)
        end
    end

    if zoneChanged and business.inside then
        local generation = business.generation
        CreateThread(function()
            -- Give the shared zone tick time to visit freshly registered
            -- polygons. If none contains the player, tear down stale dynamic
            -- zone targets from the old perimeter.
            Wait(1000)
            if business.generation == generation and business.inside and not next(business.zoneOccupants or {}) then
                Business.leave(business)
            end
        end)
    end
end

---@param stopping? boolean Skip the server round-trip (the resource is stopping).
function Business.destroy(business, stopping)
    if business.inside then
        Business.leave(business, stopping)
    end
    clearScope(business.dynamic)
    clearScope(business.static)
end

---@param scope table
---@param startup boolean
function Business.build(business, scope, startup)
    for index, module in ipairs(business.definition.modules) do
        if S.isStartupModule(business.definition, module) == startup then
            buildModule(business, scope, index, module)
        end
    end
end

---Entering yields -- zone-only modules build and the server is told who arrived -- and
---`onEnter` runs on kora_lib's shared zone tick thread, which every zone in every
---resource shares. So the flag flips synchronously (that is what makes a second
---`onEnter` a no-op) and the actual work is handed to a thread of our own.
---
---`generation` prevents an in-progress zone build from leaving stale targets
---behind after the player exits the perimeter.
function Business.enter(business)
    if business.inside then
        return
    end
    business.inside = true
    business.generation = (business.generation or 0) + 1

    local generation = business.generation
    CreateThread(function()
        Business.build(business, business.dynamic, false)
        if business.generation ~= generation then
            return clearScope(business.dynamic)
        end

        if Client.worksFor(business) then
            if business.controlDuty and Config.duty.enabled then
                Business.setDuty(business, true)
            end
            -- Presence means on-duty staff. Auto-duty therefore commits first;
            -- the following callback is independently revalidated server-side.
            Kora.callback.trigger('kora_jobcreator:server:enter', business.id)
        end
    end)
end

---@param teardownOnly? boolean Skip the server round-trip (resource stopping).
function Business.leave(business, teardownOnly)
    if not business.inside then
        return
    end
    business.inside = false
    business.zoneOccupants = {}
    business.generation = (business.generation or 0) + 1
    clearScope(business.dynamic)
    if teardownOnly then
        return
    end

    if Client.worksFor(business) then
        CreateThread(function()
            Kora.callback.trigger('kora_jobcreator:server:leave', business.id)
            if business.controlDuty and Config.duty.enabled then
                Business.setDuty(business, false)
            end
        end)
    end
end

function Business.enterZone(business, zoneId)
    business.zoneOccupants = business.zoneOccupants or {}
    business.zoneOccupants[zoneId] = true
    Business.enter(business)
end

function Business.leaveZone(business, zoneId)
    if business.zoneOccupants then
        business.zoneOccupants[zoneId] = nil
    end
    if business.zoneOccupants and next(business.zoneOccupants) then
        return
    end
    Business.leave(business)
end

---@param onDuty boolean
function Business.setDuty(business, onDuty)
    local job = Client.job()
    if job.onduty == onDuty then
        return
    end

    -- Leaving in a company vehicle is going out on a job, not clocking off.
    if not onDuty and Config.duty.keepDutyInJobVehicle then
        local vehicle = GetVehiclePedIsIn(PlayerPedId(), false)
        if vehicle ~= 0 then
            local plate = GetVehicleNumberPlateText(vehicle) or ''
            if plate:sub(1, 3):lower() == business.job:sub(1, 3):lower() then
                return
            end
        end
    end

    Kora.callback.trigger('kora_jobcreator:server:setDuty', business.id, onDuty)
end

---@param scope table
---@param module table
---@return integer[] entities
function Business.spawn(business, scope, module)
    local entities = {}
    for _, coords in ipairs(module.coords) do
        local entity
        if module.model.existing then
            -- Adopt a map prop when available. Older creator records may refer
            -- to an object that no longer exists, so spawn the configured model
            -- at its saved coordinates as a fallback.
            entity = GetClosestObjectOfType(
                coords.x,
                coords.y,
                coords.z,
                1.5,
                joaat(module.model.model),
                false,
                false,
                false
            )
            if entity == 0 then
                entity = nil
            end
        end

        if not entity then
            entity = spawnEntity(business, scope, module.model.model, Client.vec4(coords), {
                preset = 'static',
                freeze = module.model.freeze ~= false,
            }, module.moduleType)
        end

        if entity and entity ~= 0 then
            entities[#entities + 1] = entity
            if module.model.anim and module.model.modelType == 'ped' then
                Kora.anim.play(
                    entity,
                    module.model.anim.dict,
                    module.model.anim.clip,
                    { flag = module.model.anim.flag }
                )
            end
        end
    end
    return entities
end

---Wraps every option's `canInteract` with the module's job gate, then registers
---them against whichever anchor the module has.
---@param scope table
---@param module table
---@param index integer
---@param entities integer[]
---@param options table[]
function Business.attach(business, scope, index, module, entities, options)
    local job = (not module.public) and business.job or nil

    for _, option in ipairs(options) do
        option.distance = option.distance or module.distance

        -- kora_target invokes a single-candidate onSelect on its own tick thread.
        -- Nearly everything here yields (a callback, a dialog, a progress bar),
        -- which would stall targeting for as long as the menu is open -- and
        -- Kora.callback.trigger has to be inside a coroutine anyway.
        local select_ = option.onSelect
        local function runSelection(...)
            local args = table.pack(...)
            CreateThread(function()
                select_(table.unpack(args, 1, args.n))
            end)
        end
        -- Target selections may yield, so hand the work to its own thread.
        option.onSelect = runSelection

        local base, ignoreLock = option.canInteract, option.ignoreJobLock
        option.ignoreJobLock = nil
        if job and not ignoreLock then
            option.canInteract = function(entity, distance, data)
                if Client.job().name ~= job then
                    return false
                end
                if base then
                    return base(entity, distance, data)
                end
                return true
            end
        end
    end

    if #entities > 0 then
        for _, entity in ipairs(entities) do
            local id = target:addEntity(entity, options)
            if id then
                scope.targets[#scope.targets + 1] = { kind = 'entity', entity = entity, id = id }
            end
        end
        return
    end

    -- Model anchors must target their spawned entities. A box target here
    -- would hide a failed entity spawn and make a prop anchor behave like a zone.
    if module.model then
        return
    end

    local id
    if module.zoneType == 'sphere' then
        id = target:addSphereZone({
            coords = Client.vec3(module.coords),
            radius = module.radius,
            options = options,
            distance = module.distance,
            debug = Client.debug,
        })
    elseif module.zoneType == 'box' then
        id = target:addBoxZone({
            coords = Client.vec3(module.coords),
            size = vector3(module.size.x, module.size.y, module.size.z),
            rotation = module.rotation,
            options = options,
            distance = module.distance,
            debug = Client.debug,
        })
    elseif module.zoneType == 'poly' then
        local points = {}
        for _, point in ipairs(module.points) do
            points[#points + 1] = Client.vec3(point)
        end
        id = target:addPolyZone({
            points = points,
            thickness = module.thickness,
            options = options,
            distance = module.distance,
            debug = Client.debug,
        })
    end
    if id then
        scope.targets[#scope.targets + 1] = { kind = 'zone', id = id }
    end
end

---Adds a target circle for category-owned crafting coordinates.
---@param business table
---@param scope table
---@param index integer
---@param module table
---@param category table
---@param locationIndex integer
function Business.attachCraftingLocation(business, scope, index, module, category, locationIndex)
    local location = category.locations[locationIndex]
    local coords = location and (location.coords or location)
    if not coords then
        return
    end
    local options = {
        {
            label = category.label,
            icon = 'Hammer',
            distance = module.distance,
            onSelect = function()
                openCraftingMenu(business, index, module, category)
            end,
        },
    }

    for _, option in ipairs(options) do
        local select_ = option.onSelect
        option.onSelect = function(...)
            local args = table.pack(...)
            CreateThread(function()
                select_(table.unpack(args, 1, args.n))
            end)
        end
        option.canInteract = function()
            return Client.job().name == business.job
        end
    end

    attachLocation(business, scope, location, options, module.distance or 2.0)
end

---@param business table
---@param scope table
---@param module table
---@param category table
---@param locationIndex integer
function Business.attachStoreLocation(business, scope, module, category, locationIndex)
    local location = category.locations[locationIndex]
    local coords = location and (location.coords or location)
    if not coords then
        return
    end

    local options = {
        {
            label = ('Browse %s'):format(category.label),
            icon = 'ShoppingCart',
            canInteract = function()
                return Client.job().name == business.job
            end,
            onSelect = runInThread(function()
                local catalog, err =
                    Kora.callback.trigger('kora_jobcreator:server:storeCatalog', business.id, category.id)
                if type(catalog) ~= 'table' then
                    return Client.notify(err or 'This store is unavailable.', 'error')
                end
                Business.openStoreApp(business, category, catalog)
            end),
        },
    }
    local distance = module.distance or 2.0
    attachLocation(business, scope, location, options, distance)
end

function Business.openStockApp(business, module, catalog)
    local appId = ('kora_jobcreator:stock:%s:%s'):format(business.id, module.id)

    local function navigation(data)
        local cards = {}
        for _, item in ipairs(data.items or {}) do
            local description = ('On hand: %d'):format(item.amount)
            local actions = {}
            if item.price ~= nil then
                actions[1] = {
                    id = 'stock:add',
                    label = 'Deposit',
                    icon = 'package-plus',
                    variant = 'primary',
                    fields = {
                        {
                            id = 'amount',
                            label = 'Quantity',
                            type = 'number',
                            required = true,
                            min = 1,
                            max = item.amount,
                            default = 1,
                        },
                    },
                }
            else
                description = ('%s · No shop price configured'):format(description)
            end

            cards[#cards + 1] = {
                id = tostring(item.slot),
                label = item.label or item.name,
                description = description,
                image = Client.itemImage(item.name),
                actions = actions,
            }
        end

        return {
            {
                id = 'stock',
                label = 'Stock',
                icon = 'package-plus',
                content = {
                    title = data.label or 'Closed Shop Stock',
                    description = 'Deposit accepted items from your inventory. Shop prices are set by the business.',
                    blocks = {
                        {
                            type = 'list',
                            id = 'closed-shop-stock-items',
                            title = 'Your available items',
                            layout = 'cards',
                            cardStyle = 'compact',
                            columns = 1,
                            searchable = true,
                            pageSize = 30,
                            searchPlaceholder = 'Search your inventory…',
                            items = cards,
                            empty = 'You have no items this shop can stock.',
                        },
                    },
                },
            },
        }
    end

    Kora.nui.registerApp({
        id = appId,
        title = catalog.label or module.label or business.label,
        description = 'Add items from your inventory to the closed shop.',
        icon = 'store',
        layout = 'compact',
        placement = 'right',
        width = 520,
        navigation = navigation(catalog),
        onAction = function(actionId, context)
            if actionId ~= 'stock:add' then
                return
            end
            local slot = math.floor(tonumber(context and context.itemId) or 0)
            local values = type(context and context.value) == 'table' and context.value or {}
            local amount = tonumber(values.amount)
            if slot < 1 or not amount then
                return { notice = { tone = 'destructive', message = 'Choose a valid item and quantity.' } }
            end

            local ok, message = Kora.callback.trigger('kora_jobcreator:server:stockItem', module.id, slot, amount)
            if not ok then
                return { notice = { tone = 'destructive', message = message or 'Could not stock that item.' } }
            end

            local refreshed = Kora.callback.trigger('kora_jobcreator:server:openStock', module.id)
            return {
                update = type(refreshed) == 'table' and {
                    title = refreshed.label or module.label or business.label,
                    navigation = navigation(refreshed),
                } or nil,
                notice = { tone = 'success', message = message or 'Item added to the shop.' },
            }
        end,
    })
    Kora.nui.openApp(appId)
end

function Business.openCustomerShopApp(business, module, catalog)
    local appId = ('kora_jobcreator:customer-shop:%s:%s'):format(business.id, module.id)

    local visibleItems = {}

    local function navigation(data)
        local cards = {}
        visibleItems = {}
        for _, item in ipairs(data.items or {}) do
            visibleItems[item.name] = item
            cards[#cards + 1] = {
                id = item.name,
                label = item.label or item.name,
                description = ('%d in stock | $%d each'):format(item.amount or 0, item.price or 0),
                image = Client.itemImage(item.name),
                actions = {
                    {
                        id = 'closed-shop:purchase',
                        label = 'Buy',
                        icon = 'shopping-cart',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'amount',
                                label = 'Quantity',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = item.amount,
                                wholeNumber = true,
                                default = 1,
                            },
                            {
                                id = 'account',
                                label = 'Pay with',
                                type = 'select',
                                required = true,
                                default = 'cash',
                                options = {
                                    { value = 'cash', label = 'Cash' },
                                    { value = 'bank', label = 'Card' },
                                },
                            },
                        },
                    },
                },
            }
        end

        return {
            {
                id = 'shop',
                label = data.label or 'Shop',
                icon = 'store',
                content = {
                    title = data.label or 'Shop',
                    description = 'Choose an item, quantity, and payment method.',
                    blocks = {
                        {
                            type = 'list',
                            id = 'closed-shop-catalog',
                            title = 'Available items',
                            layout = 'cards',
                            cardStyle = 'compact',
                            columns = 1,
                            searchable = true,
                            pageSize = 30,
                            searchPlaceholder = 'Search items...',
                            items = cards,
                            empty = 'This shop has no items in stock.',
                        },
                    },
                },
            },
        }
    end

    Kora.nui.registerApp({
        id = appId,
        title = catalog.label or module.label or business.label,
        description = 'Customer shop.',
        icon = 'store',
        layout = 'compact',
        placement = 'right',
        width = 520,
        navigation = navigation(catalog),
        onAction = function(actionId, context)
            if actionId ~= 'closed-shop:purchase' then
                return
            end
            local item = visibleItems[context and context.itemId or false]
            local values = type(context and context.value) == 'table' and context.value or {}
            local amount = tonumber(values.amount)
            local account = values.account
            if
                not item
                or not amount
                or amount < 1
                or amount ~= math.floor(amount)
                or (account ~= 'cash' and account ~= 'bank')
            then
                return { notice = { tone = 'destructive', message = 'Choose an item, quantity, and payment method.' } }
            end

            local purchased, message = Kora.callback.trigger(
                'kora_jobcreator:server:purchaseShopItem',
                module.id,
                item.name,
                amount,
                account,
                item.price
            )

            local refreshed = Kora.callback.trigger('kora_jobcreator:server:openShop', module.id)
            return {
                update = type(refreshed) == 'table' and {
                    title = refreshed.label or module.label or business.label,
                    navigation = navigation(refreshed),
                } or nil,
                notice = {
                    tone = purchased and 'success' or 'destructive',
                    message = message or (purchased and 'Purchase complete.' or 'Could not complete that purchase.'),
                },
            }
        end,
    })
    Kora.nui.openApp(appId)
end

function Business.openStoreApp(business, category, catalog)
    local appId = ('kora_jobcreator:store:%s:%s'):format(business.id, category.id)
    local function navigation(data)
        local cards = {}
        for _, item in ipairs(data.items or {}) do
            cards[#cards + 1] = {
                id = item.name,
                label = item.label or item.name,
                description = ('$%d each'):format(item.price or 0),
                image = Client.itemImage(item.name),
                actions = {
                    {
                        id = 'store:purchase',
                        label = 'Pick up',
                        icon = 'shopping-cart',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'amount',
                                label = 'Quantity',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = 1000000,
                                default = 1,
                            },
                        },
                    },
                },
            }
        end
        return {
            {
                id = 'shop',
                label = data.label or 'Store',
                icon = 'store',
                content = {
                    title = data.label or 'Store',
                    description = 'Choose an ingredient, enter a quantity, and pick it up.',
                    blocks = {
                        {
                            type = 'list',
                            id = 'store-purchase-items',
                            title = 'Available items',
                            layout = 'cards',
                            cardStyle = 'compact',
                            columns = 1,
                            searchable = true,
                            pageSize = 30,
                            searchPlaceholder = 'Search store items…',
                            items = cards,
                            empty = 'No ingredients are configured for this store.',
                        },
                    },
                },
            },
        }
    end

    Kora.nui.registerApp({
        id = appId,
        title = catalog.label or category.label,
        description = 'Employee ingredient pickup.',
        icon = 'store',
        layout = 'compact',
        placement = 'right',
        width = 520,
        navigation = navigation(catalog),
        onAction = function(actionId, context)
            if actionId ~= 'store:purchase' then
                return
            end
            local itemName = tostring(context and context.itemId or '')
            local values = type(context and context.value) == 'table' and context.value or {}
            local amount = tonumber(values.amount)
            if itemName == '' or not amount then
                return { notice = { tone = 'destructive', message = 'Enter a valid quantity.' } }
            end

            local ok, result = Kora.callback.trigger(
                'kora_jobcreator:server:purchaseStoreItem',
                business.id,
                category.id,
                itemName,
                amount
            )
            if not ok then
                return { notice = { tone = 'destructive', message = result or 'Could not complete that purchase.' } }
            end
            local refreshed = Kora.callback.trigger('kora_jobcreator:server:storeCatalog', business.id, category.id)
            return {
                update = type(refreshed) == 'table'
                        and { title = refreshed.label or category.label, navigation = navigation(refreshed) }
                    or nil,
                notice = { tone = 'success', message = result or 'Pickup complete.' },
            }
        end,
    })
    Kora.nui.openApp(appId)
end

---@param scope table
---@param blip table
local function addBlip(scope, blip)
    local handle = Kora.blips.create(vector3(blip.coords.x, blip.coords.y, blip.coords.z), {
        sprite = blip.sprite,
        color = blip.color,
        scale = blip.scale,
        display = blip.display,
        shortRange = blip.shortRange,
        category = blip.category,
        name = blip.name,
        info = blip.info
            or {
                title = blip.name or blip.category or 'Business',
                rows = {
                    { kind = 'wrappedText', value = 'Business services are available at this location.' },
                },
            },
    })
    if handle then
        scope.blips[#scope.blips + 1] = handle
    end
end

local builders = {}

function Business.setup(business, scope, index, module)
    local builder = builders[module.moduleType]
    if not builder then
        return
    end

    local entities = module.model and Business.spawn(business, scope, module) or {}
    if module.blip then
        addBlip(scope, module.blip)
    end

    local options = builder(business, scope, index, module, entities)
    if options and #options > 0 then
        Business.attach(business, scope, index, module, entities, options)
    end
end

builders.Zone = function(business, scope, index, module)
    for zoneIndex, zone in ipairs(module.zones or {}) do
        local membershipId = zoneOccupantId(index, zoneIndex)
        local points = {}
        for _, point in ipairs(zone.points) do
            points[#points + 1] = Client.vec3(point)
        end
        scope.zones[#scope.zones + 1] = Kora.zones.poly({
            points = points,
            thickness = zone.thickness,
            onEnter = function()
                Business.enterZone(business, membershipId)
            end,
            onExit = function()
                Business.leaveZone(business, membershipId)
            end,
            debug = Client.debug,
        })
    end
end

builders.Blip = function(_, scope, _, module)
    addBlip(scope, {
        coords = module.coords,
        sprite = module.sprite,
        color = module.color,
        display = module.display,
        scale = module.scale,
        shortRange = module.shortRange,
        category = module.category,
        name = module.name,
    })
end

builders.StaticEntity = function()
    return nil
end

local function openBossMenu(business)
    if not Client.isBoss(business) then
        return
    end
    if GetResourceState('kora_bossmenu') ~= 'started' then
        return Client.notify('The boss menu is unavailable.', 'error')
    end
    Kora.bridge.openBossMenu()
end

local function openPriceEditor(business, module)
    local catalog, err = Kora.callback.trigger('kora_jobcreator:server:tillPrices', module.id)
    if type(catalog) ~= 'table' then
        return Client.notify(err or 'Could not load sale prices.', 'error')
    end

    local appId = ('kora_jobcreator:prices:%s:%s'):format(business.id, module.id)
    local items = {}
    for _, item in ipairs(catalog.items) do
        items[item.name] = item
    end

    local function navigation()
        local rows = {}
        for _, item in ipairs(catalog.items) do
            rows[#rows + 1] = {
                id = item.name,
                label = item.label,
                description = item.price and ('$%d each'):format(item.price) or 'No price set',
                image = Client.itemImage(item.name),
                actions = {
                    {
                        id = 'price:set',
                        label = 'Set price',
                        icon = 'pencil',
                        variant = 'primary',
                        fields = {
                            {
                                id = 'price',
                                label = 'Price per item',
                                type = 'number',
                                required = true,
                                min = 1,
                                max = catalog.max,
                                wholeNumber = true,
                                default = item.price,
                            },
                        },
                    },
                },
            }
        end
        return {
            {
                id = 'prices',
                label = 'Sales Items',
                icon = 'tag',
                content = {
                    title = 'Sales Items',
                    description = 'Prices apply to customer charges and closed shops for this business.',
                    blocks = {
                        {
                            type = 'list',
                            id = 'sale-prices',
                            title = 'Item prices',
                            layout = 'grid',
                            cardStyle = 'compact',
                            columns = 3,
                            searchable = true,
                            pageSize = 24,
                            searchPlaceholder = 'Search sales items...',
                            items = rows,
                            empty = 'Add items on the business Sales Items page first.',
                        },
                    },
                },
            },
        }
    end

    Kora.nui.registerApp({
        id = appId,
        title = ('Adjust prices | %s'):format(catalog.label),
        icon = 'tag',
        layout = 'compact',
        placement = 'right',
        width = 920,
        height = 820,
        navigation = navigation(),
        onAction = function(actionId, context)
            if actionId ~= 'price:set' then
                return
            end
            local item = items[context and context.itemId or false]
            local values = type(context and context.value) == 'table' and context.value or {}
            local price = tonumber(values.price)
            if not item or not price then
                return { notice = { tone = 'destructive', message = 'Enter a valid price.' } }
            end

            local ok, message =
                Kora.callback.trigger('kora_jobcreator:server:setTillPrice', module.id, item.name, price)
            if not ok then
                return { notice = { tone = 'destructive', message = message or 'Could not save that price.' } }
            end
            item.price = math.floor(price)
            return { update = { navigation = navigation() }, notice = { tone = 'success', message = 'Price saved.' } }
        end,
    })
    Kora.nui.openApp(appId)
end

builders.BossMenu = function(business, _, _, module)
    return {
        {
            label = module.label,
            icon = module.icon or 'Briefcase',
            canInteract = function()
                return Client.isBoss(business)
            end,
            onSelect = function()
                openBossMenu(business)
            end,
        },
    }
end

builders.Stash = function(_, _, _, module)
    return {
        {
            label = module.label,
            icon = module.icon or 'Archive',
            onSelect = function()
                local ok, err = Kora.callback.trigger('kora_jobcreator:server:openStash', module.id)
                if not ok then
                    Client.notify(err or 'You cannot open that.', 'error')
                end
            end,
        },
    }
end

builders.POS = function(business, _, _, module)
    local options = {}

    if module.closedShop then
        options[#options + 1] = {
            label = 'Open Shop',
            icon = 'ShoppingCart',
            canInteract = function()
                local maximum = math.max(0, math.floor(tonumber(Config.MaxEmployeesForClosedShop) or 1))
                return (Client.staff[business.id] or 0) < maximum
            end,
            onSelect = runInThread(function()
                local catalog, err = Kora.callback.trigger('kora_jobcreator:server:openShop', module.id)
                if type(catalog) ~= 'table' then
                    return Client.notify(err or 'You cannot use this shop.', 'error')
                end
                Business.openCustomerShopApp(business, module, catalog)
            end),
        }

        options[#options + 1] = {
            label = 'Stock Shop',
            icon = 'PackagePlus',
            canInteract = function()
                return Client.worksFor(business)
            end,
            onSelect = runInThread(function()
                local catalog, err = Kora.callback.trigger('kora_jobcreator:server:openStock', module.id)
                if type(catalog) ~= 'table' then
                    return Client.notify(err or 'You cannot stock this shop.', 'error')
                end
                Business.openStockApp(business, module, catalog)
            end),
        }

        return options
    end

    options[#options + 1] = {
        label = 'Take a payment',
        icon = 'CreditCard',
        canInteract = function()
            return Client.worksFor(business)
        end,
        onSelect = function()
            KoraJobCreator.takePayment(nil, business.id, module.id)
        end,
    }

    options[#options + 1] = {
        label = 'Open boss menu',
        icon = 'Briefcase',
        canInteract = function()
            return Client.isBoss(business)
        end,
        onSelect = function()
            openBossMenu(business)
        end,
    }
    options[#options + 1] = {
        label = 'Adjust prices',
        icon = 'Tag',
        canInteract = function()
            return Client.isBoss(business)
        end,
        onSelect = function()
            openPriceEditor(business, module)
        end,
    }

    if module.panicButton then
        options[#options + 1] = {
            label = 'Panic button',
            icon = 'Siren',
            canInteract = function()
                return Client.worksFor(business)
            end,
            onSelect = function()
                local ok, err = Kora.callback.trigger('kora_jobcreator:server:panic', business.id, module.id)
                Client.notify(
                    ok and 'Silent alarm sent.' or (err or 'The alarm did not go through.'),
                    ok and 'success' or 'error'
                )
            end,
        }
    end

    return options
end

---Renders one bench's recipe list, with live ingredient counts.
---@param business table
---@param index integer
---@param module table
openCraftingMenu = function(business, index, module, category)
    local recipes, recipesErr =
        Kora.callback.trigger('kora_jobcreator:server:benchRecipes', business.id, index, category.id)
    if type(recipes) ~= 'table' then
        return Client.notify(recipesErr or 'Could not load this business’s recipes.', 'error')
    end
    local recipeMap = {}
    for _, recipe in ipairs(recipes) do
        if recipe.id ~= nil then
            recipeMap[tostring(recipe.id)] = recipe
        end
    end
    local inventory, items = Client.itemCounts(), {}
    for _, recipeId in ipairs(category.recipes or {}) do
        local recipe = recipeMap[tostring(recipeId)]
        if recipe then
            local parts, ready = {}, true
            for _, ingredient in ipairs(recipe.ingredients or {}) do
                local name = ingredient.item or ingredient.name
                local needed = math.max(math.floor(tonumber(ingredient.amount or ingredient.count) or 1), 1)
                local have = inventory[name] or 0
                if have < needed then
                    ready = false
                end
                parts[#parts + 1] = ('%s %d/%d'):format(Client.itemLabel(name), have, needed)
            end
            items[#items + 1] = {
                id = tostring(recipeId),
                label = recipe.label or tostring(recipeId),
                description = #parts > 0 and table.concat(parts, ', ') or 'No ingredients required',
                image = recipe.output and recipe.output.item and Client.itemImage(recipe.output.item),
                disabled = not ready,
            }
        end
    end

    if #items == 0 then
        return Client.notify('There is nothing to make here.', 'error')
    end

    local appId = ('kora_jobcreator:crafting:%s:%s:%s'):format(business.id, index, category.id)
    for _, item in ipairs(items) do
        item.actions = { { id = 'craft:' .. item.id, label = 'Craft', icon = 'hammer', closeBeforeAction = true } }
    end
    Kora.nui.registerApp({
        id = appId,
        title = category.label,
        description = ('Choose a %s recipe.'):format(category.label),
        icon = 'hammer',
        layout = 'compact',
        placement = 'right',
        width = 520,
        height = 700,
        navigation = {
            {
                id = 'recipes',
                label = category.label,
                icon = 'list',
                content = {
                    title = category.label,
                    description = 'Ingredient counts update each time you open the bench.',
                    blocks = {
                        {
                            type = 'list',
                            id = 'crafting-recipes',
                            layout = 'cards',
                            cardStyle = 'compact',
                            columns = 1,
                            imageFit = 'contain',
                            items = items,
                            empty = 'There is nothing to make here.',
                        },
                    },
                },
            },
        },
        onAction = function(actionId)
            local recipeId = actionId:match('^craft:(.+)$')
            local recipe = recipeId and recipeMap[recipeId]
            if not recipe then
                return
            end
            if recipe.time and recipe.time > 0 then
                local outputName = recipe.output and recipe.output.item or recipe.label or recipeId
                local outputItem = Kora.shared.get('items', outputName)
                local outputLabel = outputItem and outputItem.label or outputName
                if not Client.playProgress(recipe, ('Crafting %s'):format(outputLabel)) then
                    return
                end
            end
            local ok, message =
                Kora.callback.trigger('kora_jobcreator:server:craft', business.id, index, category.id, recipeId)
            Client.notify(message or (ok and 'Done.' or 'That did not work.'), ok and 'success' or 'error')
        end,
    })
    Kora.nui.openApp(appId)
end

builders.Crafting = function(business, scope, index, module)
    if module.crafters then
        for _, category in ipairs(module.crafters) do
            for locationIndex in ipairs(category.locations or {}) do
                Business.attachCraftingLocation(business, scope, index, module, category, locationIndex)
            end
        end
        return nil
    end

    -- A single anchored bench: one target on the module's own anchor, opening
    -- its flat recipe list as the `default` category.
    local category = { id = 'default', label = module.label, recipes = module.recipes }
    return {
        {
            label = module.label,
            icon = module.icon or 'Hammer',
            canInteract = function()
                return Client.job().name == business.job
            end,
            onSelect = function()
                openCraftingMenu(business, index, module, category)
            end,
        },
    }
end

builders.SalesItems = function(business, scope, _, module)
    for _, category in ipairs(module.stores or {}) do
        for locationIndex in ipairs(category.locations or {}) do
            Business.attachStoreLocation(business, scope, module, category, locationIndex)
        end
    end
end
