-- Covers legacy sale settlement, boss pricing, and grouped customer checkout.
local H = dofile('.workspace/test/harness.lua')

local business = { id = 'burgershot', label = 'Burger Shot', job = 'burgershot' }
local accountOps, employeePayments, logEntries = {}, {}, {}
local stashReads = 0
local shelfWritten
local callbacks, purchases = {}, {}
local staffCount = 0
local canPay = true
local nearShop = true
local boss = true
local savedPrices = {}

KoraJobCreator = {
    state = {
        get = function(id) return id == business.id and business or nil end,
        worksFor = function() return true end,
        employeeAt = function() return nearShop, 'Too far away.' end,
        isBoss = function() return boss end,
        playerJob = function() return { name = business.job } end,
        nearModule = function() return nearShop end,
        moduleBoundary = function(module) return { module.coords }, module.distance end,
    },
    logs = { record = function(_, entry) logEntries[#logEntries + 1] = entry end },
    staff = { countFor = function() return staffCount end },
}
Config = {
    shopItems = { burgershot = { { item = 'burger', price = 100 } } },
    pos = { shopWeight = 10000, stockWeight = 10000, maxPrice = 1000 },
    payment = { maxAmount = 1000 },
    MaxEmployeesForClosedShop = 2,
    ClosedShop = 0.05,
    notifyTitle = 'Business',
}

local events = {}
AddEventHandler = function(name, callback) events[name] = callback end
CreateThread = function(callback) callback() end
GetResourceState = function() return 'started' end
GetPlayerPed = function() return 1 end
GetEntityCoords = function() return { x = 0, y = 0, z = 0 } end
vector3 = function(x, y, z) return { x = x, y = y, z = z } end

exports = {
    kora_inventory = {
        RegisterShop = function() return true end,
        RegisterStash = function() return true end,
        RegisterHook = function() return true end,
        GetStashItems = function()
            stashReads = stashReads + 1
            if stashReads <= 2 then
                return { [1] = { name = 'burger', label = 'Burger', amount = 2, info = {} } }
            end
            return {}
        end,
        GetShopItems = function()
            local copy = {}
            for slot, item in pairs(shelfWritten or {}) do
                local row = {}
                for key, value in pairs(item) do row[key] = value end
                copy[slot] = row
            end
            return copy
        end,
        SetShopItems = function(_, _, items) shelfWritten = items; return true end,
        SetStashItems = function() return true end,
    },
    kora_core = {
        getShared = function() return { burger = { label = 'Burger' }, fries = { label = 'Fries' } } end,
        transaction = function(_, _, request)
            purchases[#purchases + 1] = request
            return canPay, canPay and nil or 'insufficient funds'
        end,
        getPlayerData = function() return { citizenid = 'CID-STOCKER' } end,
        getPlayerByCitizenId = function(_, citizenid)
            return citizenid == 'CID-STOCKER' and { source = 41 } or nil
        end,
        addMoney = function(_, src, account, amount, reason)
            employeePayments[#employeePayments + 1] = { src = src, account = account, amount = amount, reason = reason }
            return true
        end,
    },
    kora_bossmenu = {
        addBusinessMoney = function(_, job, amount, reason)
            accountOps[#accountOps + 1] = { action = 'credit', job = job, amount = amount, reason = reason }
            return true
        end,
        removeBusinessMoney = function(_, job, amount, reason)
            accountOps[#accountOps + 1] = { action = 'debit', job = job, amount = amount, reason = reason }
            return true
        end,
    },
}
Kora = {
    sql = {
        query = function(sql)
            return sql:find('sale_prices', 1, true) and savedPrices or {}
        end,
        execute = function(_, args)
            savedPrices[1] = { business = args[1], item = args[2], price = args[3] }
            return 1
        end,
    },
    shared = { get = function(_, name) return { label = name } end },
    callback = {
        register = function(name, handler) callbacks[name] = handler end,
        trigger = function() return nil end,
    },
    bridge = {
        sendNotify = function() end,
        addSocietyMoney = function(...) return exports.kora_bossmenu:addBusinessMoney(...) end,
        removeSocietyMoney = function(...) return exports.kora_bossmenu:removeBusinessMoney(...) end,
    },
}

dofile('server/functions.lua')
dofile('server/pos.lua')
local Pos = KoraJobCreator.pos
local module = {
    moduleType = 'POS', id = 'front_till', label = 'Front Till', items = { 'burgershot' },
    commission = 10, tax = 10, shopSlots = 10, stockSlots = 10,
    currency = 'cash', coords = { x = 0, y = 0, z = 0 }, distance = 2,
}
business.modules = { module, { moduleType = 'SalesItems', items = { 'burger', 'fries' } } }
Pos.register(business, module)

Pos.intake(41, module.id)
H.equal(#accountOps, 0, 'stock intake does not credit or debit money')
H.equal(#employeePayments, 0, 'stock intake pays no employee commission')
H.equal(shelfWritten[1].serverData.kora_jobcreator.stocker, 'CID-STOCKER', 'stock carries server-only attribution')

events['kora_inventory:server:audit']('purchase', 99, {
    shop = module.id, item = 'burger', amount = 1, price = 100,
    serverData = shelfWritten[1].serverData,
})
H.equal(accountOps[1].action, 'credit', 'committed sale revenue reaches the business first')
H.equal(accountOps[1].amount, 90, 'business is credited sale revenue after tax')
H.equal(accountOps[2].action, 'debit', 'commission is released only after sale credit')
H.equal(accountOps[2].amount, 10, 'commission uses the committed sale amount')
H.equal(employeePayments[1].src, 41, 'the authoritative stocker receives the commission')
H.equal(employeePayments[1].account, 'bank', 'sold-stock commission uses a durable player account')
H.equal(logEntries[#logEntries].amount, 80, 'sale log records the post-commission business share')

local shop = {
    id = 'customer_shop', label = 'Shop', items = { 'burgershot' },
    closedShop = true, shopSlots = 10, stockSlots = 10, coords = { x = 0, y = 0, z = 0 }, distance = 2,
}
Pos.register(business, shop)
shelfWritten = {
    [1] = { name = 'burger', amount = 1, price = 100 },
    [3] = { name = 'burger', amount = 1, price = 120 },
}
local editPrice = callbacks['kora_jobcreator:server:setTillPrice']
local listPrices = callbacks['kora_jobcreator:server:tillPrices']
local customerCatalog = callbacks['kora_jobcreator:server:openShop']

H.equal(#listPrices(41, module.id).items, 2, 'price editor lists every Sales Item including unstocked items')
boss = false
H.equal(editPrice(41, module.id, 'burger', 200), false, 'regular employees cannot change prices')
boss = true
nearShop = false
H.equal(editPrice(41, module.id, 'burger', 200), false, 'a boss must be near the staffed till')
nearShop = true
H.equal(editPrice(41, module.id, 'unlisted', 200), false, 'boss prices must belong to the Sales Items list')
H.equal(editPrice(41, module.id, 'burger', 200), true, 'a boss can override the configured default')
H.equal(savedPrices[1].price, 200, 'boss price is saved')
H.equal(Pos.loadPrices(), true, 'persisted prices reload')

dofile('server/payment.lua')
local saleCatalog = callbacks['kora_jobcreator:server:saleCatalog']
H.equal(saleCatalog(41, business.id, module.id)[1].price, 200, 'staffed checkout uses the saved price')
local requestPayment = callbacks['kora_jobcreator:server:requestPayment']
local saleOk = requestPayment(41, 41, business.id, module.id, { { item = 'burger', amount = 1, unitPrice = 100 } })
H.equal(saleOk, false, 'staffed checkout rejects an old price')
local catalog = customerCatalog(99, shop.id)
H.equal(#catalog.items, 1, 'duplicate stacks appear as one listing')
H.equal(catalog.items[1].amount, 2, 'the listing shows the combined quantity')
H.equal(catalog.items[1].price, 200, 'customer checkout uses the same saved price')
local checkout = callbacks['kora_jobcreator:server:purchaseShopItem']

nearShop = false
H.equal(checkout(99, shop.id, 'burger', 1, 'bank', 200), false, 'checkout requires proximity')
nearShop = true
staffCount = 2
H.equal(checkout(99, shop.id, 'burger', 1, 'bank', 200), false, 'checkout enforces the employee limit')
staffCount = 0
H.equal(checkout(99, shop.id, 'burger', 1, 'bank', 100), false, 'checkout rejects a stale price')
H.equal(#purchases, 0, 'unavailable purchases do not charge the player')

canPay = false
H.equal(checkout(99, shop.id, 'burger', 2, 'cash', 200), false, 'failed payment rejects checkout')
H.equal(shelfWritten[1].amount, 1, 'failed payment restores the first stack')
H.equal(shelfWritten[3].amount, 1, 'failed payment restores the second stack')
H.equal(purchases[1].money.remove[1].account, 'cash', 'cash checkout uses the cash account')
H.equal(#accountOps, 2, 'failed payment does not credit the business')

canPay = true
H.equal(checkout(99, shop.id, 'burger', 2, 'bank', 200), true, 'card checkout succeeds')
H.equal(purchases[2].money.remove[1].account, 'bank', 'card checkout uses the bank account')
H.equal(purchases[2].money.remove[1].amount, 400, 'checkout charges the current shelf price for both items')
H.equal(purchases[2].items.add[1].item, 'burger', 'the payment transaction delivers the item')
H.equal(purchases[2].items.add[1].amount, 2, 'the payment transaction delivers the selected quantity')
H.equal(shelfWritten[1], nil, 'sold-out stock is removed from the shelf')
H.equal(shelfWritten[3], nil, 'checkout depletes the second stack')
H.equal(accountOps[3].amount, 380, 'the business receives the revenue after the closed-shop withholding')

H.finish('pos')
