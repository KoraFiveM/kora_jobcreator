-- Server-side registration of a business's modules.
-- Only modules with a server half appear here: a stash to create, a shop and
-- its intake stash, a useable item to bind. Everything visual (zones, blips,
-- targets, props) is created by the client from the replicated definition.
-- Registration is idempotent by design, because it re-runs on every edit: a
-- business is re-registered whole rather than diffed, and kora_inventory returns
-- the existing inventory for an id it already knows rather than resetting it.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local State = KoraJobCreator.state
local Pos = KoraJobCreator.pos
local Crafting = KoraJobCreator.crafting

local Register = {}
KoraJobCreator.register = Register

---@type table<string, table> item name -> current business/module binding
local useables = {}
local nextPackage = 0

---@type table<string, table> stash id -> { businessId, module }
local stashes = {}

local handlers = {}

local function addStashBoundary(record, module)
    local points = module.zoneType and { module.coords } or module.coords or {}
    local distance = tonumber(module.distance) or 2.0
    record.locations = record.locations or {}
    if module.zoneType then
        record.locations[#record.locations + 1] = module
    else
        for _, point in ipairs(module.coords or {}) do
            record.locations[#record.locations + 1] = { coords = point, distance = distance }
        end
    end
    local inventoryDistance = distance
    -- kora_inventory receives a radius around each center. Expand it enough to
    -- cover the box, then enforce the exact rotated box plus range in callback.
    if module.zoneType == 'box' then
        local size = module.size or {}
        local x, y, z = tonumber(size.x) or 0, tonumber(size.y) or 0, tonumber(size.z) or 0
        inventoryDistance = distance + math.sqrt(x * x + y * y + z * z) / 2
    end
    for _, point in ipairs(points) do
        if type(point) == 'table' and point.x and point.y and point.z then
            local duplicate
            for _, existing in ipairs(record.coords) do
                if existing.x == point.x and existing.y == point.y and existing.z == point.z then
                    existing.distance = math.max(existing.distance or 0, inventoryDistance)
                    duplicate = true
                    break
                end
            end
            if not duplicate then
                record.coords[#record.coords + 1] = {
                    x = point.x,
                    y = point.y,
                    z = point.z,
                    w = point.w,
                    distance = inventoryDistance,
                }
            end
        end
    end
    record.distance = math.max(record.distance or 0, inventoryDistance)
end

handlers.Stash = function(business, module)
    local record = stashes[module.id]
    if record and record.businessId ~= business.id then
        Kora.logging.warn(
            'register.stash_id_conflict',
            'Stash id is used by more than one business; keeping the first',
            {
                stashId = module.id,
                keptBusinessId = record.businessId,
                rejectedBusinessId = business.id,
            }
        )
        return
    end
    if not record then
        record = { businessId = business.id, module = module, coords = {}, locations = {}, distance = 0 }
        stashes[module.id] = record
    elseif record.module.public ~= module.public then
        Kora.logging.warn(
            'register.stash_access_conflict',
            'Stash id has conflicting access across modules',
            { stashId = module.id }
        )
    end
    addStashBoundary(record, module)
    exports.kora_inventory:RegisterStash(
        module.id,
        record.module.label or business.label,
        record.module.slots,
        record.module.weight,
        false,
        record.module.public and nil or { [business.job] = 0 },
        record.coords,
        record.distance
    )
end

handlers.POS = Pos.register

handlers.UseableItem = function(business, module)
    -- A use handler is global to an item name, so binding the same item twice
    -- would leave the second registration shadowing the first with no warning.
    local item = module.item
    local binding = useables[item]
    local registered = exports.kora_inventory:getUseable(item)
    if (binding and binding.business) or (registered and registered.resource ~= GetCurrentResourceName()) then
        Kora.logging.warn(
            'register.item_handler_exists',
            'Item already has a use handler; it will not be rebound',
            { item = module.item, businessId = business.id }
        )
        return
    end
    if S.isSalesUseable(module) and not S.sellsItem(business, item) then
        Kora.logging.warn('register.useable_not_for_sale', 'Useable item is missing from Sales Items', {
            item = item,
            businessId = business.id,
        })
        return
    end

    binding = binding or {}
    if module.useType == 'package' then
        if not binding.packageId then
            nextPackage = nextPackage + 1
            binding.packageId = ('kora_jobcreator.package.%d'):format(nextPackage)
        end
        local ok, err = exports.kora_inventory:RegisterCraftRecipe(binding.packageId, {
            label = module.label,
            ingredients = { { item = item, amount = 1 } },
            outputs = module.contents,
        })
        if not ok then
            error(err or 'Could not register package contents.', 0)
        end
    end

    if not registered or not useables[item] then
        Crafting.registerUseable(business, module, binding)
    end
    binding.business, binding.module = business, module
    useables[item] = binding
end

---@param business table
function Register.removeBusiness(business)
    for _, binding in pairs(useables) do
        if binding.business and binding.business.id == business.id then
            if binding.module.useType == 'package' then
                exports.kora_inventory:RemoveCraftRecipe(binding.packageId)
            end
            binding.business, binding.module = nil, nil
        end
    end
    -- Rebuild this business's registry slice so moved modules replace their old
    -- coordinate policy and removed stashes fail closed. Inventory contents are
    -- retained by kora_inventory when an id is re-registered.
    for id, record in pairs(stashes) do
        if record.businessId == business.id then
            exports.kora_inventory:RegisterStash(
                id,
                record.module.label or business.label,
                record.module.slots,
                record.module.weight,
                false,
                record.module.public and nil or { [business.job] = 0 },
                {},
                record.distance
            )
            stashes[id] = nil
        end
    end
    Pos.resetBusiness(business.id)
end

---@param business table
function Register.business(business)
    Register.removeBusiness(business)

    for _, module in ipairs(business.modules) do
        local handler = handlers[module.moduleType]
        if handler then
            local ok, err = pcall(handler, business, module)
            if not ok then
                Kora.logging.error(
                    'register.module_failed',
                    'Could not register module',
                    { moduleType = module.moduleType, businessId = business.id, error = tostring(err) }
                )
            end
        end
    end
end

---kora_inventory already gates the stash on its own `groups`, so this is not the
---security boundary -- it exists so a player who cannot open a stash is told
---why instead of watching nothing happen.
Kora.callback.register('kora_jobcreator:server:openStash', function(src, stashId)
    local record = type(stashId) == 'string' and stashes[stashId] or nil
    if not record then
        return false, 'Unknown stash.'
    end
    local business = State.get(record.businessId)
    if not business then
        return false, 'Unknown business.'
    end
    if not record.module.public and not State.worksFor(src, business.job) then
        return false, 'You do not work here.'
    end
    if not State.nearModule(src, record) then
        return false, 'You are too far away from this stash.'
    end
    return exports.kora_inventory:stashOpen(src, stashId)
end, { rateLimit = { max = 10, window = 10000 } })
