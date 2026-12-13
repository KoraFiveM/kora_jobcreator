-- Everything this resource ships must survive its own validator. A seed that
-- fails validation is silently skipped at boot, so it would otherwise ship
-- broken and nobody would find out until someone went looking for a business
-- that never appeared.

local H = dofile('.workspace/test/harness.lua')

Config = {
    stash = { slots = 50, weight = 1000000 },
    pos = { shopSlots = 50, stockSlots = 50, currency = 'cash' },
    shopItems = {}, seeds = {},
}
Kora = { blips = { getCategoryIds = function()
    return { Business = 15, Restaurant = 34 }
end } }

local S = dofile('shared/schema.lua')

local function loadAll(directory)
    local handle = io.popen(('ls %s/*.lua 2>/dev/null'):format(directory))
    local files = {}
    for line in handle:lines() do files[#files + 1] = line end
    handle:close()
    table.sort(files)
    for _, file in ipairs(files) do dofile(file) end
    return #files
end

H.ok(loadAll('shared/shopitems') > 0, 'at least one shop-item file ships')
H.ok(loadAll('shared/businesses') > 0, 'at least one seed file ships')

for name, list in pairs(Config.shopItems) do
    H.ok(#list > 0, ('shop list %s is not empty'):format(name))
    for _, entry in ipairs(list) do
        H.ok(type(entry.item) == 'string', ('shop list %s names its items'):format(name))
        if entry.price ~= nil then
            H.ok((tonumber(entry.price) or -1) >= 0, ('shop list %s has a sane price'):format(name))
        end
    end
end

H.ok(#Config.seeds > 0, 'seeds were registered')

for _, seed in ipairs(Config.seeds) do
    -- A seed may ship the job it needs. If it does, that definition has to be
    -- something kora_core's registry will actually accept -- a job with no boss
    -- grade produces a business nobody can ever manage.
    if seed.jobDefinition then
        local definition = seed.jobDefinition
        H.ok(type(definition.label) == 'string', ('seed %s job has a label'):format(tostring(seed.id)))
        H.ok(type(definition.grades) == 'table' and #definition.grades > 0,
            ('seed %s job has grades'):format(tostring(seed.id)))
        local boss = false
        for _, grade in ipairs(definition.grades) do
            H.ok(type(grade.name) == 'string', ('seed %s job grades are named'):format(tostring(seed.id)))
            H.ok((tonumber(grade.payment) or -1) >= 0, ('seed %s job grades pay'):format(tostring(seed.id)))
            if grade.isboss then boss = true end
        end
        H.ok(boss, ('seed %s job has a boss grade'):format(tostring(seed.id)))
    end

    local business, err = S.normaliseBusiness(seed)
    H.ok(business, ('seed %s validates: %s'):format(tostring(seed.id), tostring(err)))
    H.equal(#business.rejected, 0, ('seed %s has no rejected modules'):format(business.id))
    H.ok(#business.modules > 0, ('seed %s has modules'):format(business.id))

    -- Every shop list a seed refers to must exist. Recipes are created for each business in its Appshell.
    for _, module in ipairs(business.modules) do
        for _, listName in ipairs(module.moduleType == 'POS' and module.items or {}) do
            H.ok(Config.shopItems[listName], ('seed %s references shop list %s'):format(business.id, listName))
        end
    end
end

H.finish('seeds')
