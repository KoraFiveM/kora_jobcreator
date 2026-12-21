-- Point of sale: the customer-facing shelf, employee Appshell stocking,
-- pricing policy, and where the money from a sale ends up.
-- Stock itself is NOT stored by this resource. kora_inventory already owns a shop
-- inventory and persists it durably, so duplicating it here would create two
-- sources of truth for the same shelf. What this file owns is policy: which
-- items a till accepts, what they cost, who may open it, and the payout split.

KoraJobCreator = KoraJobCreator or {}

local State = KoraJobCreator.state
local Functions = KoraJobCreator.functions
local Logs = KoraJobCreator.logs
local Staff = KoraJobCreator.staff

local Pos = {}
KoraJobCreator.pos = Pos

---@type table<string, table> shopId -> { businessId, module }
local shops = {}
Pos.shops = shops

---@type table<string, table<string, integer>> shopId -> item -> remembered price
local remembered = {}
local businessPrices = {}
local savingPrices = {}
local DEFAULT_SALE_PRICE = 1

---@type table<string, true> shops with an intake in flight
local intaking = {}

---@type table<string, true> shops with a direct stock transfer in flight
local stocking = {}

-- Checkout and repricing also replace the inventory's shelf snapshot.
local writingShelf = {}

local function shelfBusy(shopId)
    return writingShelf[shopId] or stocking[shopId] or intaking[shopId]
end

local function withShelfWrite(shopId, callback)
    if shelfBusy(shopId) then
        return false, 'The shop is busy. Try again.'
    end
    writingShelf[shopId] = true
    local called, result, err = pcall(callback)
    writingShelf[shopId] = nil

    if not called then
        Kora.logging.error('pos.shelf_write_failed', 'Shop shelf operation failed unexpectedly', {
            shopId = shopId,
            error = tostring(result),
        })
        return false, 'The shop could not complete that request.'
    end
    return result, err
end

local function finiteNumber(value)
    local number = tonumber(value)
    if not number or number ~= number or number == math.huge or number == -math.huge then
        return nil
    end
    return number
end

local function wholeMoney(value)
    local number = finiteNumber(value)
    return number and math.tointeger(math.floor(number)) or nil
end

local function nonnegativePrice(value)
    local price = wholeMoney(value)
    if price and price >= 0 then
        return price
    end
end

local function bankingReady()
    return GetResourceState('kora_banking') == 'started'
end

local function closedShopHasCapacity(business)
    local maximum = math.max(0, math.floor(tonumber(Config.MaxEmployeesForClosedShop) or 1))
    return Staff.countFor(business.id) < maximum
end

---The stash goods are dropped into before they reach the shelf.
---@param shopId string
---@return string
local function stockId(shopId)
    return shopId .. '_stock'
end
Pos.stockId = stockId

---@param key any
---@return string|nil shopId
local function shopIdFromStockKey(key)
    if type(key) ~= 'string' then
        return nil
    end
    local id = key:match('^stash:(.+)_stock$')
    return id and shops[id] and id or nil
end

---Items whose price is fixed by a `Config.shopItems` list this till references.
---@param module table
---@return table<string, integer> fixed, boolean restricted
local function fixedPrices(module)
    -- `false` means "this till stocks the item but does not fix its price";
    -- `nil` means "this till does not stock it at all". Both are meaningful,
    -- which is why the absent case is never written as `false` by accident.
    local fixed, restricted = {}, false
    for _, listName in ipairs(module.items or {}) do
        local list = Config.shopItems[listName]
        if list then
            restricted = true
            for _, entry in ipairs(list) do
                local name = type(entry) == 'table' and entry.item or entry
                local price = type(entry) == 'table' and nonnegativePrice(entry.price) or nil
                if type(name) == 'string' then
                    fixed[name:lower()] = price or false
                end
            end
        else
            Kora.logging.warn(
                'pos.unknown_shop_list',
                'Till references an unknown shop-item list',
                { tillId = module.id, list = listName }
            )
        end
    end
    return fixed, restricted
end

function Pos.salesItems(business)
    for _, module in ipairs(business and business.modules or {}) do
        if module.moduleType == 'SalesItems' then
            return module.items or {}
        end
    end
    return {}
end

---New Sales Items get a saved price in the same transaction as the business edit.
function Pos.newSalePriceStatement(business, previous)
    local existing = {}
    for _, item in ipairs(Pos.salesItems(previous)) do
        existing[item] = true
    end

    local prices = businessPrices[business.id] or {}
    local items, params, values = {}, {}, {}
    for _, item in ipairs(Pos.salesItems(business)) do
        if not existing[item] and prices[item] == nil then
            items[#items + 1] = item
            params[#params + 1] = business.id
            params[#params + 1] = item
            params[#params + 1] = DEFAULT_SALE_PRICE
            values[#values + 1] = '(?,?,?)'
        end
    end
    if #items == 0 then
        return
    end
    return {
        sql = 'INSERT INTO `kora_jobcreator_sale_prices` (`business`,`item`,`price`) VALUES '
            .. table.concat(values, ',')
            .. ' ON DUPLICATE KEY UPDATE `price` = `price`',
        params = params,
    },
        items
end

function Pos.cacheDefaultSalePrices(businessId, items)
    local prices = businessPrices[businessId] or {}
    for _, item in ipairs(items) do
        if prices[item] == nil then
            prices[item] = DEFAULT_SALE_PRICE
        end
    end
    businessPrices[businessId] = prices
end

local function maxSalePrice()
    return math.min(Config.pos.maxPrice, Config.payment.maxAmount)
end

function Pos.salePrice(business, itemName)
    local prices = businessPrices[business.id]
    if prices and prices[itemName] then
        return prices[itemName]
    end

    for _, module in ipairs(business.modules or {}) do
        if module.moduleType == 'POS' then
            local record = shops[module.id]
            if record and record.businessId == business.id then
                local price = record.fixed[itemName]
                if type(price) == 'number' and price > 0 and price <= maxSalePrice() then
                    return price
                end
            end
        end
    end

    -- Existing Sales Items without a saved or configured price get the same
    -- default. Keep legacy pricing for shelf items outside the Sales Items list.
    for _, item in ipairs(Pos.salesItems(business)) do
        if item == itemName then
            return DEFAULT_SALE_PRICE
        end
    end
end

function Pos.salesPriceList(business)
    local definitions = Functions.sharedItems() or {}
    local rows = {}
    for _, item in ipairs(Pos.salesItems(business)) do
        local definition = definitions[item]
        rows[#rows + 1] = {
            name = item,
            label = definition and definition.label or item,
            price = Pos.salePrice(business, item),
        }
    end
    table.sort(rows, function(a, b)
        local left, right = a.label:lower(), b.label:lower()
        if left == right then
            return a.name < b.name
        end
        return left < right
    end)
    return rows
end

---@param shopId string
---@param itemName string
---@return integer|nil price, boolean isFixed
function Pos.priceFor(shopId, itemName)
    local record = shops[shopId]
    if not record then
        return nil, false
    end
    local business = State.get(record.businessId)
    local sharedPrice = business and Pos.salePrice(business, itemName)
    if sharedPrice then
        return sharedPrice, false
    end
    local fixed = record.fixed[itemName]
    if type(fixed) == 'number' then
        return fixed, true
    end
    local stored = remembered[shopId] and remembered[shopId][itemName]
    return stored, false
end

---@param shopId string
---@param itemName string
---@return boolean
function Pos.accepts(shopId, itemName)
    local record = shops[shopId]
    if not record then
        return false
    end
    -- A closed shop shelves exactly what the business sells: its Sales Items
    -- list, when it has one, is the whole policy.
    if record.module.closedShop then
        local business = State.get(record.businessId)
        for _, module in ipairs(business and business.modules or {}) do
            if module.moduleType == 'SalesItems' and #module.items > 0 then
                for _, name in ipairs(module.items) do
                    if name == itemName then
                        return true
                    end
                end
                return false
            end
        end
    end
    if not record.restricted then
        return true
    end
    return record.fixed[itemName] ~= nil
end

local function loadPrices()
    local rows, err = Kora.sql.query('SELECT `shop`, `item`, `price` FROM `kora_jobcreator_prices`')
    if err then
        return false, err
    end
    local shared, sharedErr = Kora.sql.query('SELECT `business`, `item`, `price` FROM `kora_jobcreator_sale_prices`')
    if sharedErr then
        return false, sharedErr
    end

    remembered, businessPrices = {}, {}
    for _, row in ipairs(rows or {}) do
        remembered[row.shop] = remembered[row.shop] or {}
        remembered[row.shop][row.item] = nonnegativePrice(row.price)
    end
    for _, row in ipairs(shared or {}) do
        local price = nonnegativePrice(row.price)
        if price and price > 0 and price <= maxSalePrice() then
            businessPrices[row.business] = businessPrices[row.business] or {}
            businessPrices[row.business][row.item] = price
        end
    end
    return true
end
Pos.loadPrices = loadPrices

local function businessAccount(job, create)
    if not bankingReady() then
        return nil, 'Business banking is unavailable.'
    end
    local banking = exports.kora_banking
    local account = banking:GetAccount(job)
    if not account and create then
        banking:CreateJobAccount(job, 0)
        account = banking:GetAccount(job)
        if not account then
            return nil, 'Could not open the business bank account.'
        end
    end
    if account and account.account_type ~= 'job' then
        return nil, 'That bank account is not a job account.'
    end
    return account
end

function Pos.balance(job)
    local account, err = businessAccount(job)
    if err then
        return nil, err
    end
    return account and wholeMoney(account.account_balance) or 0
end

---@param job string
---@param amount number
---@param reason string
---@return boolean ok, string|nil err
function Pos.credit(job, amount, reason)
    amount = wholeMoney(amount or 0)
    if not amount then
        return false, 'Invalid account amount.'
    end
    if amount <= 0 then
        return true
    end
    if not bankingReady() then
        return false, 'no business account resource is running'
    end
    ---@type KoraBossMenuLedgerExports
    return Kora.bridge.addSocietyMoney(job, amount, reason)
end

---@param job string
---@param amount number
---@param reason string
---@return boolean ok, string|nil err
function Pos.debit(job, amount, reason)
    amount = wholeMoney(amount or 0)
    if not amount then
        return false, 'Invalid account amount.'
    end
    if amount <= 0 then
        return true
    end
    if not bankingReady() then
        return false, 'no business account resource is running'
    end
    ---@type KoraBossMenuLedgerExports
    return Kora.bridge.removeSocietyMoney(job, amount, reason)
end

---@param businessId string
function Pos.resetBusiness(businessId)
    for id, record in pairs(shops) do
        if record.businessId == businessId then
            local business = State.get(businessId)
            exports.kora_inventory:RegisterStash(
                stockId(id),
                (record.module.label or (business and business.label) or id) .. ' Stock',
                record.module.stockSlots,
                Config.pos.stockWeight,
                false,
                business and { [business.job] = 0 } or {},
                {},
                record.distance
            )
            shops[id] = nil
        end
    end
end

---Two till modules may deliberately share one shop id (a row of registers).
---The first registration owns the policy; a later one that disagrees is a
---config mistake worth naming rather than silently resolving.
---@param business table
---@param module table
function Pos.register(business, module)
    local existing = shops[module.id]
    if existing then
        if existing.businessId ~= business.id then
            Kora.logging.warn('pos.till_id_conflict', 'Till id is used by more than one business; keeping the first', {
                tillId = module.id,
                keptBusinessId = existing.businessId,
                rejectedBusinessId = business.id,
            })
        elseif existing.module.commission ~= module.commission or existing.module.tax ~= module.tax then
            Kora.logging.warn(
                'pos.till_settings_conflict',
                'Till id has conflicting commission/tax across modules',
                { tillId = module.id }
            )
        end
    end

    if existing and existing.businessId ~= business.id then
        return
    end
    local record = existing
    if not record then
        local fixed, restricted = fixedPrices(module)
        record = {
            businessId = business.id,
            module = module,
            fixed = fixed,
            restricted = restricted,
            coords = {},
            locations = {},
            distance = 0,
        }
        shops[module.id] = record
    end
    Functions.addBoundary(record, module)
    if module.zoneType then
        record.locations[#record.locations + 1] = module
    else
        for _, point in ipairs(module.coords or {}) do
            record.locations[#record.locations + 1] = { coords = point, distance = module.distance }
        end
    end

    exports.kora_inventory:RegisterShop(module.id, {
        label = record.module.label or business.label,
        slots = record.module.shopSlots,
        maxWeight = Config.pos.shopWeight,
        currency = record.module.currency,
        coords = record.coords,
        distance = record.distance,
        -- The shelf persists in inventory, while all customer checkout is handled by Appshell.
        access = function()
            return false
        end,
    })

    -- Job-locked: the intake stash is where unsold company goods sit, so it is
    -- staff-only regardless of the till's own `public` flag.
    exports.kora_inventory:RegisterStash(
        stockId(module.id),
        (record.module.label or business.label) .. ' Stock',
        record.module.stockSlots,
        Config.pos.stockWeight,
        false,
        { [business.job] = 0 },
        record.coords,
        record.distance
    )
end

---@param shopId any
---@return table|nil record
function Pos.record(shopId)
    return type(shopId) == 'string' and shops[shopId] or nil
end

---@param shopId string
---@return table|nil business, table|nil module
function Pos.context(shopId)
    local record = shops[shopId]
    if not record then
        return nil
    end
    return State.get(record.businessId), record.module
end

local function sameInfo(a, b)
    a, b = a or {}, b or {}
    for key, value in pairs(a) do
        if b[key] ~= value then
            return false
        end
    end
    for key, value in pairs(b) do
        if a[key] ~= value then
            return false
        end
    end
    return true
end

local function stockerFor(item)
    local businessData = item and item.serverData and item.serverData.kora_jobcreator
    return type(businessData) == 'table' and businessData.stocker or nil
end

---@param items table
---@param name string
---@param info table
---@param price integer
---@param stocker string|nil
---@param slots integer
---@return integer|nil slot
local function slotFor(items, name, info, price, stocker, slots)
    for slot = 1, slots do
        local existing = items[slot]
        if
            existing
            and existing.name == name
            and existing.price == price
            and stockerFor(existing) == stocker
            and sameInfo(existing.info, info)
        then
            return slot
        end
    end
    for slot = 1, slots do
        if not items[slot] then
            return slot
        end
    end
    return nil
end

---Legacy intake-stash compatibility. Only items with a known shop price
---are transferred, and item metadata is not copied onto the shelf.
---@param src integer
---@param shopId string
function Pos.intake(src, shopId)
    local record = shops[shopId]
    if not record then
        return
    end
    local business, module = Pos.context(shopId)
    if not business then
        return
    end
    local allowed = State.employeeAt(src, business, record)
    if not allowed then
        return
    end
    -- Closing an inventory by disconnecting also fires sessionClosed. Do not
    -- process a stale player session.
    if not exports.kora_core:getPlayerData(src) or shelfBusy(shopId) then
        return
    end

    intaking[shopId] = true
    local staged = exports.kora_inventory:GetStashItems(stockId(shopId)) or {}
    if not next(staged) then
        intaking[shopId] = nil
        return
    end

    local remaining = exports.kora_inventory:GetStashItems(stockId(shopId)) or {}
    local shelf = exports.kora_inventory:GetShopItems(shopId) or {}
    local prices, rejected = {}, {}

    for _, item in pairs(remaining) do
        local name = item.name
        if prices[name] == nil and rejected[name] == nil then
            if not Pos.accepts(shopId, name) then
                rejected[name] = true
            else
                local price = Pos.priceFor(shopId, name)
                if price == nil then
                    for _, stocked in pairs(shelf) do
                        if stocked.name == name then
                            price = nonnegativePrice(stocked.price)
                            if price ~= nil then
                                break
                            end
                        end
                    end
                end
                if price ~= nil then
                    prices[name] = price
                else
                    rejected[name] = true
                end
            end
        end
    end

    -- No player prompt/yield occurs between the shelf snapshot and its write.
    local moved, commissionBase = {}, 0

    for slot, item in pairs(remaining) do
        local price = prices[item.name]
        if price then
            local target = slotFor(shelf, item.name, nil, price, nil, module.shopSlots)
            if target then
                local existing = shelf[target]
                shelf[target] = {
                    name = item.name,
                    amount = (existing and existing.amount or 0) + item.amount,
                    price = price,
                }
                remaining[slot] = nil
                moved[item.name] = (moved[item.name] or 0) + item.amount
                commissionBase = commissionBase + (price * item.amount)
            end
        end
    end

    if not next(moved) then
        intaking[shopId] = nil
        if next(rejected) then
            Kora.bridge.sendNotify(
                src,
                {
                    title = Config.notifyTitle,
                    message = 'Some items could not be stocked. Check accepted items and configured shop prices.',
                    type = 'error',
                }
            )
        end
        return
    end

    local ok, err = exports.kora_inventory:SetShopItems(shopId, shelf)
    if not ok then
        intaking[shopId] = nil
        Kora.bridge.sendNotify(src, { title = Config.notifyTitle, message = 'The shelf is full.', type = 'error' })
        Kora.logging.warn('pos.stock_failed', 'Could not stock shop', { shopId = shopId, error = tostring(err) })
        return
    end
    local cleared, clearErr = exports.kora_inventory:SetStashItems(stockId(shopId), remaining)
    if not cleared then
        -- The shelf already has the goods, so leaving them in the stash too
        -- would duplicate them. Nothing can undo the shelf write from here;
        -- say so loudly rather than letting it pass unnoticed.
        Kora.logging.error(
            'pos.intake_clear_failed',
            'Shop was stocked but its intake stash could not be cleared',
            { shopId = shopId, error = tostring(clearErr) }
        )
    end
    intaking[shopId] = nil

    local summary = {}
    for name, amount in pairs(moved) do
        summary[#summary + 1] = ('%dx %s'):format(amount, name)
    end
    table.sort(summary)

    Kora.bridge.sendNotify(src, {
        title = Config.notifyTitle,
        message = ('Stocked %s.'):format(table.concat(summary, ', ')),
        type = 'success',
    })

    if next(rejected) then
        Kora.bridge.sendNotify(
            src,
            {
                title = Config.notifyTitle,
                message = 'Some items were left behind because the till does not accept them or has no shop price configured.',
                type = 'warning',
            }
        )
    end

    Logs.record(business, {
        category = 'stock',
        src = src,
        webhook = module.webhook,
        message = ('Stocked %s into %s.'):format(table.concat(summary, ', '), module.label or shopId),
        fields = {
            { name = 'Retail value', value = ('$%d'):format(commissionBase), inline = true },
        },
    })
end

---Legacy stash closure handler; the current Stock Shop flow uses Appshell.
AddEventHandler('kora_inventory:server:sessionClosed', function(src, session)
    if source ~= 0 or GetInvokingResource() ~= 'kora_inventory' then
        return
    end
    if not Kora.util.isInteger(src) or src < 1 or type(session) ~= 'table' then
        return
    end
    local shopId = shopIdFromStockKey(session and session.secondary)
    if not shopId then
        return
    end
    CreateThread(function()
        Pos.intake(src, shopId)
    end)
end)

---Instant feedback at drag time for an item the till will never accept, so an
---employee is not left wondering why it stayed in the stash.
exports.kora_inventory:RegisterHook('swapItems', function(payload)
    if GetInvokingResource() ~= 'kora_inventory' or type(payload) ~= 'table' then
        return
    end
    if type(payload.toInventory) ~= 'string' or type(payload.itemName) ~= 'string' then
        return
    end
    local shopId = shopIdFromStockKey(payload.toInventory)
    if not shopId then
        return
    end
    if Pos.accepts(shopId, payload.itemName) then
        return
    end
    return false
end, { typeFilter = { stash = true } })

---Credit and log sales after the customer has received the purchased items.
local function settleSale(src, business, module, details)
    local gross = nonnegativePrice(details.price) or 0
    -- A closed shop sells while nobody is working, so it pays no sold-stock
    -- commission; `Config.ClosedShop` of the sale is withheld instead.
    local closed = module.closedShop == true
    local rate = closed and (tonumber(Config.ClosedShop) or 0) * 100 or module.tax
    rate = math.min(math.max(rate, 0), 100)
    local tax = math.floor(gross * (rate / 100))
    local net = gross - tax

    local ok, err = Pos.credit(business.job, net, 'till sale')
    if not ok then
        Kora.logging.warn(
            'pos.sale_credit_failed',
            'Could not credit the job account for a sale',
            { job = business.job, error = tostring(err) }
        )
    end

    -- Commission is released only after kora_inventory has committed payment,
    -- stock removal and item delivery. Attribution is server-only data attached
    -- at intake, never an employee-supplied price or a client field.
    local commission = 0
    local attribution = details.serverData and details.serverData.kora_jobcreator
    if
        ok
        and not closed
        and type(attribution) == 'table'
        and attribution.business == business.id
        and attribution.shop == details.shop
        and type(attribution.stocker) == 'string'
    then
        local requested = math.min(math.floor(gross * (module.commission / 100)), net)
        local employee = requested > 0 and exports.kora_core:getPlayerByCitizenId(attribution.stocker) or nil
        if employee then
            local debited = Pos.debit(business.job, requested, 'sold-stock commission')
            if debited then
                local paid =
                    exports.kora_core:addMoney(employee.source, 'bank', requested, 'kora_jobcreator-sale-commission')
                if paid then
                    commission = requested
                    Kora.bridge.sendNotify(employee.source, {
                        title = Config.notifyTitle,
                        message = ('Stock commission: $%d'):format(commission),
                        type = 'success',
                    })
                else
                    Pos.credit(business.job, requested, 'failed commission rollback')
                end
            end
        end
    end
    local toBusiness = net - commission

    Logs.record(business, {
        category = 'sale',
        src = src,
        amount = toBusiness,
        webhook = module.webhook,
        message = ('Sold %dx %s for $%d.'):format(details.amount or 1, details.item or '?', gross),
        fields = {
            { name = closed and 'Withheld' or 'Tax', value = ('$%d'):format(tax), inline = true },
            { name = 'Commission', value = ('$%d'):format(commission), inline = true },
            { name = 'To business', value = ('$%d'):format(toBusiness), inline = true },
        },
    })
end

AddEventHandler('kora_inventory:server:audit', function(action, src, details)
    if source ~= 0 or GetInvokingResource() ~= 'kora_inventory' then
        return
    end
    if action ~= 'purchase' or type(details) ~= 'table' then
        return
    end
    if
        not Kora.util.isInteger(src)
        or src < 1
        or type(details.shop) ~= 'string'
        or type(details.item) ~= 'string'
        or details.item == ''
        or not Kora.util.isInteger(details.amount)
        or details.amount < 1
        or not Kora.util.isFiniteNumber(details.price)
        or details.price < 0
    then
        return
    end
    local business, module = Pos.context(details.shop)
    if business then
        settleSale(src, business, module, details)
    end
end)

local function tillContext(src, shopId, requireBoss)
    local record = type(shopId) == 'string' and shops[shopId] or nil
    if not record then
        return nil, nil, 'Unknown till.'
    end
    local business = State.get(record.businessId)
    if not business then
        return nil, nil, 'Unknown business.'
    end
    if requireBoss then
        if record.module.closedShop then
            return nil, nil, 'Use a staffed till to adjust prices.'
        end
        if not State.isBoss(src, business.job) then
            return nil, nil, 'Only a boss of this job can adjust prices.'
        end
    end
    local allowed, accessErr = State.employeeAt(src, business, record)
    if not allowed then
        return nil, nil, accessErr
    end
    return business, record.module
end

local function customerShopContext(src, shopId)
    local record = type(shopId) == 'string' and shops[shopId] or nil
    if not record then
        return nil, nil, 'Unknown shop.'
    end
    if not record.module.closedShop then
        return nil, nil, 'A member of staff will serve you.'
    end

    local business = State.get(record.businessId)
    if not business then
        return nil, nil, 'This business is closed.'
    end
    if not closedShopHasCapacity(business) then
        return nil, nil, 'There are too many employees in the business to open the shop.'
    end
    if not State.nearModule(src, record) then
        return nil, nil, 'You are too far away from this shop.'
    end

    return record, business
end

local function shelfGroups(shelf)
    local groups = {}
    for key, item in pairs(shelf) do
        local slot = math.tointeger(tonumber(key) or 0)
        local amount = type(item) == 'table' and math.tointeger(tonumber(item.amount) or 0)
        if slot and slot > 0 and amount and amount > 0 and type(item.name) == 'string' then
            local group = groups[item.name] or { amount = 0, slots = {} }
            group.amount = group.amount + amount
            group.slots[#group.slots + 1] = { key = key, slot = slot, item = item, amount = amount }
            groups[item.name] = group
        end
    end
    for _, group in pairs(groups) do
        table.sort(group.slots, function(a, b)
            return a.slot < b.slot
        end)
    end
    return groups
end

local function customerPrice(shopId, itemName, group)
    return Pos.priceFor(shopId, itemName) or nonnegativePrice(group.slots[1].item.price or 0)
end

local function customerShopCatalog(src, shopId)
    local record, business, err = customerShopContext(src, shopId)
    if not record then
        return nil, err
    end

    local stock, stockErr = exports.kora_inventory:GetShopItems(shopId)
    if type(stock) ~= 'table' then
        return nil, stockErr or 'Could not load this shop.'
    end

    local items = {}
    for name, group in pairs(shelfGroups(stock)) do
        local price = customerPrice(shopId, name, group)
        if price then
            local definition = Kora.shared.get('items', name)
            items[#items + 1] = {
                name = name,
                label = (definition and definition.label) or name,
                amount = group.amount,
                price = price,
            }
        end
    end
    table.sort(items, function(a, b)
        local left, right = a.label:lower(), b.label:lower()
        if left == right then
            return a.name < b.name
        end
        return left < right
    end)

    return {
        shopId = shopId,
        label = record.module.label or business.label,
        items = items,
    }
end

Kora.callback.register('kora_jobcreator:server:openShop', customerShopCatalog, {
    rateLimit = { max = 10, window = 10000 },
})

local function purchaseShelfItem(src, shopId, itemName, amount, account, shownPrice)
    local record, business, accessErr = customerShopContext(src, shopId)
    if not record then
        return false, accessErr
    end

    local shelf, shelfErr = exports.kora_inventory:GetShopItems(shopId)
    if type(shelf) ~= 'table' then
        return false, shelfErr or 'Could not read the shop shelf.'
    end
    local group = shelfGroups(shelf)[itemName]
    if not group or group.amount < amount then
        return false, 'That quantity is no longer in stock.'
    end

    local price = customerPrice(shopId, itemName, group)
    if not price or price ~= shownPrice then
        return false, 'That price changed. Review the updated shop before buying.'
    end
    if price > math.maxinteger // amount then
        return false, 'The purchase total is too large.'
    end

    local total, remaining = price * amount, amount
    for _, row in ipairs(group.slots) do
        if remaining == 0 then
            break
        end
        local take = math.min(remaining, row.amount)
        row.item.amount = row.amount - take
        shelf[row.key] = row.item.amount > 0 and row.item or nil
        remaining = remaining - take
    end
    local reserved, reserveErr = exports.kora_inventory:SetShopItems(shopId, shelf)
    if not reserved then
        return false, reserveErr or 'Could not reserve that item.'
    end

    local purchased, purchaseErr =
        Functions.purchaseFromAccount(src, itemName, amount, account, total, 'kora_jobcreator-closed-shop')
    if not purchased then
        for _, row in ipairs(group.slots) do
            row.item.amount = row.amount
            shelf[row.key] = row.item
        end
        local called, restored, restoreErr = pcall(function()
            return exports.kora_inventory:SetShopItems(shopId, shelf)
        end)
        if not called or not restored then
            Kora.logging.error('pos.shelf_restore_failed', 'Could not return reserved stock to the shop', {
                shopId = shopId,
                item = itemName,
                amount = amount,
                error = tostring(restoreErr or restored),
            })
        end
        return false, purchaseErr
    end

    local settled, saleErr = pcall(settleSale, src, business, record.module, {
        shop = shopId,
        item = itemName,
        amount = amount,
        price = total,
    })
    if not settled then
        Kora.logging.error('pos.sale_settlement_failed', 'Could not settle a completed shop purchase', {
            shopId = shopId,
            playerId = src,
            error = tostring(saleErr),
        })
    end
    return true, 'Purchase complete.'
end

Kora.callback.register('kora_jobcreator:server:purchaseShopItem', function(src, shopId, item, amount, account, price)
    if type(shopId) ~= 'string' or not shops[shopId] then
        return false, 'Unknown shop.'
    end

    amount = math.tointeger(finiteNumber(amount) or 0)
    if type(item) ~= 'string' or not amount or amount < 1 then
        return false, 'Choose a valid item and quantity.'
    end
    if account ~= 'cash' and account ~= 'bank' then
        return false, 'Choose cash or card.'
    end

    return withShelfWrite(shopId, function()
        return purchaseShelfItem(src, shopId, item, amount, account, price)
    end)
end, { rateLimit = { max = 20, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:openStock', function(src, shopId)
    local business, module, err = tillContext(src, shopId)
    if err then
        return nil, err
    end
    if not module.closedShop then
        return nil, 'Only a closed shop can be stocked.'
    end

    local inventory = exports.kora_inventory:GetInventory(src) or {}
    local shelf = exports.kora_inventory:GetShopItems(shopId) or {}
    local shelfPrices = {}
    for _, stocked in pairs(shelf) do
        if type(stocked.name) == 'string' and shelfPrices[stocked.name] == nil then
            shelfPrices[stocked.name] = nonnegativePrice(stocked.price)
        end
    end

    local items = {}
    for slot, item in pairs(inventory) do
        local inventorySlot = type(item) == 'table' and (tonumber(item.slot) or tonumber(slot)) or nil
        if
            inventorySlot
            and inventorySlot > 0
            and type(item.name) == 'string'
            and (tonumber(item.amount) or 0) > 0
            and Pos.accepts(shopId, item.name)
        then
            local definition = Kora.shared.get('items', item.name)
            local price = Pos.priceFor(shopId, item.name)
            if price == nil then
                price = shelfPrices[item.name]
            end
            items[#items + 1] = {
                slot = inventorySlot,
                name = item.name,
                label = item.label or (definition and definition.label) or item.name,
                amount = math.floor(tonumber(item.amount) or 0),
                price = price,
            }
        end
    end
    table.sort(items, function(a, b)
        local left, right = (a.label or a.name):lower(), (b.label or b.name):lower()
        if left == right then
            return a.slot < b.slot
        end
        return left < right
    end)

    return {
        shopId = shopId,
        label = module.label or business.label,
        items = items,
    }
end, { rateLimit = { max = 10, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:stockItem', function(src, shopId, slot, amount)
    local business, module, err = tillContext(src, shopId)
    if err then
        return false, err
    end
    if not module.closedShop then
        return false, 'Only a closed shop can be stocked.'
    end
    if shelfBusy(shopId) then
        return false, 'The shop is busy. Try again.'
    end

    slot = finiteNumber(slot)
    amount = finiteNumber(amount)
    if not slot or slot < 1 or slot ~= math.floor(slot) or not amount or amount < 1 or amount ~= math.floor(amount) then
        return false, 'Enter a valid item and whole-number quantity.'
    end

    stocking[shopId] = true
    local function finish(ok, message)
        stocking[shopId] = nil
        return ok, message
    end

    local item = exports.kora_inventory:GetItemBySlot(src, slot)
    if type(item) ~= 'table' or type(item.name) ~= 'string' or amount > (tonumber(item.amount) or 0) then
        return finish(false, 'That item or quantity is no longer available in your inventory.')
    end
    if not Pos.accepts(shopId, item.name) then
        return finish(false, 'This shop does not sell that item.')
    end

    local price = Pos.priceFor(shopId, item.name)
    local shelf, shelfErr = exports.kora_inventory:GetShopItems(shopId)
    if type(shelf) ~= 'table' then
        return finish(false, shelfErr or 'Could not read the shop shelf.')
    end
    if price == nil then
        for _, stocked in pairs(shelf) do
            if stocked.name == item.name then
                price = nonnegativePrice(stocked.price)
                if price ~= nil then
                    break
                end
            end
        end
    end
    if price == nil then
        return finish(
            false,
            'This item has no shop price configured. Ask a manager to configure its price before stocking it.'
        )
    end

    local group = shelfGroups(shelf)[item.name]
    local targetSlot = group and group.slots[1].key
        or slotFor(shelf, item.name, nil, price, nil, module.shopSlots or Config.pos.shopSlots)
    if not targetSlot then
        return finish(false, 'The shop shelf is full.')
    end
    local existing = shelf[targetSlot]
    shelf[targetSlot] = {
        name = item.name,
        amount = (existing and existing.amount or 0) + amount,
        price = price,
    }

    local currentItem = exports.kora_inventory:GetItemBySlot(src, slot)
    if
        type(currentItem) ~= 'table'
        or currentItem.name ~= item.name
        or amount > (tonumber(currentItem.amount) or 0)
    then
        return finish(false, 'That inventory stack changed. Refresh the stock list and try again.')
    end

    local removed, removeErr = exports.kora_inventory:RemoveItem(src, item.name, amount, slot, 'closed-shop-stock')
    if not removed then
        return finish(false, removeErr or 'Could not remove that item from your inventory.')
    end

    local saved, saveErr = exports.kora_inventory:SetShopItems(shopId, shelf)
    if not saved then
        local restored, restoreErr =
            exports.kora_inventory:AddItem(src, item.name, amount, slot, item.info, 'closed-shop-stock-rollback')
        if not restored then
            Kora.logging.error('pos.stock_rollback_failed', 'Stock shelf write and inventory rollback both failed', {
                shopId = shopId,
                player = src,
                item = item.name,
                amount = amount,
                shelfError = tostring(saveErr),
                restoreError = tostring(restoreErr),
            })
            return finish(
                false,
                'The shelf rejected the stock and your item could not be restored. Contact an administrator.'
            )
        end
        return finish(false, saveErr or 'Could not add that item to the shop shelf.')
    end

    local detail = ('Deposited %dx %s into %s.'):format(amount, item.label or item.name, module.label or shopId)
    stocking[shopId] = nil
    Logs.record(business, {
        category = 'stock',
        src = src,
        amount = price * amount,
        webhook = module.webhook,
        message = detail,
        fields = {
            { name = 'Retail value', value = ('$%d'):format(price * amount), inline = true },
            { name = 'Unit price', value = ('$%d'):format(price), inline = true },
        },
    })

    return true, detail
end, { rateLimit = { max = 20, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:tillPrices', function(src, shopId)
    local business, _, err = tillContext(src, shopId, true)
    if not business then
        return nil, err
    end
    return { label = business.label, max = maxSalePrice(), items = Pos.salesPriceList(business) }
end, { rateLimit = { max = 10, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:setTillPrice', function(src, shopId, item, price)
    local business, module, err = tillContext(src, shopId, true)
    if not business then
        return false, err
    end

    price = wholeMoney(price)
    if not price or price < 1 or price > maxSalePrice() then
        return false, 'That price is out of range.'
    end
    local allowed = false
    for _, name in ipairs(Pos.salesItems(business)) do
        if name == item then
            allowed = true
            break
        end
    end
    if not allowed then
        return false, 'That item is not on this business’s Sales Items list.'
    end
    if savingPrices[business.id] then
        return false, 'A price is already being saved. Try again.'
    end

    savingPrices[business.id] = true
    local called, result, writeErr = pcall(function()
        return Kora.sql.execute(
            [[INSERT INTO `kora_jobcreator_sale_prices` (`business`,`item`,`price`) VALUES (?,?,?)
            ON DUPLICATE KEY UPDATE `price` = VALUES(`price`)]],
            { business.id, item, price }
        )
    end)
    savingPrices[business.id] = nil
    if not called or writeErr or result == nil or result == false then
        Kora.logging.error('pos.price_save_failed', 'Could not persist a business price', {
            businessId = business.id,
            item = item,
            error = tostring(writeErr or result),
        })
        return false, 'Could not save that price.'
    end

    businessPrices[business.id] = businessPrices[business.id] or {}
    businessPrices[business.id][item] = price
    Logs.record(business, {
        category = 'admin',
        src = src,
        amount = price,
        webhook = module.webhook,
        message = ('Set the business price of %s to $%d.'):format(item, price),
    })
    return true
end, { rateLimit = { max = 20, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:panic', function(src, businessId, shopId)
    local record = shops[shopId]
    local business = State.get(businessId)
    if not business or not record or record.businessId ~= business.id then
        return false, 'Unknown till.'
    end
    if not record.module.panicButton then
        return false, 'This till has no panic button.'
    end
    local allowed, accessErr = State.employeeAt(src, business, record, true)
    if not allowed then
        return false, accessErr
    end

    if GetResourceState('kora_dispatch') ~= 'started' then
        return false, 'No dispatch service is available.'
    end

    local playerCoords = GetEntityCoords(GetPlayerPed(src))
    local anchor, bestDistance
    for _, point in ipairs(record.coords) do
        local x, y, z = playerCoords.x - point.x, playerCoords.y - point.y, playerCoords.z - point.z
        local distance = x * x + y * y + z * z
        if not bestDistance or distance < bestDistance then
            anchor, bestDistance = point, distance
        end
    end
    local coords = anchor and vector3(anchor.x, anchor.y, anchor.z) or GetEntityCoords(GetPlayerPed(src))

    local callId, recipients = exports.kora_dispatch:createCall({
        jobTypes = Config.panic.jobTypes,
        code = Config.panic.code,
        priority = Config.panic.priority,
        icon = Config.panic.icon,
        title = ('Panic alarm: %s'):format(business.label),
        message = ('A silent alarm was triggered at %s.'):format(business.label),
        coords = coords,
        data = { business = business.id, job = business.job },
    })
    if not callId then
        return false, recipients or 'Dispatch refused the call.'
    end

    Logs.record(business, {
        category = 'panic',
        src = src,
        webhook = record.module.webhook,
        message = ('Panic alarm triggered at %s.'):format(record.module.label or shopId),
    })
    return true, recipients
end, { rateLimit = { max = 3, window = 30000 } })
