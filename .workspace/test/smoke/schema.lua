-- The schema is the only thing standing between a hand-edited database row (or
-- a forged creator payload) and every client in the server, so it is tested for
-- real rather than by reading its source.

local H = dofile('.workspace/test/harness.lua')

Config = {
    stash = { slots = 50, weight = 1000000 },
    pos = { shopSlots = 50, stockSlots = 50, currency = 'cash' },
    recipes = {}, shopItems = {}, seeds = {},
}
Kora = { blips = { getCategoryIds = function()
    return { Business = 15, Restaurant = 34 }
end } }

local S = dofile('shared/schema.lua')

-- `normaliseModule` returns (nil, err). A call in a non-final argument slot is
-- truncated to one value, so the reason would be lost -- these helpers capture
-- both before asserting.
local function refuses(message, payload)
    local module, err = S.normaliseModule(payload)
    H.rejects(module, err, message)
end

local function refusesBusiness(message, payload)
    local business, err = S.normaliseBusiness(payload)
    H.rejects(business, err, message)
end

H.equal(S.slug('Burger Shot'), 'burger_shot', 'a label becomes a slug')
H.equal(S.slug('  Bean   Machine!! '), 'bean_machine', 'punctuation and padding are stripped')
H.equal(S.slug('***'), nil, 'a slug with no word characters is refused')
H.equal(S.slug(''), nil, 'an empty label has no slug')
H.equal(S.slug(42), nil, 'a non-string has no slug')

local coords = S.coords({ x = 1.5, y = -2.5, z = 3.0, w = 450.0 })
H.equal(coords.x, 1.5, 'x survives')
H.equal(coords.w, 90.0, 'heading is normalised into 0-360')
H.equal(S.coords({ 10, 20, 30 })[3] == nil and S.coords({ 10, 20, 30 }).z, 30.0, 'an array form is accepted')
H.equal(S.coords({ x = 1, y = 2 }), nil, 'a coordinate missing z is refused')
H.equal(S.coords('here'), nil, 'a string is not a coordinate')

local sphere = S.normaliseModule({
    moduleType = 'Stash', id = 'test', label = 'Test',
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 }, radius = 3.0,
})
H.equal(sphere.radius, 3.0, 'a sphere keeps its radius')
H.equal(sphere.distance, 2.0, 'a module gets a default interaction distance')

refuses('a box without a size is refused', { moduleType = 'Stash', id = 'test', zoneType = 'box',
    coords = { x = 0, y = 0, z = 0 } })

local box = S.normaliseModule({
    moduleType = 'Stash', id = 'test', zoneType = 'box',
    coords = { x = 0, y = 0, z = 0 }, size = { 2, 2, 2 }, rotation = 34.0,
})
H.equal(box.size.y, 2.0, 'a box keeps its size')
H.equal(box.rotation, 34.0, 'a box keeps its rotation')

refuses('a poly needs three points', { moduleType = 'Stash', id = 'test', zoneType = 'poly',
    coords = { x = 0, y = 0, z = 0 }, points = { { 0, 0, 0 }, { 1, 1, 0 } } })

local poly = S.normaliseModule({
    moduleType = 'Stash', id = 'test', zoneType = 'poly', coords = { x = 0, y = 0, z = 0 },
    points = { { 0, 0, 0 }, { 1, 0, 0 }, { 1, 1, 0 } },
})
H.equal(#poly.points, 3, 'a poly keeps its points')

refuses('an unknown zone type is refused', { moduleType = 'Stash', id = 'test', zoneType = 'cylinder',
    coords = { x = 0, y = 0, z = 0 } })

-- A single coordinate may be given unwrapped; the schema always stores a list,
-- so the client never has to branch on which form it received.
local entity = S.normaliseModule({
    moduleType = 'StaticEntity', model = { model = 'prop_bin_08', modelType = 'object' },
    coords = { x = 1, y = 2, z = 3, w = 90 },
})
H.equal(#entity.coords, 1, 'a lone coordinate is wrapped into a list')
H.equal(entity.coords[1].w, 90.0, 'the entity heading survives')
H.equal(entity.model.modelType, 'object', 'the model type survives')

refuses('an unknown model type is refused', { moduleType = 'StaticEntity',
    model = { model = 'prop_bin_08', modelType = 'helicopter' }, coords = { x = 1, y = 2, z = 3 } })

refuses('a model-only module refuses a zone anchor', { moduleType = 'StaticEntity',
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })

refuses('a zone-only module refuses an entity anchor', { moduleType = 'Zone',
    model = { model = 'prop_bin_08', modelType = 'object' }, coords = { x = 0, y = 0, z = 0 } })

refuses('an unknown module type is refused', { moduleType = 'Nonsense' })
refuses('a till without an id is refused', { moduleType = 'POS', zoneType = 'sphere',
    coords = { x = 0, y = 0, z = 0 } })
refuses('a bench with no recipes is refused', { moduleType = 'Crafting', recipes = {},
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })
refuses('a reward item with an empty pool is refused', { moduleType = 'UseableItem', item = 'box',
    useType = 'reward', rewards = {} })

local till = S.normaliseModule({
    moduleType = 'POS', id = 'shop', items = { 'burgershot' }, commission = 5, tax = 10,
    currency = 'CASH', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 },
})
H.equal(till.currency, 'cash', 'currency is case-insensitive')
H.equal(till.commission, 5.0, 'commission survives')
H.equal(till.tax, 10.0, 'tax survives')
H.equal(#till.items, 1, 'the stock list survives')

-- A mistyped percentage is rejected rather than silently read as zero, which
-- would leave a business quietly collecting no tax at all.
refuses('an out-of-range tax is refused', { moduleType = 'POS', id = 'shop', tax = 200,
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })
refuses('a negative commission is refused', { moduleType = 'POS', id = 'shop', commission = -5,
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })

refuses('an unsupported till currency is refused', { moduleType = 'POS', id = 'shop',
    currency = 'crypto', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })

local useable = S.normaliseModule({
    moduleType = 'UseableItem', item = 'MYSTERY_BOX', useType = 'reward',
    rewards = { { item = 'Water', amount = 2, chance = 5 }, { item = 'burger' } },
})
H.equal(useable.item, 'mystery_box', 'item names are lowercased')
H.equal(useable.rewards[1].chance, 5.0, 'a reward weight survives')
H.equal(useable.rewards[2].amount, 1, 'a reward amount defaults to one')

local businessBlip = S.normaliseModule({
    moduleType = 'Blip', label = 'Burger Shot',
    coords = { x = 1, y = 2, z = 3 },
})
H.equal(businessBlip.category, 'Business', 'business blips default to the canonical category')
H.equal(businessBlip.name, 'Burger Shot', 'legacy label data remains a storefront name')
H.equal(businessBlip.label, 'Burger Shot', 'the module label remains available outside the map API')

local restaurantBlip = S.normaliseModule({
    moduleType = 'Blip', label = 'Burger Shot', category = 'Restaurant', name = 'Burger Shot',
    coords = { x = 1, y = 2, z = 3 },
})
H.equal(restaurantBlip.category, 'Restaurant', 'known business types retain their functional category')
refuses('an unknown blip category is refused before reaching the client', {
    moduleType = 'Blip', category = 'Typo Category', coords = { x = 1, y = 2, z = 3 },
})

local nestedBlip = S.normaliseModule({
    moduleType = 'Stash', id = 'counter', label = 'Bean Machine',
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 },
    blip = { enabled = true, category = 'Business', name = 'Bean Machine' },
})
H.equal(nestedBlip.blip.category, 'Business', 'nested blips retain their category')
H.equal(nestedBlip.blip.name, 'Bean Machine', 'nested blips retain their storefront name')

local business, err = S.normaliseBusiness({
    label = 'Burger Shot', job = 'BurgerShot',
    modules = {
        { moduleType = 'Zone', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 }, radius = 20.0 },
        { moduleType = 'Stash', id = 'fridge', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } },
        { moduleType = 'Nonsense' },
    },
})
H.ok(business, err or 'the business assembled')
H.equal(business.id, 'burger_shot', 'the id is derived from the label')
H.equal(business.job, 'burgershot', 'the job is lowercased')
H.equal(#business.modules, 2, 'valid modules are kept')
H.equal(#business.rejected, 1, 'one bad module is dropped, not the whole business')
H.equal(business.rejected[1].index, 3, 'the rejection reports its original position')

refusesBusiness('a business without a job is refused', { label = 'No Job' })
refusesBusiness('a non-table is not a business', 'nope')

H.ok(S.hasPerimeter(business), 'a business with a Zone module has a perimeter')
H.ok(S.isStartupModule(business, business.modules[1]), 'the perimeter itself is a startup module')
H.nope(S.isStartupModule(business, business.modules[2]), 'a stash waits for the player to arrive')

local flat = S.normaliseBusiness({
    label = 'Kiosk', job = 'kiosk',
    modules = { { moduleType = 'Stash', id = 'k', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } } },
})
H.nope(S.hasPerimeter(flat), 'a business may have no perimeter')
H.ok(S.isStartupModule(flat, flat.modules[1]),
    'with no perimeter to trigger it, every module is built eagerly')

-- Category crafters: no anchor of their own, each category carries recipes and
-- locations. The single anchored bench keeps working unchanged.
local crafter = S.normaliseModule({ moduleType = 'Crafting', label = 'Kitchen', crafters = {
    { label = 'Grill', recipes = { 'bs_burger', 'bs_burger', 7 },
      locations = { { x = 1, y = 2, z = 3, model = 'prop_grill' } } },
    { label = 'Grill', recipes = {}, locations = {} },
} })
H.ok(crafter and crafter.crafters, 'a crafter with categories needs no anchor')
H.equal(crafter.crafters[1].id, 'grill', 'a category id is derived from its label')
H.equal(crafter.crafters[2].id, 'grill_2', 'duplicate category labels get distinct ids')
H.equal(#crafter.crafters[1].recipes, 2, 'duplicate recipe references collapse')
H.equal(crafter.crafters[1].recipes[2], '7', 'a numeric recipe reference becomes a string id')
H.equal(crafter.crafters[1].locations[1].model, 'prop_grill', 'a location keeps the prop it was aimed at')
H.ok(S.normaliseModule({ moduleType = 'Crafting', label = 'Empty kitchen' }), 'a new crafter may start with no categories')
refuses('an anchored bench still needs recipes', { moduleType = 'Crafting', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })
refuses('a category needs a name', { moduleType = 'Crafting', crafters = { { recipes = {} } } })
refuses('a malformed category location is refused', { moduleType = 'Crafting', crafters = { { label = 'A', locations = { { x = 'no' } } } } })

-- Sales items and employee stores.
local sales = S.normaliseModule({ moduleType = 'SalesItems', items = { 'Burger', 'fries', 'burger' }, stores = {
    { label = 'Produce', items = { { item = 'Lettuce', price = 3.99 } }, locations = { { x = 0, y = 0, z = 0 } } },
} })
H.ok(sales, 'a sales items module validates')
H.equal(#sales.items, 2, 'sales items are lower-cased and de-duplicated')
H.equal(sales.stores[1].items[1].item, 'lettuce', 'store item names are lower-cased')
H.equal(sales.stores[1].items[1].price, 3, 'employee store prices are rounded down per item')
H.equal(sales.stores[1].payFrom, 'player', 'a store is paid for by the employee by default')
refuses('a store price must be in range', { moduleType = 'SalesItems', stores = { { label = 'A', items = { { item = 'x', price = -1 } } } } })
refuses('a store pays from the player or the business', { moduleType = 'SalesItems', stores = { { label = 'A', payFrom = 'bank' } } })
local twice = S.normaliseBusiness({ label = 'Twice', job = 'twice', modules = {
    { moduleType = 'SalesItems', items = { 'a' } }, { moduleType = 'SalesItems', items = { 'b' } },
} })
H.equal(#twice.modules, 1, 'a business keeps only one sales items module')
H.equal(#twice.rejected, 1, 'the duplicate sales items module is reported')

-- Tills: closed shop flag.
local closed = S.normaliseModule({ moduleType = 'POS', id = 'front', closedShop = true,
    zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } })
H.equal(closed.closedShop, true, 'a till may be a closed shop')
H.equal(S.normaliseModule({ moduleType = 'POS', id = 'front', zoneType = 'sphere', coords = { x = 0, y = 0, z = 0 } }).closedShop,
    false, 'a till is staffed unless marked closed')

-- Business recipes.
local recipe = S.normaliseRecipe({ label = 'Salad', time = 2500,
    ingredients = { { item = 'Lettuce', amount = 2 } }, give = { { item = 'salad' } } })
H.ok(recipe, 'a business recipe validates')
H.equal(recipe.ingredients[1].item, 'lettuce', 'ingredient names are lower-cased')
H.equal(recipe.give[1].amount, 1, 'an output amount defaults to one')
H.rejects(S.normaliseRecipe({ label = 'Nothing', ingredients = {} }), select(2, S.normaliseRecipe({ label = 'Nothing' })),
    'a recipe needs an output')
H.rejects(S.normaliseRecipe({ give = { { item = 'x' } } }), select(2, S.normaliseRecipe({ give = { { item = 'x' } } })),
    'a recipe needs a name')
H.rejects(S.normaliseRecipe({ label = 'Big', give = { { item = 'x', amount = 5000 } } }),
    select(2, S.normaliseRecipe({ label = 'Big', give = { { item = 'x', amount = 5000 } } })), 'amounts are capped')

H.finish('schema')
