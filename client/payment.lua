-- Itemized employee sales and the portable card machine.
-- The seller builds a cart from the business Sales Items list. The server owns
-- authorization, inventory, payment and payout; this client only renders the
-- catalog and collects quantities and the buyer's consent and payment method.

KoraJobCreator = KoraJobCreator or {}

local Client = KoraJobCreator.client
local promptSequence = 0

local function nextAppId(prefix)
    promptSequence = promptSequence + 1
    return ('kora_jobcreator:%s:%d:%d'):format(prefix, GetGameTimer(), promptSequence)
end

local function openPrompt(title, description, fields, actionId, onAction)
    local appId = nextAppId('prompt')
    local pending, resolved = promise.new(), false
    local function resolve(value)
        if resolved then
            return
        end
        resolved = true
        pending:resolve(value)
    end

    Kora.nui.registerApp({
        id = appId,
        title = title,
        description = description,
        icon = 'briefcase',
        width = 640,
        height = 480,
        navigation = {
            {
                id = 'prompt',
                label = title,
                icon = 'pencil',
                content = {
                    title = title,
                    actions = {
                        {
                            id = actionId,
                            label = 'Continue',
                            icon = 'arrow-right',
                            variant = 'primary',
                            closeBeforeAction = true,
                            fields = fields,
                        },
                    },
                    blocks = { { type = 'text', title = title, text = description or '' } },
                },
            },
        },
        onAction = function(selectedAction, context)
            if selectedAction ~= actionId then
                return
            end
            local values = type(context and context.value) == 'table' and context.value or {}
            resolve(onAction and onAction(values) or values)
        end,
    })
    Kora.nui.openApp(appId)

    CreateThread(function()
        while not resolved do
            Wait(100)
            if not Kora.nui.isAppOpen(appId) then
                resolve(nil)
            end
        end
    end)

    return Citizen.Await(pending)
end

local function getBusiness(businessId)
    if businessId then
        local business = Client.definitions[businessId]
        return business and Client.worksFor(business) and business or nil
    end

    local jobName = Client.job().name
    for _, business in pairs(Client.definitions) do
        if business.job == jobName then
            return business
        end
    end
end

local function cartTotal(cart)
    local total = 0
    for _, entry in pairs(cart) do
        total = total + entry.amount * entry.unitPrice
    end
    return total
end

local function customerOptions(preselected)
    local ownIndex = PlayerId()
    local ownId = GetPlayerServerId(ownIndex)
    local options = { { value = tostring(ownId), label = ('%s (you)'):format(GetPlayerName(ownIndex) or 'You') } }
    local seen = { [ownId] = true }
    for _, playerIndex in ipairs(GetActivePlayers()) do
        if playerIndex ~= ownIndex then
            local serverId = GetPlayerServerId(playerIndex)
            if serverId and serverId > 0 and not seen[serverId] then
                seen[serverId] = true
                options[#options + 1] = {
                    value = tostring(serverId),
                    label = ('%s (%d)'):format(GetPlayerName(playerIndex) or 'Player', serverId),
                }
            end
        end
    end
    if preselected and not seen[preselected] then
        options[#options + 1] = { value = tostring(preselected), label = ('Player (%d)'):format(preselected) }
    end
    table.sort(options, function(a, b)
        if a.value == tostring(ownId) then
            return true
        end
        if b.value == tostring(ownId) then
            return false
        end
        return a.label:lower() < b.label:lower()
    end)
    return options, tostring(preselected or ownId)
end

local function cartRows(cart)
    local rows = {}
    for name, entry in pairs(cart) do
        local label, image = Client.itemDetails(name)
        rows[#rows + 1] = {
            id = name,
            label = label,
            description = ('%d × $%d each = $%d'):format(
                entry.amount,
                entry.unitPrice,
                entry.amount * entry.unitPrice
            ),
            image = image,
            actions = { { id = 'sale:remove', label = 'Remove', icon = 'trash-2', variant = 'outline' } },
        }
    end
    table.sort(rows, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return rows
end

local function catalogRows(catalog, cart)
    local counts, rows = Client.itemCounts(), {}
    for _, entry in ipairs(catalog) do
        local name = entry.name
        local label, image = Client.itemDetails(name)
        local onHand = counts[name] or 0
        local inSale = cart[name] and cart[name].amount or 0
        local available = math.max(onHand - inSale, 0)
        local priceText = entry.price and ('$%d each'):format(entry.price) or 'Needs a price'
        local details = ('%s | On hand: %d'):format(priceText, onHand)
        if inSale > 0 then
            details = ('%s | In sale: %d'):format(details, inSale)
        end
        local actions = {}
        if available > 0 and entry.price then
            actions[1] = {
                id = 'sale:add',
                label = 'Add to sale',
                icon = 'plus',
                variant = 'primary',
                fields = {
                    {
                        id = 'amount',
                        label = 'Quantity',
                        type = 'number',
                        required = true,
                        min = 1,
                        max = available,
                        wholeNumber = true,
                        default = 1,
                    },
                },
            }
        end
        rows[#rows + 1] = { id = name, label = label, description = details, image = image, actions = actions }
    end
    table.sort(rows, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return rows
end

local function saleNavigation(business, cart, target, catalog)
    local total = cartTotal(cart)
    local actions = {}
    if total > 0 then
        local customers, selectedCustomer = customerOptions(target)
        actions[1] = {
            id = 'sale:charge',
            label = ('Charge customer · $%d'):format(total),
            icon = 'credit-card',
            variant = 'primary',
            closeBeforeAction = true,
            fields = {
                {
                    id = 'targetId',
                    label = 'Customer',
                    type = 'select',
                    required = true,
                    options = customers,
                    default = selectedCustomer,
                },
            },
        }
    end

    return {
        {
            id = 'sale',
            label = 'Sale',
            icon = 'shopping-cart',
            content = {
                title = 'Build a sale',
                description = ('Choose quantities from %s Sales Items.'):format(business.label),
                actions = actions,
                blocks = {
                    {
                        type = 'list',
                        id = 'sale-cart',
                        title = 'Items in this sale',
                        layout = 'cards',
                        columns = 3,
                        items = cartRows(cart),
                        empty = 'Add items below to build the sale.',
                    },
                    {
                        type = 'list',
                        id = 'sale-catalog',
                        title = 'Items you can sell',
                        layout = 'cards',
                        columns = 4,
                        searchable = true,
                        pageSize = 24,
                        searchPlaceholder = 'Search sales items…',
                        items = catalogRows(catalog, cart),
                        empty = 'No items are selected on this business’s Sales Items page.',
                    },
                },
            },
        },
    }
end

local function openSaleApp(business, cart, target, moduleId)
    local catalog, err = Kora.callback.trigger('kora_jobcreator:server:saleCatalog', business.id, moduleId or false)
    if type(catalog) ~= 'table' then
        return Client.notify(err or 'Could not load sale prices.', 'error')
    end
    if #catalog == 0 then
        return Client.notify('No Sales Items are configured for this business.', 'error')
    end

    local prices = {}
    for _, entry in ipairs(catalog) do
        prices[entry.name] = entry.price
    end
    for item, entry in pairs(cart) do
        if prices[item] ~= entry.unitPrice then
            cart[item] = nil
        end
    end

    local appId = nextAppId('sale')
    Kora.nui.registerApp({
        id = appId,
        title = ('Take payment · %s'):format(business.label),
        description = 'Create an itemized sale.',
        icon = 'shopping-cart',
        width = 1100,
        height = 800,
        navigation = saleNavigation(business, cart, target, catalog),
        onAction = function(actionId, context)
            local itemName = tostring(context and context.itemId or '')
            local values = type(context and context.value) == 'table' and context.value or {}
            if actionId == 'sale:add' then
                local amount, unitPrice = tonumber(values.amount), prices[itemName]
                local available = Client.itemCount(itemName)
                if
                    not itemName
                    or itemName == ''
                    or not amount
                    or amount % 1 ~= 0
                    or amount < 1
                    or amount > available
                then
                    return { notice = { tone = 'destructive', message = 'Enter a quantity you currently have.' } }
                end
                if not unitPrice then
                    return { notice = { tone = 'destructive', message = 'Ask a boss to price this item first.' } }
                end
                local nextAmount = (cart[itemName] and cart[itemName].amount or 0) + amount
                if nextAmount > available then
                    return { notice = { tone = 'destructive', message = 'You do not have that many to sell.' } }
                end
                cart[itemName] = { amount = nextAmount, unitPrice = unitPrice }
                if cartTotal(cart) > Config.payment.maxAmount then
                    cart[itemName].amount = cart[itemName].amount - amount
                    if cart[itemName].amount == 0 then
                        cart[itemName] = nil
                    end
                    return { notice = { tone = 'destructive', message = 'This sale exceeds the payment limit.' } }
                end
                return { update = { navigation = saleNavigation(business, cart, target, catalog) } }
            elseif actionId == 'sale:remove' then
                cart[itemName] = nil
                return { update = { navigation = saleNavigation(business, cart, target, catalog) } }
            elseif actionId == 'sale:charge' then
                local targetId = math.floor(tonumber(values.targetId) or 0)
                if targetId <= 0 then
                    return { notice = { tone = 'destructive', message = 'Select a valid customer.' } }
                end
                local saleItems = {}
                for name, entry in pairs(cart) do
                    saleItems[#saleItems + 1] = { item = name, amount = entry.amount, unitPrice = entry.unitPrice }
                end
                local ok, err = Kora.callback.trigger(
                    'kora_jobcreator:server:requestPayment',
                    targetId,
                    business.id,
                    moduleId or false,
                    saleItems
                )
                if not ok then
                    Client.notify(err or 'The sale could not be completed.', 'error')
                    CreateThread(function()
                        Wait(250)
                        openSaleApp(business, cart, targetId, moduleId)
                    end)
                    return
                end
                Client.notify('Sale paid and completed.', 'success')
            end
        end,
    })
    Kora.nui.openApp(appId)
end

local function openSaleApproval(request)
    local appId = nextAppId('approval')
    local pending, resolved = promise.new(), false
    local function resolve(value)
        if resolved then
            return
        end
        resolved = true
        pending:resolve(value)
    end

    local rows = {}
    for index, entry in ipairs(request.items or {}) do
        local localLabel, image = Client.itemDetails(entry.item)
        rows[#rows + 1] = {
            id = tostring(index),
            label = entry.label or localLabel,
            description = ('%d × $%d = $%d'):format(entry.amount, entry.unitPrice, entry.amount * entry.unitPrice),
            image = image,
        }
    end
    Kora.nui.registerApp({
        id = appId,
        title = 'Payment approval',
        description = ('%s requests $%d'):format(request.business or 'Business', request.total or 0),
        icon = 'receipt',
        width = 760,
        height = 640,
        navigation = {
            {
                id = 'invoice',
                label = 'Invoice',
                icon = 'receipt',
                content = {
                    title = 'Review this sale',
                    description = 'Choose how to pay or decline the request.',
                    actions = {
                        {
                            id = 'invoice:cash',
                            label = 'Pay with cash',
                            icon = 'banknote',
                            variant = 'primary',
                            closeBeforeAction = true,
                        },
                        {
                            id = 'invoice:card',
                            label = 'Pay with card',
                            icon = 'credit-card',
                            variant = 'primary',
                            closeBeforeAction = true,
                        },
                        {
                            id = 'invoice:decline',
                            label = 'Decline',
                            icon = 'x',
                            variant = 'outline',
                            closeBeforeAction = true,
                        },
                    },
                    blocks = {
                        {
                            type = 'list',
                            id = 'payment-invoice',
                            title = request.business or 'Business',
                            layout = 'cards',
                            items = rows,
                        },
                        { type = 'text', title = 'Total due', text = ('$%d'):format(request.total or 0) },
                    },
                },
            },
        },
        onAction = function(actionId)
            if actionId == 'invoice:cash' then
                resolve('cash')
            elseif actionId == 'invoice:card' then
                resolve('bank')
            elseif actionId == 'invoice:decline' then
                resolve(false)
            end
        end,
    })
    Kora.nui.openApp(appId)

    CreateThread(function()
        while not resolved do
            Wait(100)
            if not Kora.nui.isAppOpen(appId) then
                resolve(false)
            end
        end
    end)

    return Citizen.Await(pending)
end

Kora.callback.register('kora_jobcreator:client:approveSale', function(request)
    return openSaleApproval(request)
end)

---@param target? integer Server id; preselects the buyer when called from a player target.
---@param businessId? string Exact business id when called from a business till.
---@param moduleId? string POS id to require seller proximity; nil for the portable card machine.
function KoraJobCreator.takePayment(target, businessId, moduleId)
    local business = getBusiness(businessId)
    if not business then
        return Client.notify('You are not working for this business.', 'error')
    end

    openSaleApp(business, {}, target, moduleId)
end

---The portable card machine works anywhere and preselects the targeted buyer.
CreateThread(function()
    exports.kora_target:addGlobalType(
        'player',
        {
            {
                label = 'Take a payment',
                icon = 'CreditCard',
                distance = Config.payment.distance,
                canInteract = function(entity)
                    if not exports.kora_inventory:HasItem(Config.payment.item) then
                        return false
                    end
                    return NetworkGetPlayerIndexFromPed(entity) ~= -1
                end,
                onSelect = function(entity)
                    local index = NetworkGetPlayerIndexFromPed(entity)
                    if index == -1 then
                        return
                    end
                    local customer = GetPlayerServerId(index)
                    CreateThread(function()
                        KoraJobCreator.takePayment(customer)
                    end)
                end,
            },
        },
        Config.payment.distance
    )
end)
