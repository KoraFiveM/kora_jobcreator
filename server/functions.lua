-- Server-side utilities shared by persistence and registration modules.

KoraJobCreator = KoraJobCreator or {}

local Functions = {}
KoraJobCreator.functions = Functions

---@generic T
---@param value T
---@return T copy
function Functions.copy(value)
    return json.decode(json.encode(value))
end

---Merge a module's usable coordinates into a shared inventory boundary.
---@param record table
---@param module table
function Functions.addBoundary(record, module)
    local coords, distance = KoraJobCreator.state.moduleBoundary(module)
    for _, point in ipairs(coords) do
        local duplicate = false
        for _, existing in ipairs(record.coords) do
            if existing.x == point.x and existing.y == point.y and existing.z == point.z then
                existing.distance = math.max(existing.distance or 0, distance)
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
                distance = distance,
            }
        end
    end
    record.distance = math.max(record.distance or 0, distance)
end

---Read the shared item registry, returning nil when kora_core is unavailable.
---@return table|nil
function Functions.sharedItems()
    local ok, items = pcall(function()
        return exports.kora_core:getShared('items')
    end)
    if ok and type(items) == 'table' then
        return items
    end
end

---Charge a player account and deliver the purchase using the Stores transaction.
function Functions.purchaseFromAccount(src, item, amount, account, total, reason)
    local request = {
        reason = reason,
        items = { add = { { item = item, amount = amount } } },
    }
    if total > 0 then
        request.money = { remove = { { account = account, amount = total } } }
    end

    local called, ok, err = pcall(function()
        return exports.kora_core:transaction(src, request)
    end)
    if not called then
        Kora.logging.error('shops.payment_failed', 'Player purchase transaction failed unexpectedly', {
            playerId = src,
            reason = reason,
            error = tostring(ok),
        })
        return false, 'Checkout is unavailable.'
    end
    if not ok then
        return false, err or 'Could not complete the purchase.'
    end
    return true
end
