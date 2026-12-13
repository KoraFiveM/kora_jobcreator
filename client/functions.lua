-- Client-side helpers shared by the business world, Appshell and payment flows.

KoraJobCreator = KoraJobCreator or {}

local Client = KoraJobCreator.client

---@return table<string, integer> item name -> amount in the player's inventory
function Client.itemCounts()
    local items = exports.kora_core:getPlayerData({ 'items' }) or {}
    if type(items) ~= 'table' then
        return {}
    end
    local counts = {}
    for _, item in pairs(items) do
        if type(item) == 'table' and type(item.name) == 'string' then
            counts[item.name] = (counts[item.name] or 0) + math.floor(tonumber(item.amount) or 0)
        end
    end
    return counts
end

---@param name string
---@return integer
function Client.itemCount(name)
    return Client.itemCounts()[name] or 0
end

---@param name string
---@return table|nil
function Client.itemDefinition(name)
    return Kora.shared.get('items', name)
end

local function itemImageUrl(image)
    if type(image) ~= 'string' or image == '' then
        return nil
    end
    if image:match('^https?://') or image:match('^nui://') then
        return image
    end
    return ('nui://kora_inventory/images/%s'):format(image)
end

---@param name string
---@return string
function Client.itemLabel(name)
    local definition = Client.itemDefinition(name)
    return definition and definition.label or name
end

---@param name string
---@return string|nil
function Client.itemImage(name)
    local definition = Client.itemDefinition(name)
    return itemImageUrl(definition and definition.image)
end

---@param name string
---@return string label, string|nil image
function Client.itemDetails(name)
    local definition = Client.itemDefinition(name)
    return definition and definition.label or name, itemImageUrl(definition and definition.image)
end

function Client.playProgress(settings, defaultLabel)
    local progress = {
        label = settings.progressLabel or defaultLabel,
        duration = math.floor(settings.time),
        canCancel = true,
        disable = { move = true, combat = true, car = true },
    }
    local animation = settings.animation
    if animation and animation.type == 'emote' then
        progress.emote = animation.name
    elseif animation and animation.type == 'animation' then
        progress.anim = { dict = animation.dict, clip = animation.clip, flag = animation.flag }
    else
        progress.anim = settings.anim
    end
    return Kora.progressbar.start(progress)
end

---@param amount any
---@return string
function Client.money(amount)
    return ('$%d'):format(math.floor(tonumber(amount) or 0))
end
