-- Client-side shared state and helpers.

KoraJobCreator = KoraJobCreator or {}

local Client = {}
KoraJobCreator.client = Client

---@type table<string, table> businessId -> definition as replicated
Client.definitions = {}
---@type table<string, integer> businessId -> staff currently inside
Client.staff = {}
---Local-only world visualisation. Administrators can toggle this from the
---business console without changing the server's configured default or anyone
---else's client.
Client.debug = Config.debug == true

---@param message string
---@param kind? KoraNotifyType
function Client.notify(message, kind)
    Kora.bridge.sendNotify({ title = Config.notifyTitle, message = message, type = kind or 'info' })
end

---@param coords table
---@return vector3
function Client.vec3(coords)
    return vector3(coords.x + 0.0, coords.y + 0.0, coords.z + 0.0)
end

---@param coords table
---@return vector4
function Client.vec4(coords)
    return vector4(coords.x + 0.0, coords.y + 0.0, coords.z + 0.0, (coords.w or 0.0) + 0.0)
end

---@return table job
function Client.job()
    -- The path is an ARRAY of keys, not a dotted string: kora_core walks it with
    -- `for i = 1, #path`, so a bare string silently resolves to nil.
    local data = exports.kora_core:getPlayerData({ 'job' })
    return type(data) == 'table' and data or {}
end

---@param business table
---@return boolean
function Client.worksFor(business)
    return Client.job().name == business.job
end

---@param business table
---@return boolean
function Client.isBoss(business)
    local job = Client.job()
    if job.name ~= business.job then
        return false
    end
    local definition = Kora.shared.get('jobs', business.job)
    local grade = definition and definition.grades and definition.grades[job.grade and job.grade.level]
    return grade ~= nil and grade.isboss == true
end

---A module's own anchor point: a zone's centre, or the first entity position.
---@param module table
---@return table|nil
function Client.anchor(module)
    if module.zoneType then
        return module.coords
    end
    return module.coords and module.coords[1] or nil
end
