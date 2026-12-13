-- Building and editing businesses at runtime.
-- Every mutation is a whole-business write: the caller's change is applied to a
-- COPY of the module list, the copy is validated and persisted as one row, and
-- only then does the in-memory registry move. A rejected edit therefore leaves
-- both the database and the live server exactly as they were.

KoraJobCreator = KoraJobCreator or {}

local S = KoraJobCreator.schema
local State = KoraJobCreator.state
local Functions = KoraJobCreator.functions
local Logs = KoraJobCreator.logs
local Staff = KoraJobCreator.staff
local Recipes = KoraJobCreator.recipes
local Pos = KoraJobCreator.pos

---@param business table
---@return table[] a detached copy of the module list
local function copyModules(business)
    return Functions.copy(business.modules) or {}
end

---@param src integer
---@param businessId any
---@param requireAdmin boolean
---@return table|nil business, string|nil err
local function authorise(src, businessId, requireAdmin)
    if not State.ready then
        return nil, 'Businesses are still loading.'
    end
    local business = State.get(businessId)
    if not business then
        return nil, 'Unknown business.'
    end
    if requireAdmin then
        if not State.isAdmin(src) then
            return nil, 'You cannot edit businesses.'
        end
    elseif not State.canManage(src, business) then
        return nil, 'You do not manage this business.'
    end
    return business
end

Kora.callback.register('kora_jobcreator:server:hydrate', function(src)
    return {
        businesses = State.snapshot(),
        staff = Staff.counts(),
        admin = State.isAdmin(src),
        ready = State.ready,
    }
end, { rateLimit = { max = 5, window = 10000 } })

---The job list an admin picks from when creating a business.
Kora.callback.register('kora_jobcreator:server:jobs', function(src)
    if not State.isAdmin(src) then
        return nil, 'You cannot edit businesses.'
    end
    -- `Kora.shared.all` returns a dense ARRAY of records, not a name-keyed map --
    -- the key lives on the record as `.name`.
    local jobs = {}
    for _, job in ipairs(Kora.shared.all('jobs') or {}) do
        if job.name and job.name ~= 'unemployed' then
            jobs[#jobs + 1] = { value = job.name, label = job.label or job.name }
        end
    end
    table.sort(jobs, function(a, b)
        return a.label < b.label
    end)
    return jobs
end, { rateLimit = { max = 5, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:createBusiness', function(src, payload)
    if not State.ready then
        return nil, 'Businesses are still loading.'
    end
    if not State.isAdmin(src) then
        return nil, 'You cannot create businesses.'
    end
    if type(payload) ~= 'table' then
        return nil, 'Invalid business.'
    end

    local id = S.slug(payload.id or payload.label)
    if not id then
        return nil, 'That name cannot be used as an id.'
    end
    if State.get(id) then
        return nil, 'A business with that id already exists.'
    end
    if not State.jobDefinition(payload.job) then
        return nil, 'That job does not exist.'
    end

    local business, err = State.persist({ id = id, label = payload.label, job = payload.job, modules = {} })
    if not business then
        return nil, err
    end

    Logs.record(
        business,
        { category = 'admin', src = src, message = ('Created business %s (%s).'):format(business.label, business.job) }
    )
    return business.id
end, { rateLimit = { max = 5, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:editBusiness', function(src, businessId, payload)
    local business, err = authorise(src, businessId, true)
    if not business then
        return false, err
    end
    if type(payload) ~= 'table' then
        return false, 'Invalid business.'
    end

    local job = payload.job or business.job
    if not State.jobDefinition(job) then
        return false, 'That job does not exist.'
    end

    -- The id is the primary key and is referenced by log rows and till ids, so
    -- a rename changes the label only. Renaming the id is a delete plus a
    -- rebuild, and it should look like one.
    local saved, saveErr = State.persist({
        id = business.id,
        label = payload.label or business.label,
        job = job,
        modules = copyModules(business),
    })
    if not saved then
        return false, saveErr
    end

    Logs.record(
        saved,
        {
            category = 'admin',
            src = src,
            message = ('Updated business details (%s / %s).'):format(saved.label, saved.job),
        }
    )
    return true
end, { rateLimit = { max = 10, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:deleteBusiness', function(src, businessId)
    local business, err = authorise(src, businessId, true)
    if not business then
        return false, err
    end

    local ok, removeErr = State.remove(business.id)
    if not ok then
        return false, removeErr
    end
    Recipes.removeBusiness(business.id)

    -- Logged against the business that no longer exists on purpose: the row
    -- survives it, and "who deleted this" is exactly what you want afterwards.
    Logs.record(business, { category = 'admin', src = src, message = ('Deleted business %s.'):format(business.label) })
    return true
end, { rateLimit = { max = 5, window = 30000 } })

---The creator edits a private copy so unrelated changes retain server-only fields.
Kora.callback.register('kora_jobcreator:server:module', function(src, businessId, index)
    local business, err = authorise(src, businessId, true)
    if not business then
        return nil, err
    end
    local module = State.module(business, index)
    if not module then
        return nil, 'That module no longer exists.'
    end
    return Functions.copy(module)
end, { rateLimit = { max = 10, window = 10000 } })

---Appends a module (`index` nil) or replaces one in place.
Kora.callback.register('kora_jobcreator:server:saveModule', function(src, businessId, index, payload)
    local business, err = authorise(src, businessId, true)
    if not business then
        return false, err
    end

    local module, moduleErr = S.normaliseModule(payload)
    if not module then
        return false, moduleErr
    end

    local modules = copyModules(business)
    local position = tonumber(index)
    if position then
        position = math.floor(position)
    end

    -- Business-wide modules (Sales Items) exist once; a second one would be
    -- dropped by the validator, so refuse it here and say why.
    if S.moduleType[module.moduleType].unique then
        for existingIndex, existing in ipairs(modules) do
            if existing.moduleType == module.moduleType and existingIndex ~= position then
                return false, 'This business already has that module.'
            end
        end
    end
    -- A closed shop decides who may browse by counting staff in the business
    -- zone. Without a perimeter there is nothing to count.
    if module.moduleType == 'POS' and module.closedShop and not S.hasPerimeter(business) then
        return false, 'A closed shop needs a business Zone first.'
    end

    if position then
        if not modules[position] then
            return false, 'That module no longer exists.'
        end
        modules[position] = module
    else
        position = #modules + 1
        modules[position] = module
    end

    local saved, saveErr =
        State.persist({ id = business.id, label = business.label, job = business.job, modules = modules })
    if not saved then
        return false, saveErr
    end

    Logs.record(saved, {
        category = 'admin',
        src = src,
        message = ('%s %s module "%s".'):format(index and 'Updated' or 'Added', module.moduleType, module.label),
    })
    return true, position
end, { rateLimit = { max = 20, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:removeModule', function(src, businessId, index)
    local business, err = authorise(src, businessId, true)
    if not business then
        return false, err
    end

    local modules = copyModules(business)
    local position = math.floor(tonumber(index) or 0)
    local removed = modules[position]
    if not removed then
        return false, 'That module no longer exists.'
    end
    table.remove(modules, position)

    local saved, saveErr =
        State.persist({ id = business.id, label = business.label, job = business.job, modules = modules })
    if not saved then
        return false, saveErr
    end

    Logs.record(
        saved,
        {
            category = 'admin',
            src = src,
            message = ('Removed %s module "%s".'):format(removed.moduleType, removed.label),
        }
    )
    return true
end, { rateLimit = { max = 20, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:saveUseable', function(src, businessId, name, behavior)
    local business, err = authorise(src, businessId, true)
    if not business then
        return false, err
    end
    local item = S.itemName(name)
    if not item then
        return false, 'Choose an item from Sales Items.'
    end

    local modules = copyModules(business)
    local position
    for index, module in ipairs(modules) do
        if module.moduleType == 'UseableItem' and module.item == item then
            position = index
            break
        end
    end

    if behavior == false then
        if not position then
            return false, 'That item has no useable behavior here.'
        end
        table.remove(modules, position)
    else
        if not S.sellsItem(business, item) then
            return false, 'Choose an item from Sales Items.'
        end
        if type(behavior) ~= 'table' or (behavior.useType ~= 'status' and behavior.useType ~= 'package') then
            return false, 'Choose status changes or package contents.'
        end
        local module, moduleErr = S.normaliseModule({
            moduleType = 'UseableItem',
            item = item,
            useType = behavior.useType,
            status = behavior.status,
            contents = behavior.contents,
            time = behavior.time,
            progressLabel = behavior.progressLabel,
            animation = behavior.animation,
        })
        if not module then
            return false, moduleErr
        end
        modules[position or #modules + 1] = module
    end

    local saved, saveErr =
        State.persist({ id = business.id, label = business.label, job = business.job, modules = modules })
    if not saved then
        return false, saveErr
    end
    Logs.record(saved, {
        category = 'admin',
        src = src,
        message = ('%s useable behavior for %s.'):format(behavior == false and 'Removed' or 'Saved', item),
    })
    return true
end, { rateLimit = { max = 20, window = 30000 } })

Kora.callback.register('kora_jobcreator:server:logs', function(src, businessId, limit)
    local business, err = authorise(src, businessId, false)
    if not business then
        return nil, err
    end
    return Logs.recent(business.id, limit)
end, { rateLimit = { max = 10, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:balance', function(src, businessId)
    local business, err = authorise(src, businessId, false)
    if not business then
        return nil, err
    end
    return Pos.balance(business.job)
end, { rateLimit = { max = 10, window = 10000 } })

---@return table[] public business definitions, sorted by id
local function getBusinesses()
    return Functions.copy(State.snapshot())
end

exports('getBusinesses', getBusinesses)

---@param id string
---@return table|nil detached public business definition
local function getBusiness(id)
    local business = State.snapshotBusiness(id)
    return business and Functions.copy(business) or nil
end

exports('getBusiness', getBusiness)

---@param job string
---@return string[] business ids operating under this job
local function getBusinessesByJob(job)
    if type(job) ~= 'string' or job == '' then
        return {}
    end
    local list = {}
    for _, business in pairs(State.businesses) do
        if business.job == job then
            list[#list + 1] = business.id
        end
    end
    table.sort(list)
    return list
end

exports('getBusinessesByJob', getBusinessesByJob)

---@return table<string, integer> current verified staff counts
local function getStaffCounts()
    return Staff.counts()
end

exports('getStaffCounts', getStaffCounts)
local logExportLimiter = Kora.util.rateLimiter(20, 60000)

---@param businessId string
---@param category? string
---@param message string
---@param amount? number
---@return boolean ok
---@return string|nil err
local function recordBusinessLog(businessId, category, message, amount)
    local caller = GetInvokingResource()
    if type(caller) ~= 'string' or caller == '' then
        return false, 'calling resource required'
    end
    if type(businessId) ~= 'string' or businessId == '' then
        return false, 'invalid business id'
    end

    local allowed = logExportLimiter:consume(caller, GetGameTimer())
    if not allowed then
        return false, 'rate limit exceeded'
    end

    local business = State.get(businessId)
    if not business then
        return false, 'unknown business'
    end

    local safeCategory = 'admin'
    if category ~= nil then
        if type(category) ~= 'string' or not category:match('^[%w_%-]+$') then
            return false, 'invalid category'
        end
        safeCategory = category:sub(1, 32)
    end

    local safeMessage = type(message) == 'string' and Kora.util.cleanText(message, { maxLength = 512, empty = 'nil' })
        or nil
    if not safeMessage then
        return false, 'invalid message'
    end

    local safeAmount
    if amount ~= nil then
        if not Kora.util.isFiniteNumber(amount) then
            return false, 'invalid amount'
        end
        safeAmount = math.floor(amount)
    end

    Logs.record(business, {
        category = safeCategory,
        message = safeMessage,
        amount = safeAmount,
    })
    return true
end

exports('recordBusinessLog', recordBusinessLog)
