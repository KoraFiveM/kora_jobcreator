-- A worked example, and the seed mechanism's own documentation.
--
-- Seeds are FIRST-BOOT ONLY. The row is inserted if no business with this id
-- exists yet and it has not been deleted in-game -- so anything an admin changes or
-- deletes in-game stays changed or deleted across restarts. Delete this file if
-- you would rather build everything from scratch with `/business`.
--
-- Nothing here needs to be hand-written on your own server: `/business` builds
-- the same structure in-world, with the zone creator and the prop placer doing
-- the coordinates for you. This file exists so you can see the shape.

Config.seeds[#Config.seeds + 1] = {
    id = 'burgershot',
    label = 'Burger Shot',
    job = 'burgershot',

    -- Optional, and seed-only: the job this business needs, registered at boot
    -- if -- and ONLY if -- no job by that name exists yet. Stock kora_core ships
    -- police, ambulance, mechanic and tow; without this a shipped example would
    -- land on a job list that has never heard of it and sit there inert, with
    -- no grades to make anyone a boss and a job lock matching nobody. A server
    -- that defines its own `burgershot` always wins.
    jobDefinition = {
        label = 'Burger Shot',
        type = 'civ',
        defaultDuty = false,
        offDutyPay = false,
        grades = {
            { name = 'Trainee', payment = 30 },
            { name = 'Cook', payment = 45 },
            { name = 'Shift Lead', payment = 60 },
            { name = 'Manager', payment = 85, isboss = true },
        },
    },

    modules = {
        {
            -- The perimeter. Entering it builds every module below and clocks
            -- staff on; leaving tears them down again.
            moduleType = 'Zone',
            label = 'Burger Shot',
            controlDuty = true,
            zones = {
                {
                    zoneType = 'poly',
                    coords = { x = -1193.0, y = -893.0, z = 13.9 },
                    thickness = 8.0,
                    points = {
                        { x = -1215.0, y = -915.0, z = 13.9 },
                        { x = -1171.0, y = -915.0, z = 13.9 },
                        { x = -1171.0, y = -871.0, z = 13.9 },
                        { x = -1215.0, y = -871.0, z = 13.9 },
                    },
                },
            },
        },
        {
            moduleType = 'Blip',
            label = 'Burger Shot',
            category = 'Restaurant',
            name = 'Burger Shot',
            coords = { x = -1193.0, y = -893.0, z = 13.9 },
            sprite = 106,
            color = 1,
            scale = 0.7,
        },
        {
            moduleType = 'POS',
            label = 'Front Till',
            id = 'burgershot_till',
            items = { 'burgershot' },
            commission = 5,
            tax = 10,
            hideWhenStaffed = true,
            panicButton = true,
            zoneType = 'box',
            coords = { x = -1194.1, y = -899.4, z = 13.9 },
            size = { x = 2.0, y = 1.2, z = 1.5 },
            rotation = 34.0,
        },
        {
            moduleType = 'Stash',
            label = 'Walk-in Fridge',
            id = 'burgershot_fridge',
            slots = 80,
            weight = 400000,
            zoneType = 'box',
            coords = { x = -1198.5, y = -896.0, z = 13.9 },
            size = { x = 1.5, y = 1.5, z = 2.0 },
            rotation = 34.0,
        },
        {
            -- What staff may sell through "Take a payment" at the till, and
            -- what a closed shop would accept when restocked.
            moduleType = 'SalesItems',
            label = 'Sales items',
            items = { 'burger', 'fries', 'water_bottle', 'sprunk' },
        },
        {
            moduleType = 'BossMenu',
            label = 'Manager Desk',
            zoneType = 'sphere',
            coords = { x = -1200.5, y = -894.0, z = 13.9 },
            radius = 1.0,
        },
    },
}
