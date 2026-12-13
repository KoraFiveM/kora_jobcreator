-- The regression loads all three real server resources; keep one shared copy.
dofile(dofile('.workspace/test/kora_test_path.lua')('kora_inventory', 'smoke/craft_capacity.lua'))
