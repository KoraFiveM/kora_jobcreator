-- Static shop-list and business seed files load before this bridge so
-- their authored values can be edited alongside the base policy settings.
Config.ClosedShop = Kora.config.number(Config.ClosedShop, {
    label = 'Closed shop withholding',
    description = 'Fraction of each closed-shop sale withheld from the business, from 0 to 1.',
    min = 0,
    max = 1,
})
Config.MaxEmployeesForClosedShop = Kora.config.number(Config.MaxEmployeesForClosedShop, {
    label = 'Closed shop staff threshold',
    description = 'Open Shop is available while fewer employees than this are present in the business Zone.',
    min = 0,
    max = 100,
})
Config.shopItems = Kora.config.map(Config.shopItems, Kora.config.list({}, Kora.config.object({})), {
    label = 'Shop item libraries',
    description = 'Maps each reusable shop-list name to an ordered array of fixed-price item definitions. Point-of-sale modules reference the list name, so edits affect every business seed or live definition that uses that library after the resource restarts.',
})
Config.seeds = Kora.config.list(Config.seeds, Kora.config.object({}), {
    label = 'First-boot business seeds',
    description = 'Defines the ordered first-boot business definitions. Each row contains its own stable business ID; seeds are inserted only when the database has no business or deletion marker with that ID and never overwrite in-game edits, so changing an existing seed does not replace an already-created business.',
})
Config = Kora.config.adopt(Config)
