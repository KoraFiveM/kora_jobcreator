-- Source-contract checks on the server realm.
--
-- These files cannot run outside FXServer, so this asserts the invariants that
-- matter are actually WRITTEN DOWN in the source rather than assumed. Each one
-- corresponds to a way a client could take money, items or control it should
-- not have; a refactor that quietly drops one fails here.

local H = dofile('.workspace/test/harness.lua')

local function read(path)
    local file = assert(io.open(path, 'r'), 'missing ' .. path)
    local source = file:read('*a')
    file:close()
    return source
end

local state = read('server/state.lua')
local admin = read('server/admin.lua')
local pos = read('server/pos.lua')
local crafting = read('server/crafting.lua')
local payment = read('server/payment.lua')
local staff = read('server/staff.lua')
local register = read('server/register.lua')
local recipes = read('server/recipes.lua')
local stores = read('server/stores.lua')
local main = read('server/main.lua')
local schema = read('shared/schema.lua')
local manifest = read('fxmanifest.lua')

H.ok(admin:find('State.isAdmin(src)', 1, true), 'the creator checks an admin permission')
H.ok(state:find('hasPermission', 1, true), 'admin status comes from kora_core, not from the client')
for _, callback in ipairs({ 'createBusiness', 'editBusiness', 'deleteBusiness', 'saveModule', 'removeModule' }) do
    local body = admin:match("register%('kora_jobcreator:server:" .. callback .. "'.-\nend, {")
    H.ok(body ~= nil, ('callback %s exists'):format(callback))
    H.ok(body and (body:find('authorise(src', 1, true) or body:find('State.isAdmin(src)', 1, true)),
        ('callback %s authorises its caller'):format(callback))
end

H.ok(pos:find('requireBoss', 1, true) or pos:find('State.canManage', 1, true),
    'repricing a till is gated on managing the business')
H.ok(pos:find("tillContext(src, shopId, true)", 1, true), 'setTillPrice requires the boss context')
H.ok(state:find('function State.employeeAt(src, business, module, requireDuty)', 1, true),
    'staff actions share one authoritative employee/location boundary')
H.ok(staff:find('State.employeeAt(src, business, nil, true)', 1, true),
    'presence requires the real job, duty and business proximity')
H.ok(staff:find("module.moduleType == 'Zone' and module.controlDuty ~= false", 1, true),
    'automatic duty requires a nearby perimeter that opted into duty control')
H.ok(pos:find('State.employeeAt(src, business, record, true)', 1, true),
    'panic requires on-duty staff at the actual till')
H.ok(pos:find('State.employeeAt(src, business, record)', 1, true),
    'stock intake revalidates the closing employee at the till')
H.ok(staff:find("AddEventHandler('QBCore:Server:OnPlayerUnload', function(src)", 1, true),
    'character unload prunes the explicit source rather than ambient event source')
H.ok(staff:find('if prune() then publish() end', 1, true), 'stale presence is periodically revalidated')
H.ok(staff:find("RegisterNetEvent('kora_jobcreator:server:leaveAll', function()", 1, true)
    and staff:find('if not Kora.util.isInteger(src) or src < 1 then return end', 1, true),
    'the client presence cleanup event can only remove a valid network caller')
H.ok(main:find("AddEventHandler('QBCore:Server:PlayerLoaded'", 1, true)
    and main:find("source ~= 0 or GetInvokingResource() ~= 'kora_core'", 1, true),
    'the local player-loaded event cannot be triggered by a client')
H.nope(main:find("RegisterNetEvent('QBCore:Server:PlayerLoaded'", 1, true),
    'player-loaded is not exposed as a network event')
H.ok(pos:find("source ~= 0 or GetInvokingResource() ~= 'kora_inventory'", 1, true),
    'inventory audit and session events accept only kora_inventory')
H.ok(admin:find('Functions.copy(State.snapshot())', 1, true)
    and admin:find('State.snapshotBusiness(id)', 1, true),
    'server registry exports return detached public copies')
H.nope(admin:find('State.snapshot(true)', 1, true),
    'public exports do not disclose configured webhook URLs')
H.ok(admin:find('Kora.util.rateLimiter(20, 60000)', 1, true)
    and admin:find('GetInvokingResource()', 1, true)
    and admin:find('Kora.util.cleanText(message', 1, true),
    'cross-resource activity logging checks caller, limits volume and sanitizes text')

--
-- Every client-callable entry point runs a database read, a dialog or a money
-- move. An unlimited one is a free denial-of-service against the server.
for _, source in ipairs({ admin, pos, crafting, payment, staff, register, recipes, stores }) do
    local registrations, limited = 0, 0
    for chunk in source:gmatch("Kora%.callback%.register%('kora_jobcreator:server:.-\nend[^\n]*") do
        registrations = registrations + 1
        if chunk:find('rateLimit', 1, true) then limited = limited + 1 end
    end
    -- The body pattern is non-greedy and could in principle stop short on a
    -- callback whose body confuses it, quietly skipping the one registration
    -- that was missing a limit. Compare against a plain count of declarations
    -- so a skipped body fails rather than passes.
    local declared = select(2, source:gsub("Kora%.callback%.register%('kora_jobcreator:server:", ''))
    H.ok(declared > 0, 'the file registers server callbacks')
    H.equal(registrations, declared, 'every registration body was inspected')
    H.equal(limited, registrations, 'every server callback carries a rate limit')
end

H.nope(recipes:find('Config.recipes[id]', 1, true), 'business recipes never fall back to a shared library')
H.ok(recipes:find('S.normaliseRecipe(raw)', 1, true), 'business recipes are validated by the schema before they are written')
H.ok(crafting:find("if id == recipeId then offered = true", 1, true),
    'a recipe must be offered by the category being used, not merely exist')
H.ok(crafting:find('State.nearModule(src, boundary)', 1, true), 'crafting revalidates the distance server-side')
H.ok(crafting:find('State.worksFor(src, business.job)', 1, true), 'crafting always requires the business job')
H.ok(stores:find('State.nearModule(src,', 1, true), 'store pickups revalidate the distance server-side')
H.ok(stores:find('entry.price * amount', 1, true), 'store prices come from the saved definition, never the client')
H.nope(crafting:find('function(src, recipe)\n', 1, true), 'no callback accepts a client-supplied recipe table')

H.ok(pos:find('Pos.accepts(shopId', 1, true), 'the till decides what it stocks')
H.ok(pos:find('Config.pos.maxPrice', 1, true), 'prices are capped')

H.ok(payment:find('Kora.world.resolveNearbyPlayer(src, target', 1, true), 'an item sale is distance-checked')
H.equal(select(2, payment:gsub('Kora%.world%.resolveNearbyPlayer%(src, target', '')), 2,
    'the distance is re-checked after the customer answers, not only before')
H.ok(payment:find('refundBuyer(target, account, total, items)', 1, true),
    'a failed business credit refunds the customer rather than stranding the money')
H.ok(payment:find("account ~= 'cash' and account ~= 'bank'", 1, true),
    'a timed-out approval is treated as no consent, not as consent')
H.ok(pos:find('if not record.module.closedShop then', 1, true), 'only a closed shop opens a customer shelf')
H.ok(pos:find("action ~= 'purchase'", 1, true), 'sales are credited from the committed purchase audit')
H.nope(pos:find("RegisterHook('buyItem'", 1, true),
    'sales are NOT credited from a pre-commit buyItem hook')
H.nope(pos:find('kora_jobcreator-stock-commission', 1, true),
    'stocking cannot pay commission from an employee-supplied retail price')
H.ok(pos:find("Pos.debit(business.job, requested, 'sold-stock commission')", 1, true),
    'commission is released from business revenue only in the committed purchase handler')
H.nope(pos:find('serverData = existing and existing.serverData', 1, true),
    'stock intake does not copy metadata onto the business shelf')
H.ok(crafting:find('for _, undo in ipairs(removed) do', 1, true),
    'a partial ingredient removal is rolled back')
H.ok(crafting:find('exports.kora_inventory:CanCraftItems(src, needed, produced)', 1, true),
    'combined output capacity is checked before ingredient removal')

H.ok(state:find('S.normaliseBusiness(raw)', 1, true), 'every write is validated by the schema')
H.ok(state:find('State.businesses[stamp(business).id] = business', 1, true),
    'the mirror is updated after the write, and stamped with a fingerprint')
H.ok(state:find('business.rev = checksum(', 1, true),
    'the fingerprint is computed server-side, where key ordering is fixed')
H.ok(state:find('writeErr then return nil', 1, true),
    'a failed database write does not update the live registry')
H.ok(register:find('Functions.addBoundary(record, module)', 1, true), 'business stashes register their server coordinate boundary')
H.ok(pos:find('coords = record.coords', 1, true), 'POS shops register every fixture coordinate')

--
-- kora_core's shared registries are in-memory and rebuilt from its own seed files
-- on every start. Registering a seed's job inside the first-boot business
-- insert would therefore leave it missing on every boot after the first, and
-- the business would silently go inert.
local load_ = state:match('function State%.load.-\nend')
local jobLoop = load_ and load_:find('registerShared', 1, true)
local businessLoop = load_ and load_:find('not State.businesses[id]', 1, true)
H.ok(jobLoop and businessLoop, 'State.load both registers seed jobs and inserts seed businesses')
H.ok(jobLoop < businessLoop, 'seed jobs are registered outside (and before) the first-boot insert')

--
-- A BARE backtick outside a string is CFX's GetHashKey sugar and breaks stock
-- lua/luac, which is what these tests run under. Backticks inside quoted SQL
-- identifiers are fine, so they are stripped before scanning.
local function bareBacktick(source)
    local stripped = source:gsub('%-%-%[%[.-%]%]', ''):gsub('%-%-[^\n]*', '')
        :gsub("%[%[.-%]%]", ''):gsub("'[^'\n]*'", ''):gsub('"[^"\n]*"', '')
    return stripped:find('`', 1, true) ~= nil
end
for name, source in pairs({ state = state, admin = admin, pos = pos, crafting = crafting,
    payment = payment, staff = staff, schema = schema, register = register }) do
    H.nope(bareBacktick(source), ('%s has no bare backtick literal'):format(name))
end

local order = {}
for file in manifest:gmatch("'(server/[%w_]+%.lua)'") do order[#order + 1] = file end
H.equal(order[1], 'server/config.lua', 'server-only credentials load before server consumers')
H.equal(order[2], 'server/state.lua', 'state loads before every registry consumer')
local positions = {}
for index, file in ipairs(order) do positions[file] = index end
H.ok(positions['server/main.lua'] < positions['server/kora_versioncheck.lua'],
    'main boots after its consumers and before the independent version check')
H.ok(positions['server/pos.lua'] < positions['server/register.lua'],
    'pos registers its shop helpers before register dispatches to them')
H.ok(positions['server/register.lua'] < positions['server/main.lua'],
    'register exists before the boot sequence calls it')

H.finish('security')
