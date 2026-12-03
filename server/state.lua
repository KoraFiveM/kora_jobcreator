-- The business registry: the in-memory mirror of the `kora_jobcreator` table, the
-- persistence funnel every mutation goes through, and the replication to
-- clients.
--
-- Every write goes through `State.persist`, which validates, writes the row,
-- updates the mirror and broadcasts -- in that order. Nothing else in this
-- resource touches the table directly, so a definition can never be live on a
-- client while the database disagrees.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local State = {}
KoraJobCreator.state = State

State.ready = false
---@type table<string, table> id -> normalised business
State.businesses = {}

---FNV-1a fingerprints definitions for clients and matches the checksum used
---for this resource's schema.
---@param value string
---@return string
local checksum = Kora.util.fnv1a

---A definition's fingerprint, computed once here rather than by each client.
---Clients rebuild a business only when this changes, so an edit to one business
---does not make every other business in the world flicker. Computing it
---client-side would not work: `json.encode` gives no key-order guarantee, so
---two encodes of the same table can differ.
---@param business table
local function stamp(business)
    business.rev = checksum(json.encode({ business.label, business.job, business.modules }))
    return business
end

local function decode(value, fallback)
    if type(value) ~= 'string' then return fallback end
    local ok, decoded = pcall(json.decode, value)
    return ok and type(decoded) == 'table' and decoded or fallback
end

KoraJobCreator.decode = decode

---@param src integer
---@return table|nil
function State.playerJob(src)
    local data = exports.kora_core:getPlayerData(src)
    return data and data.job or nil
end

---@param name string
---@return table|nil
function State.jobDefinition(name)
    if type(name) ~= 'string' or name == '' or name == 'unemployed' then return nil end
    return Kora.shared.get('jobs', name)
end

---@param src integer
---@return boolean
function State.isAdmin(src)
    return exports.kora_core:hasPermission(src, Config.adminPermission) == true
end

---True when `src` works this job at all (any grade).
---@param src integer
---@param job string
---@return boolean
function State.worksFor(src, job)
    local active = State.playerJob(src)
    return active ~= nil and active.name == job
end

---The authoritative points and radius from which a module can be used. Entity
---anchors already are a list. Zone anchors use one bounding radius large enough
---to cover the configured shape plus its target interaction distance, preserving
---legitimate edge-of-zone interactions while still enforcing server proximity.
---@param module table
---@return table[] coords, number distance
function State.moduleBoundary(module)
    local interaction = tonumber(module and module.distance) or 2.0
    if not module then return {}, interaction end
    -- Stash access is validated against the configured distance from its
    -- anchor; the box diagonal would allow opens through walls at long range.
    if module.moduleType == 'Stash' then
        if module.zoneType then return module.coords and { module.coords } or {}, interaction end
        return module.coords or {}, interaction
    end
    if module.moduleType == 'Zone' and type(module.zones) == 'table' then
        local anchors, extent = {}, 0.0
        for _, zone in ipairs(module.zones) do
            local center = zone.coords or {}
            anchors[#anchors + 1] = center
            local radius = 0.0
            for _, vertex in ipairs(zone.points or {}) do
                local x = (tonumber(vertex.x) or 0) - (tonumber(center.x) or 0)
                local y = (tonumber(vertex.y) or 0) - (tonumber(center.y) or 0)
                local z = (tonumber(vertex.z) or 0) - (tonumber(center.z) or 0)
                radius = math.max(radius, math.sqrt(x * x + y * y + z * z))
            end
            extent = math.max(extent, radius + (tonumber(zone.thickness) or 0))
        end
        return anchors, interaction + extent
    end
    if not module.zoneType then
        local coords = module.coords or {}
        local anchors = {}
        local extent = 0.0
        -- Store and crafter categories may contain box/poly anchors. Their
        -- server-side proximity check uses these centers plus a radius large
        -- enough to cover each drawn shape and its target interaction range.
        for _, location in ipairs(coords) do
            if type(location) == 'table' and location.zoneType then
                local anchor = location.coords or {}
                anchors[#anchors + 1] = anchor
                if location.zoneType == 'box' then
                    local size = location.size or {}
                    local x, y, z = tonumber(size.x) or 0, tonumber(size.y) or 0, tonumber(size.z) or 0
                    extent = math.max(extent, math.sqrt(x * x + y * y + z * z) / 2)
                elseif location.zoneType == 'poly' then
                    local radius = 0.0
                    for _, vertex in ipairs(location.points or {}) do
                        local x = (tonumber(vertex.x) or 0) - (tonumber(anchor.x) or 0)
                        local y = (tonumber(vertex.y) or 0) - (tonumber(anchor.y) or 0)
                        local z = (tonumber(vertex.z) or 0) - (tonumber(anchor.z) or 0)
                        radius = math.max(radius, math.sqrt(x * x + y * y + z * z))
                    end
                    extent = math.max(extent, radius + (tonumber(location.thickness) or 0))
                end
            else
                anchors[#anchors + 1] = location
            end
        end
        return anchors, interaction + extent
    end

    local radius = interaction
    if module.zoneType == 'sphere' then
        radius = radius + (tonumber(module.radius) or 0)
    elseif module.zoneType == 'box' then
        local size = module.size or {}
        local x, y, z = tonumber(size.x) or 0, tonumber(size.y) or 0, tonumber(size.z) or 0
        radius = radius + math.sqrt(x * x + y * y + z * z) / 2
    elseif module.zoneType == 'poly' then
        local anchor = module.coords or {}
        local furthest = 0
        for _, point in ipairs(module.points or {}) do
            local x = (tonumber(point.x) or 0) - (tonumber(anchor.x) or 0)
            local y = (tonumber(point.y) or 0) - (tonumber(anchor.y) or 0)
            local z = (tonumber(point.z) or 0) - (tonumber(anchor.z) or 0)
            furthest = math.max(furthest, math.sqrt(x * x + y * y + z * z))
        end
        radius = radius + furthest + (tonumber(module.thickness) or 0)
    end
    return module.coords and { module.coords } or {}, radius
end

---@param src integer
---@param module table
---@return boolean
function State.nearModule(src, module)
    if not exports.kora_core:getPlayerData(src) then return false end
    local ped = GetPlayerPed(src)
    if ped == 0 then return false end

    if module and module.moduleType == 'Stash' and module.zoneType == 'box' then
        local player = GetEntityCoords(ped)
        local center, size = module.coords, module.size or {}
        local dx, dy, dz = player.x - center.x, player.y - center.y, player.z - center.z
        local rotation = math.rad(tonumber(module.rotation or center.w) or 0.0)
        local localX = dx * math.cos(rotation) + dy * math.sin(rotation)
        local localY = -dx * math.sin(rotation) + dy * math.cos(rotation)
        local outsideX = math.max(math.abs(localX) - (tonumber(size.x) or 0) / 2, 0)
        local outsideY = math.max(math.abs(localY) - (tonumber(size.y) or 0) / 2, 0)
        local outsideZ = math.max(math.abs(dz) - (tonumber(size.z) or 0) / 2, 0)
        local gap = math.sqrt(outsideX * outsideX + outsideY * outsideY + outsideZ * outsideZ)
        return gap <= (tonumber(module.distance) or 1.0)
    end

    local coords, distance = State.moduleBoundary(module)
    for _, point in ipairs(coords) do
        local ok, nearby = pcall(Kora.distance.player, src, point, tonumber(point.distance) or distance)
        if ok and nearby then return true end
    end
    return false
end

---@param src integer
---@param business table
---@return boolean
function State.nearBusiness(src, business)
    for _, module in ipairs((business and business.modules) or {}) do
        if module.moduleType == 'Zone' and State.nearModule(src, module) then return true end
    end
    return false
end

---Shared employee boundary for presence, automatic duty, and fixture actions.
---The job and duty values always come from kora_core, and the position always comes
---from the server ped; the client supplies only which known business it means.
---@param src integer
---@param business table
---@param module? table Omit to require proximity to a business perimeter.
---@param requireDuty? boolean
---@return boolean ok, string|nil err
function State.employeeAt(src, business, module, requireDuty)
    local job = State.playerJob(src)
    if not job or not business or job.name ~= business.job then return false, 'You do not work here.' end
    if requireDuty and job.onduty ~= true then return false, 'You are not on duty.' end
    local nearby = module and State.nearModule(src, module) or State.nearBusiness(src, business)
    if not nearby then return false, 'You are too far away.' end
    return true
end

---True when `src` holds a boss grade for this job.
---@param src integer
---@param job string
---@return boolean
function State.isBoss(src, job)
    local active = State.playerJob(src)
    if not active or active.name ~= job then return false end
    local definition = State.jobDefinition(job)
    local grade = definition and definition.grades and definition.grades[active.grade and active.grade.level]
    return grade ~= nil and grade.isboss == true
end

---@param src integer
---@param business table
---@return boolean
function State.canManage(src, business)
    return State.isAdmin(src) or State.isBoss(src, business.job)
end

---@param id any
---@return table|nil
function State.get(id)
    return type(id) == 'string' and State.businesses[id] or nil
end

---@param business table
---@param index any
---@return table|nil
function State.module(business, index)
    index = tonumber(index)
    if not index or not business then return nil end
    return business.modules[math.floor(index)]
end

local function snapshotBusiness(business, includePrivate)
    local modules = business.modules
    if includePrivate ~= true then
        modules = {}
        for index, module in ipairs(business.modules) do
            local public = {}
            for key, value in pairs(module) do
                if key ~= 'webhook' then public[key] = value end
            end
            modules[index] = public
        end
    end

    return {
        id = business.id, label = business.label, job = business.job,
        modules = modules, rev = business.rev,
    }
end

---Definitions as they go over the wire. `rejected` is a server-side diagnostic
---and is deliberately not replicated.
---@param includePrivate? boolean Only trusted server consumers need module webhooks.
---@return table[]
function State.snapshot(includePrivate)
    local list = {}
    for _, business in pairs(State.businesses) do
        list[#list + 1] = snapshotBusiness(business, includePrivate)
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
end

---@param id string
---@return table|nil
function State.snapshotBusiness(id)
    local business = State.get(id)
    return business and snapshotBusiness(business) or nil
end

---@param target? integer Server id, or nil for everyone.
function State.broadcast(target)
    local snapshot = State.snapshot()
    if target == nil then GlobalState.kora_jobcreator = snapshot end
    TriggerClientEvent('kora_jobcreator:client:sync', target or -1, snapshot)
end

---Publish one business edit while retaining a complete GlobalState snapshot for
---clients that join later. Existing clients receive only the changed business.
---@param id string
function State.broadcastBusiness(id)
    if not State.ready then return end
    GlobalState.kora_jobcreator = State.snapshot()
    TriggerClientEvent('kora_jobcreator:client:business', -1, id, State.snapshotBusiness(id))
end

-- Keep proposed item claims visible while the SQL write is in flight.
local writing = {}

local function validateUseables(business)
    local used = {}
    for _, module in ipairs(business.modules) do
        if module.moduleType == 'UseableItem' then
            local item = module.item
            if used[item] then return false, ('%s already has a useable definition in this business.'):format(item) end
            used[item] = true

            local existing = exports.kora_inventory:getUseable(item)
            if existing and existing.resource ~= GetCurrentResourceName() then
                return false, ('%s already has a use handler from %s.'):format(item, existing.resource)
            end

            if S.isSalesUseable(module) then
                if not S.sellsItem(business, item) then
                    return false, ('Remove the useable behavior for %s before taking it off Sales Items.'):format(item)
                end
                if not Kora.shared.get('items', item) then return false, ('Unknown item: %s.'):format(item) end
                for _, content in ipairs(module.contents or {}) do
                    if not Kora.shared.get('items', content.item) then
                        return false, ('Unknown package item: %s.'):format(content.item)
                    end
                end
            end
        end
    end
    if not next(used) then return true end

    for _, definitions in ipairs({ State.businesses, writing }) do
        for id, other in pairs(definitions) do
            if id ~= business.id then
                for _, module in ipairs(other.modules) do
                    if module.moduleType == 'UseableItem' and used[module.item] then
                        return false, ('%s already has a useable definition in %s.'):format(module.item, other.label)
                    end
                end
            end
        end
    end
    return true
end

local function writeBusiness(business)
    local sql = [[INSERT INTO `kora_jobcreator` (`id`,`label`,`job`,`modules`) VALUES (?,?,?,?)
        ON DUPLICATE KEY UPDATE `label` = VALUES(`label`), `job` = VALUES(`job`), `modules` = VALUES(`modules`)]]
    local params = { business.id, business.label, business.job, json.encode(business.modules) }
    local pos = KoraJobCreator.pos
    local defaultPrices, items = pos.newSalePriceStatement(business, State.get(business.id))
    local writeErr
    if defaultPrices then
        local saved, err = Kora.sql.transaction({ { sql = sql, params = params }, defaultPrices })
        if not saved then writeErr = err or true end
    else
        local result, err = Kora.sql.execute(sql, params)
        if result == nil or result == false then writeErr = err or true end
    end
    if writeErr then return nil, 'Could not save the business.' end
    if defaultPrices then pos.cacheDefaultSalePrices(business.id, items) end

    State.businesses[stamp(business).id] = business
    KoraJobCreator.register.business(business)
    State.broadcastBusiness(business.id)
    return business
end

local function withBusinessWrite(business, write)
    local id = business.id
    if writing[id] then return nil, 'This business is already being updated. Try again.' end
    writing[id] = business
    local ok, result, err = pcall(write, business)
    writing[id] = nil
    if not ok then error(result, 0) end
    return result, err
end

---Validates, writes and publishes one business. The single write path.
---@param raw table
---@return table|nil business, string|nil err
function State.persist(raw)
    local business, err = S.normaliseBusiness(raw)
    if not business then return nil, err end

    local allowed, useErr = validateUseables(business)
    if not allowed then return nil, useErr end
    return withBusinessWrite(business, writeBusiness)
end

local function deleteBusiness(business)
    local id = business.id
    local removed = Kora.sql.transaction({
        { sql = 'DELETE FROM `kora_jobcreator` WHERE `id` = ?', params = { id } },
        { sql = 'INSERT IGNORE INTO `kora_jobcreator_deleted` (`id`) VALUES (?)', params = { id } },
    })
    if not removed then return false, 'Could not delete the business.' end
    KoraJobCreator.register.removeBusiness(business)
    State.businesses[id] = nil
    State.broadcastBusiness(id)
    return true
end

---@param id string
---@return boolean ok, string|nil err
function State.remove(id)
    local business = State.get(id)
    if not business then return false, 'Unknown business.' end
    local removed, err = withBusinessWrite(business, deleteBusiness)
    return removed == true, err
end

---Loads every row, seeds any configured business that does not exist yet, and
---registers the server-side half of each module.
---@return boolean ok, string|nil err
function State.load()
    local rows, err = Kora.sql.query('SELECT `id`, `label`, `job`, `modules` FROM `kora_jobcreator`')
    if err then return false, err end
    local deletedRows, deletedErr = Kora.sql.query('SELECT `id` FROM `kora_jobcreator_deleted`')
    if deletedErr then return false, deletedErr end
    local deleted = {}
    for _, row in ipairs(deletedRows or {}) do deleted[row.id] = true end

    State.businesses = {}
    for _, row in ipairs(rows or {}) do
        local business, rejectErr = S.normaliseBusiness({
            id = row.id, label = row.label, job = row.job, modules = decode(row.modules, {}),
        })
        if business then
            State.businesses[stamp(business).id] = business
            for _, rejected in ipairs(business.rejected) do
                Kora.logging.warn('state.module_rejected', 'Business module rejected', { businessId = business.id, moduleIndex = rejected.index, error = tostring(rejected.err) })
            end
        else
            Kora.logging.error('state.business_skipped', 'Skipped a business that failed validation', { businessId = tostring(row.id), error = tostring(rejectErr) })
        end
    end

    -- A seed may carry the job it needs. Without this a shipped example lands on
    -- a server whose job list has never heard of it and sits there inert: no
    -- grade means no boss, and the job lock matches nobody.
    --
    -- This runs EVERY boot, unlike the business insert below. kora_core's shared
    -- registries are in-memory and rebuilt from its own seed files each start,
    -- so registering once alongside the first business insert would leave the
    -- job missing on every subsequent boot. The `not jobDefinition` guard is
    -- what keeps it safe to repeat, and it means a server that defines its own
    -- version of the job always wins.
    for _, seed in ipairs(Config.seeds or {}) do
        local job = type(seed.job) == 'string' and seed.job:lower() or nil
        if seed.jobDefinition and job and not State.jobDefinition(job) then
            local ok, err = exports.kora_core:registerShared('jobs', job, seed.jobDefinition)
            if ok then Kora.logging.info('state.seed_job_registered', 'Registered seed job', { job = job })
            else Kora.logging.warn('state.seed_job_failed', 'Could not register seed job', { job = job, error = tostring(err) }) end
        end
    end

    -- Seeded businesses themselves are first-boot only. An admin who deleted or
    -- moved a seeded till in-game must not have it silently resurrected on the
    -- next restart. Deletion markers suppress automatic seeding; explicitly
    -- recreating an id still loads its new business row normally.
    for _, seed in ipairs(Config.seeds or {}) do
        local id = S.slug(seed.id or seed.label)
        if id and not State.businesses[id] and not deleted[id] then
            local seeded, seedErr = State.persist(seed)
            if seeded then Kora.logging.info('state.business_seeded', 'Seeded business', { businessId = seeded.id })
            else Kora.logging.error('state.seed_failed', 'Could not seed business', { businessId = tostring(id), error = tostring(seedErr) }) end
        end
    end

    for _, business in pairs(State.businesses) do
        -- An unknown job is not fatal -- the business still exists and can be
        -- reassigned in-game -- but nothing job-locked in it will ever appear,
        -- which is worth saying out loud rather than leaving to be discovered.
        if not State.jobDefinition(business.job) then
            Kora.logging.warn('state.job_not_registered', 'Business is assigned to a job that is not registered; its job-locked modules will not appear', {
                businessId = business.id, job = business.job })
        end
        KoraJobCreator.register.business(business)
    end
    return true
end
