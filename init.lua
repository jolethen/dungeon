-- Register a custom privilege for dungeon creators
minetest.register_privilege("dungeon", {
    description = "Allows configuring custom dungeon spawners",
    give_to_singleplayer = true,
})

-- Helper function to generate the updated UI menu with a Despawn Toggle
local function get_dungeon_formspec(meta)
    local mob = meta:get_string("mob") or "mobs_monster:zombie"
    local radius = meta:get_int("radius") or 10
    local count = meta:get_int;("count") or 3
    local delay = meta:get_int("delay") or 5 
    local despawn = meta:get_string("despawn") or "true"

    return "size[6,6.5]" ..
           "label[0.5,0.5;--- Advanced Dungeon Spawner ---]" ..
           "field[0.5,1.5;5,1;mob;Mob Entity ID;" .. minetest.formspec_escape(mob) .. "]" ..
           "field[0.5,2.5;2.5,1;radius;Trigger Radius;" .. radius .. "]" ..
           "field[3.5,2.5;2.5,1;count;Max Mob Count;" .. count .. "]" ..
           "field[0.5,3.5;5,1;delay;Spawn Delay (Seconds after entry);" .. delay .. "]" ..
           "checkbox[0.5,4.5;despawn;Despawn mobs when player leaves?;" .. despawn .. "]" ..
           "button_exit[1.5,5.5;3,1;save;Save Configuration]"
end

-- Safely handles spawning via standard Luanti Mobs Redo API fallback if available
local function safe_spawn_mob(pos, mob_name)
    if mobs and mobs.spawn_mob then
        -- Mobs Redo api handles node checks and registers them properly to the engine
        return mobs:spawn_mob(pos, mob_name)
    else
        return minetest.add_entity(pos, mob_name)
    end
end

-- The main spawner logic function
local function run_spawner_logic(pos, elapsed)
    local meta = minetest.get_meta(pos)
    local mob_to_spawn = meta:get_string("mob")
    local radius = meta:get_int("radius")
    local max_count = meta:get_int("count")
    local spawn_delay = meta:get_int("delay")
    local do_despawn = meta:get_string("despawn") == "true"
    
    if mob_to_spawn == "" or radius <= 0 then return true end

    -- 1. Check if players are within the radius
    local players = minetest.get_objects_inside_radius(pos, radius)
    local player_found = false
    for _, obj in ipairs(players) do
        if obj:is_player() then
            player_found = true
            break
        end
    end

    -- 2. Scan a wider area to accurately count existing mobs (so walking away 2 blocks doesn't break capacity)
    local entities = minetest.get_objects_inside_radius(pos, radius + 15)
    local current_mob_count = 0
    local spawned_entities = {}

    for _, obj in ipairs(entities) do
        local luaentity = obj:get_luaentity()
        -- Ensure it's a valid mob matching our config ID string
        if luaentity and (luaentity.name == mob_to_spawn or luaentity.mob_name == mob_to_spawn) then
            current_mob_count = current_mob_count + 1
            table.insert(spawned_entities, obj)
        end
    end

    -- 3. Logic Execution Engine
    if player_found then
        local time_entered = meta:get_int("time_entered") or 0
        
        -- Only step time up if we actually need to spawn things
        if current_mob_count < max_count then
            time_entered = time_entered + 1 
            meta:set_int("time_entered", time_entered)

            if time_entered >= spawn_delay then
                -- Spawn exactly what is missing to hit the cap, nothing more
                local spawn_amt = max_count - current_mob_count
                local actually_spawned = 0
                
                for i = 1, spawn_amt do
                    local spawn_pos = {
                        x = pos.x + math.random(-2, 2), 
                        y = pos.y + 1, 
                        z = pos.z + math.random(-2, 2)
                    }
                    -- Double check node is walk-through before forcing a spawn
                    local node = minetest.get_node(spawn_pos)
                    if node and minetest.registered_nodes[node.name] and not minetest.registered_nodes[node.name].walkable then
                        local obj = safe_spawn_mob(spawn_pos, mob_to_spawn)
                        if obj then actually_spawned = actually_spawned + 1 end
                    end
                end
                
                if actually_spawned > 0 then
                    minetest.sound_play("mobs_growl", {pos = pos, gain = 0.8, max_hear_distance = radius * 1.5})
                end
                -- Reset timing clock loop for subsequent checks if needed later
                meta:set_int("time_entered", 0)
            end
        else
            -- Already at or over cap! Freeze timing steps
            meta:set_int("time_entered", 0)
        end
    else
        -- Player left the area!
        meta:set_int("time_entered", 0)

        -- Clear out mobs ONLY if the toggle option is turned on
        if do_despawn and current_mob_count > 0 then
            for _, mob_obj in ipairs(spawned_entities) do
                mob_obj:remove()
            end
            minetest.log("action", "[Dungeon] Players left area. Despawned " .. current_mob_count .. " mobs.")
        end
    end

    return true 
end

-- Registered Node using the 'dungeon' namespace
minetest.register_node("dungeon:dungeon_controller", {
    description = "Dungeon Controller Trigger",
    tiles = {"default_steel_block.png^[colorize:#ffaa00:120"}, 
    groups = {cracky = 1, stone = 1},
    
    after_place_node = function(pos, placer, itemstack, pointed_thing)
        local meta = minetest.get_meta(pos)
        meta:set_string("mob", "mobs_monster:zombie")
        meta:set_int("radius", 10)
        meta:set_int("count", 3)
        meta:set_int("delay", 5)
        meta:set_string("despawn", "true")
        meta:set_int("time_entered", 0)
        meta:set_string("infotext", "Dungeon Spawner (Unconfigured)")
        
        local timer = minetest.get_node_timer(pos)
        timer:start(1.0)
    end,

    on_rightclick = function(pos, node, clicker, itemstack, pointed_thing)
        local name = clicker:get_player_name()
        local privs = minetest.get_player_privs(name)
        if not privs.server and not privs.dungeon then
            minetest.chat_send_player(name, minetest.colorize("#ff0000", "Access Denied: You do not have 'dungeon' privileges."))
            return
        end

        local meta = minetest.get_meta(pos)
        minetest.show_formspec(name, "dungeon:config_" .. pos.x .. "_" .. pos.y .. "_" .. pos.z, get_dungeon_formspec(meta))
    end,

    on_timer = run_spawner_logic
})

-- Handle UI Submissions
minetest.register_on_player_receive_fields(function(player, formname, fields)
    if not string.find(formname, "^dungeon:config_") then return false end
    if not fields.save then return true end

    local x, y, z = string.match(formname, "^dungeon:config_(%-?%d+)_(%-?%d+)_(%-?%d+)")
    local pos = {x = tonumber(x), y = tonumber(y), z = tonumber(z)}
    
    local name = player:get_player_name()
    local privs = minetest.get_player_privs(name)
    if not privs.server and not privs.dungeon then return true end

    local meta = minetest.get_meta(pos)
    local mob = fields.mob or "mobs_monster:zombie"
    local radius = tonumber(fields.radius) or 10
    local count = tonumber(fields.count) or 3
    local delay = tonumber(fields.delay) or 5
    local despawn = fields.despawn or "false"

    meta:set_string("mob", mob)
    meta:set_int("radius", radius)
    meta:set_int("count", count)
    meta:set_int("delay", delay)
    meta:set_string("despawn", despawn)
    meta:set_int("time_entered", 0) 
    meta:set_string("infotext", "Spawning: " .. mob .. " | Cap: " .. count .. " | Despawn: " .. despawn)
    
    minetest.chat_send_player(name, "Dungeon configuration successfully saved!")
    return true
end)
