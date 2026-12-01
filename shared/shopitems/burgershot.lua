-- Shop item lists. A POS module references a list by name. Employees can
-- deposit items but cannot set or change prices; configure prices here
-- (or set a manager price before restocking). Items without a known shelf
-- price remain unavailable for deposit.
--
-- A list restricts which items a till accepts. Without a list, the business
-- Sales Items policy controls accepted items.

Config.shopItems['burgershot'] = {
    { item = 'burger', price = 12 },
    { item = 'fries', price = 8 },
    { item = 'water_bottle', price = 5 },
    { item = 'sprunk' },
}
