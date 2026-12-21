-- Lifecycle: receive the world, rebuild it, and tear it down cleanly.
-- Boot and player-load syncs replace the full definition snapshot. A live edit
-- sends one business, so unchanged props, zones and targets can stay registered
-- while the edited module rebuilds.

KoraJobCreator = KoraJobCreator or {}

local Client = KoraJobCreator.client
local Business = KoraJobCreator.Business
local Creator = KoraJobCreator.creator

local RESOURCE = GetCurrentResourceName()

---@type table<string, table> businessId -> live Business
local live = {}
local hydrating = false
local lastPresenceJob = nil

local function removeBusiness(id)
    local business = live[id]
    if business then
        Business.destroy(business)
    end
    live[id] = nil
    Client.definitions[id] = nil
end

local function applyBusiness(definition)
    if type(definition) ~= 'table' or type(definition.id) ~= 'string' then
        return
    end

    local id = definition.id
    local previous = Client.definitions[id]
    if not previous then
        Client.definitions[id] = definition
        live[id] = Business.create(definition)
    elseif previous.rev ~= definition.rev then
        local business = live[id]
        if business and Business.update then
            Business.update(business, definition)
        else
            if business then
                Business.destroy(business)
            end
            live[id] = Business.create(definition)
        end
        Client.definitions[id] = definition
    end
end

---@param definitions table[]
local function apply(definitions)
    if type(definitions) ~= 'table' then
        return
    end
    local incoming = {}
    for _, definition in ipairs(definitions or {}) do
        if type(definition) == 'table' and type(definition.id) == 'string' then
            incoming[definition.id] = definition
        end
    end

    for id in pairs(live) do
        if not incoming[id] then
            removeBusiness(id)
        end
    end

    for id, definition in pairs(incoming) do
        applyBusiness(definition)
    end

    Creator.refresh()
end

Kora.callback.register('kora_jobcreator:client:useableProgress', function(item, settings)
    exports.kora_inventory:closeInventory()
    return Client.playProgress(settings, ('Using %s'):format(Client.itemLabel(item)))
end)

RegisterNetEvent('kora_jobcreator:client:useableVitals', function(health, armor)
    if source ~= 65535 then
        return
    end
    local ped = PlayerPedId()
    if IsEntityDead(ped) then
        return
    end
    local metadata = exports.kora_core:getPlayerData({ 'metadata' })
    if metadata and (metadata.isdead or metadata.inlaststand) then
        return
    end

    if Kora.util.isInteger(health) then
        SetEntityHealth(ped, math.max(0, math.min(GetEntityMaxHealth(ped), GetEntityHealth(ped) + health)))
    end
    if Kora.util.isInteger(armor) then
        SetPedArmour(ped, math.max(0, math.min(100, GetPedArmour(ped) + armor)))
    end
end)

RegisterNetEvent('kora_jobcreator:client:sync', function(definitions)
    if source ~= 65535 then
        return
    end
    apply(definitions)
end)

RegisterNetEvent('kora_jobcreator:client:business', function(id, definition)
    if source ~= 65535 then
        return
    end
    if type(id) ~= 'string' then
        return
    end
    if definition then
        applyBusiness(definition)
    else
        removeBusiness(id)
    end
    Creator.refresh()
end)

RegisterNetEvent('kora_jobcreator:client:staff', function(counts)
    if source ~= 65535 then
        return
    end
    Client.staff = type(counts) == 'table' and counts or {}
    Creator.refresh()
end)

---Rebuild local world handles so kora_target/kora_lib pick up an administrator's
---debug-visualisation preference. This is intentionally client-local: debug
---outlines are a troubleshooting aid, not shared business data.
---@param value boolean
function Client.setDebug(value)
    Client.debug = value == true
    for id, business in pairs(live) do
        local definition = Client.definitions[id]
        Business.destroy(business)
        live[id] = Business.create(definition)
    end
    Creator.refresh()
end

---A job change does not move any zone, but it does change what the player may
---see and whether they should be clocked in where they are standing.
local function handleJobUpdate()
    if source ~= 65535 and GetInvokingResource() ~= 'kora_core' then
        return
    end
    -- kora_core can emit the compatibility job event more than once for one
    -- replicated change. Presence only depends on the job name, so repeating
    -- the same transition would send identical enter/leave callbacks for every
    -- business the player is standing in and eventually trip their rate limit.
    local jobName = Client.job().name
    if jobName == lastPresenceJob then
        return
    end
    lastPresenceJob = jobName

    CreateThread(function()
        for _, business in pairs(live) do
            if business.inside then
                if Client.worksFor(business) then
                    if business.controlDuty and Config.duty.enabled then
                        Business.setDuty(business, true)
                    end
                    Kora.callback.trigger('kora_jobcreator:server:enter', business.id)
                else
                    Kora.callback.trigger('kora_jobcreator:server:leave', business.id)
                end
            end
        end
        Creator.refresh()
    end)
end

RegisterNetEvent('QBCore:Client:OnJobUpdate', handleJobUpdate)

local function hydrate()
    -- Login, job, and duty events can all be delivered as the client mirror
    -- settles. One hydrate contains the complete snapshot, so concurrent
    -- requests only duplicate work and can consume the server callback quota.
    if hydrating then
        return false
    end
    hydrating = true
    local data = Kora.callback.trigger('kora_jobcreator:server:hydrate')
    if type(data) == 'table' then
        Creator.setAdmin(data.admin)
        Client.staff = data.staff or {}
        if data.ready then
            local definitions = Kora.state.awaitGlobal('kora_jobcreator', 5000, 100)
            apply(type(definitions) == 'table' and definitions or data.businesses)
        end
    end
    hydrating = false
    return type(data) == 'table' and data.ready == true
end

CreateThread(function()
    -- The server broadcasts on boot and on character load, but a client that
    -- restarts this resource on its own would otherwise sit empty until the
    -- next edit, so ask once at start too.
    while not hydrate() do
        Wait(2000)
    end
end)

AddEventHandler('onClientResourceStop', function(resource)
    if resource ~= RESOURCE then
        return
    end
    -- The server cannot observe one client stopping a resource, so tell it
    -- rather than leaving this player counted as standing in a shop forever.
    TriggerServerEvent('kora_jobcreator:server:leaveAll')
    for _, business in pairs(live) do
        Business.destroy(business, true)
    end
    live = {}
end)

---@return table<string, table> detached public business definitions
local function getBusinesses()
    return Kora.util.deepClone(Client.definitions)
end

exports('getBusinesses', getBusinesses)

---Opens the business management console for this client.
local function openBusinessMenu()
    Creator.open()
end

exports('openBusinessMenu', openBusinessMenu)
