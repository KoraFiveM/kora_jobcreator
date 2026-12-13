-- Actual public replication and authorized creator edits; host, SQL and URLs are inert.
local H = dofile('.workspace/test/harness.lua')
local check = H.ok
local resource = arg[1] or '.'
local function noop() end
local function copy(value)
    if type(value) ~= 'table' then return value end
    local out = {}; for key, item in pairs(value) do out[key] = copy(item) end; return out
end
local secret, replacement = 'https://example.invalid/FAKE-hook-token', 'https://example.invalid/FAKE-new-token'
local encoded, serial = {}, 0
local codec = {
    encode = function(value) serial = serial + 1; local id = tostring(serial); encoded[id] = copy(value); return id end,
    decode = function(id) return copy(encoded[id]) end,
}
local server = {}; for name, value in pairs(_G) do server[name] = value end
local callbacks, registered, syncs, persisted, recordedLogs = {}, {}, {}, {}, {}
local currentClient, clientHandlers = 3, {}
local invokingResource, clock = 'kora_jobcreator_test', 0
local adminAllowed = true
local players = { [1] = { job = { name = 'shop', grade = { level = 0 } } },
    [2] = { job = { name = 'shop', grade = { level = 1 } } },
    [3] = { job = { name = 'police', grade = { level = 0 } } } }
server.GetCurrentResourceName = function() return 'kora_jobcreator' end
server.GetInvokingResource = function() return invokingResource end
server.GetGameTimer = function() clock = clock + 1; return clock end
server.GetResourceState = function() return 'stopped' end
server.GetPlayerPed = function(src) return src end
server.json = codec
server.Kora = {
    util = {}, compat = {}, blips = { getCategoryIds = function() return {} end },
    callback = { register = function(name, handler, options) callbacks[name] = { handler = handler, options = options } end },
    shared = { get = function(_, name) return { name = name, grades = { [1] = { isboss = true } } } end, all = function() return {} end },
    sql = {
        execute = function(_, params) persisted[params[1]] = codec.decode(params[4]); return true end,
        transaction = function(queries)
            for _, query in ipairs(queries) do
                if query.sql:find('DELETE FROM `kora_jobcreator`', 1, true) then persisted[query.params[1]] = nil end
            end
            return true
        end,
    },
}
server.KoraJobCreator = {
    register = { business = noop, removeBusiness = noop }, staff = { counts = function() return {} end },
    logs = { record = function(_, entry) recordedLogs[#recordedLogs + 1] = copy(entry) end,
        recent = function() return {} end },
    pos = { newSalePriceStatement = function() end, balance = function() return 0 end },
}
server.exports = setmetatable({ kora_core = {
    getPlayerData = function(_, src) return players[src] end,
    hasPermission = function(_, src) return src == 1 and adminAllowed end,
} }, { __call = function(_, name, handler) registered[name] = handler end })
server.TriggerClientEvent = function(name, target, ...)
    local args = table.pack(...)
    syncs[#syncs + 1] = { name = name, target = target, args = copy(args) }
    if (target == -1 or target == currentClient) and clientHandlers[name] then clientHandlers[name](copy(args[1])) end
end
local function load(path, env) assert(loadfile(path, 't', env))() end
load('../kora_lib/modules/util/shared.lua', server)
load('config.lua', server); load('shared/schema.lua', server)
load('server/functions.lua', server)
load(resource .. '/server/state.lua', server); load(resource .. '/server/recipes.lua', server)
load(resource .. '/server/admin.lua', server)
local State = server.KoraJobCreator.state
State.ready = true
local function call(src, name, ...) return assert(callbacks['kora_jobcreator:server:' .. name], 'missing callback ' .. name).handler(src, ...) end
local business = assert(State.persist({ id = 'shop', label = 'Shop', job = 'shop', modules = {
    { moduleType = 'POS', id = 'front_till', label = 'Till', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 }, radius = 1,
        webhook = secret, commission = 10, items = {} },
} }))
check(business.modules[1].webhook == secret and persisted.shop[1].webhook == secret, 'real schema and persistence retain fake server webhook')
local ordinary = call(3, 'hydrate')
local snapshot, sent = State.snapshot(), syncs[#syncs].args[2]
do
    check(ordinary.businesses[1].modules[1].webhook == nil, 'ordinary hydrate excludes webhook')
    check(snapshot[1].modules[1].webhook == nil and sent.modules[1].webhook == nil,
        'default snapshot and business update exclude webhook')
    snapshot[1].modules[1].label = 'Public copy mutation'
    check(State.get('shop').modules[1].label == 'Till' and State.get('shop').modules[1].webhook == secret, 'public redaction/copy cannot alter authority')
end
check(registered.getBusiness('shop').modules[1].webhook == nil, 'single getter omits private webhook credentials')
check(registered.getBusinesses()[1].modules[1].webhook == nil, 'list getter omits private webhook credentials')
local trusted = registered.getBusiness('shop')
trusted.modules[1].coords.x = 99
check(State.get('shop').modules[1].coords.x == 0 and registered.getBusiness('unknown') == nil,
    'single getter is deeply detached and retains unknown-id behavior')
local exportedList = registered.getBusinesses()
exportedList[1].modules[1].coords.x = 88
check(State.get('shop').modules[1].coords.x == 0, 'list getter is deeply detached')
do
    check(State.snapshot(true)[1].modules[1].webhook == secret, 'explicit trusted snapshot retains webhook')
    check(State.snapshot('true')[1].modules[1].webhook == nil and State.snapshot(1)[1].modules[1].webhook == nil,
        'private inclusion requires literal true')
    check(call(3, 'hydrate', true).businesses[1].modules[1].webhook == nil, 'client extra argument cannot enable private hydrate')
end

invokingResource = nil
check(not registered.recordBusinessLog('shop', 'admin', 'No caller'), 'log export rejects calls without a resource identity')
invokingResource = 'untrusted_resource'
check(not registered.recordBusinessLog('shop', 'bad category', 'Invalid category'), 'log export rejects unsafe categories')
check(not registered.recordBusinessLog('shop', 'admin', '', nil), 'log export rejects empty messages')
check(not registered.recordBusinessLog('shop', 'admin', 'Invalid amount', math.huge), 'log export rejects non-finite amounts')
invokingResource = 'kora_phone'
check(registered.recordBusinessLog('shop', 'admin', '  external\nlog  ', 5), 'valid external log entries are accepted')
check(recordedLogs[#recordedLogs].message == 'external log' and recordedLogs[#recordedLogs].amount == 5,
    'external log text is normalized before persistence')
for _ = 1, 19 do
    check(registered.recordBusinessLog('shop', 'admin', 'Allowed'), 'external log stays within its rate limit')
end
check(not registered.recordBusinessLog('shop', 'admin', 'Too many'), 'external log export rate-limits each caller')

local client = {}; for name, value in pairs(_G) do client[name] = value end
client.Config, client.json = server.Config, codec
client.GetCurrentResourceName = server.GetCurrentResourceName
client.GetGameTimer = function() return 1000 end
client.RegisterCommand, client.Wait, client.AddEventHandler = noop, noop, noop
client.RegisterNetEvent = function(name, handler) clientHandlers[name] = handler end
client.TriggerServerEvent = noop
client.CreateThread = function(callback) callback() end
client.Kora = {
    util = server.Kora.util,
    state = { awaitGlobal = function() return server.GlobalState.kora_jobcreator end },
    blips = server.Kora.blips, shared = server.Kora.shared,
    callback = {
        register = noop,
        trigger = function(name, ...) return assert(callbacks[name], 'missing callback ' .. name).handler(currentClient, ...) end,
    },
    bridge = { sendNotify = noop },
    nui = { isAppOpen = function() return false end, registerApp = noop, openApp = noop },
}
client.exports = setmetatable({ kora_core = { getPlayerData = function() return players[currentClient].job end } },
    { __call = function(_, name, handler) registered['client:' .. name] = handler end })
client.KoraJobCreator = { schema = server.KoraJobCreator.schema, Business = { create = function() return {} end, destroy = noop } }
load('client/state.lua', client); load('client/functions.lua', client)
load(resource .. '/client/creator.lua', client); load('client/main.lua', client)
local publicClient = registered['client:getBusinesses']().shop
check(publicClient.modules[1].webhook == nil, 'actual client cache/export matches public hydrate')
publicClient.modules[1].coords.x = 77
check(client.KoraJobCreator.client.definitions.shop.modules[1].coords.x == 0,
    'client export returns a detached copy of the live definition')
do
    local private = callbacks['kora_jobcreator:server:module']
    check(private and private.options.rateLimit, 'private edit read is explicitly rate-limited')
    check(call(3, 'module', 'shop', 1) == nil, 'ordinary caller cannot read module secret')
    check(call(2, 'module', 'shop', 1) == nil, 'business boss without creator permission cannot read module secret')
    check(call(1, 'module', 'missing', 1) == nil and call(1, 'module', 'shop', 99) == nil, 'private read rejects missing business/module')
    State.ready = false
    check(call(1, 'module', 'shop', 1) == nil, 'private read rejects before readiness')
    State.ready = true
    local privateModule = call(1, 'module', 'shop', 1)
    check(privateModule.webhook == secret, 'authorized creator reads complete module')
    privateModule.webhook = replacement
    check(State.get('shop').modules[1].webhook == secret, 'private module read stays detached')
end
H.finish('webhook_privacy')
