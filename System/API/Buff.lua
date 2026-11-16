---
-- These functions help in retrieving information about buffs.
-- Buff functions are the profile API table `buff` (br.api.profile.buff); profiles use it by name.
-- `spell` in the function represent the name in the buffs list (Spec, Shared Class, Shared Global Lists) defined in Expansions/<Flavour>/ (Global.lua, <CLASS>/Class.lua, <CLASS>/<Spec>.lua)
-- @module buff
local _, br = ...

-- A spell ID's place in a rank list (1 = rank 1), or nil when it isn't one of them
local function rankIndex(ranks, id)
    if id == nil then return nil end
    if type(ranks) ~= "table" then return ranks == id and 1 or nil end
    for i = 1, #ranks do
        if ranks[i] == id then return i end
    end
    return nil
end

br.api.build.buffs = function(buff, k, v)
    local buff = buff[k]
    -- The spell list entry (a rank list on ranked clients); v is set to its current rank at the
    -- start of every function, so a newly learned rank counts straight away
    local ref = v
    local function currentRank() return br.functions.spell:currentRank(ref) end
    v = currentRank()

    --- Cancel a buff.
    -- @function buff.<spell>.cancel
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    buff.cancel = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return end
        end
        if br.functions.aura:UnitBuffID(thisUnit, v, sourceUnit) ~= nil then
            br.functions.aura:cancelBuff(v)
        end
    end

    --- Get the count of a buff.
    -- @function buff.<spell>.count
    -- @treturn number
    buff.count = function()
        v = currentRank()
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        return tonumber(br.functions.aura:getBuffCount(v))
    end

    --- Check if a buff does NOT exists -- added for readablity into SIMC converted rotations
    -- @function buff.<spell>.down
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn boolean
    buff.down = function(thisUnit, sourceUnit)
        v = currentRank()
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return true end
        end
        return not buff.exists(thisUnit, sourceUnit)
    end

    --- Get the duration of a buff.
    -- @function buff.<spell>.duration
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn number
    buff.duration = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        return br.functions.aura:getBuffDuration(thisUnit, v, sourceUnit)
    end

    --- Check if a buff exists.
    -- @function buff.<spell>.exists
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn boolean
    buff.exists = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return false end
        end
        return br.functions.aura:UnitBuffID(thisUnit, v, sourceUnit) ~= nil
    end

    --- Check if a buff can be reacted to.
    -- @function buff.<spell>.react
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn boolean
    buff.react = function(thisUnit, sourceUnit)
        v = currentRank()
        thisUnit = thisUnit or "player"
        sourceUnit = sourceUnit or "player"
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return false end
        end
        return br.functions.aura:getBuffReact(thisUnit, v, sourceUnit)
    end

    --- Check if a buff should be refreshed.
    -- @function buff.<spell>.refresh
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @number[opt=0.3] share Due once this share of its duration or less is left (a wider share renews early)
    -- @treturn boolean
    buff.refresh = function(thisUnit, sourceUnit, share)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return false end
        end
        -- A stronger aura already holds this slot, so the game refuses a recast.
        if br.engines.cast:isAuraBounced(v, thisUnit) then return false end

        -- Classic: when sourceUnit is omitted, treat refresh checks as "any source".
        -- A higher rank already on the unit (same name, later in the rank list) is left alone; a lower rank,
        -- from anyone, is upgraded straight away. Ranks go by their place in the list, not their IDs (Mark of the
        -- Wild's rank 4 has a lower ID than rank 3). (If a rank ID ever misleads, the game refuses the cast and the
        -- aura-bounce memory holds it; an upgrade cast that leaves the lower rank there isn't asked for again:
        -- cast:rankUpgradeWanted.)
        if (br.client.rules.hasSpellRanks and sourceUnit == nil) then
            local auraInfo = br.functions.aura:UnitBuffID(thisUnit, v)
            local auraID = auraInfo and auraInfo.spellId
            -- The rank wanted on another unit is the one its level takes (a lower one when the game said it's too low
            -- level for yours, spell:rankForUnit), so that rank on it isn't "upgraded" again and again
            local want = v
            if thisUnit ~= "player" and not br.functions.unit:GetUnitIsUnit(thisUnit, "player") then
                want = br.functions.spell:rankForUnit(v, thisUnit) or v
            end
            -- (an aura rank the list doesn't have goes by ID, as before)
            local onRank, wantRank = rankIndex(ref, auraID), rankIndex(ref, want)
            if not (onRank and wantRank) then onRank, wantRank = auraID, auraID and want end
            if onRank and onRank > wantRank then
                return false
            end
            if onRank and onRank < wantRank
                and br.engines.cast:rankUpgradeWanted(thisUnit, auraID, v, ref)
            then
                return true
            end
            local remain = math.abs(br.functions.aura:getBuffRemain(thisUnit, v))
            local duration = br.functions.aura:getBuffDuration(thisUnit, v)
            return remain <= duration * (share or 0.3)
        end

        return buff.remain(thisUnit, sourceUnit) <= buff.duration(thisUnit, sourceUnit) * (share or 0.3)
    end

    --- Get the remaining time of a buff.
    -- @function buff.<spell>.remain
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn number
    buff.remain = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        return math.abs(br.functions.aura:getBuffRemain(thisUnit, v, sourceUnit))
    end

    --- Get the remaining time of a buff. (Duplicate of buff.spell.remain)
    -- @function buff.<spell>.remains
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn number
    buff.remains = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        return math.abs(br.functions.aura:getBuffRemain(thisUnit, v, sourceUnit))
    end

    --- Get the stack count of a buff.
    -- @function buff.<spell>.stack
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn number
    buff.stack = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        -- A buff that's on but doesn't stack reports 0 applications: count it as 1, as debuff.<spell>.stack does
        -- (buff.x.stack() > 0 was false while the buff was up)
        local stacks = br.functions.aura:getBuffStacks(thisUnit, v, sourceUnit)
        if stacks == 0 and br.functions.aura:UnitBuffID(thisUnit, v, sourceUnit) ~= nil then return 1 end
        return stacks
    end

    --- Get the maximum stack count of a buff.
    -- @function buff.<spell>.stackMax
    -- @string[opt="player"] thisUnit The unit to check.
    -- @string[opt="player"] sourceUnit "player": your own (on the player, a copy anyone cast on
    --   you counts, so a buff isn't recast over someone else's); "any": from anyone
    -- @treturn number
    buff.stackMax = function(thisUnit, sourceUnit)
        v = currentRank()
        if thisUnit == nil then thisUnit = 'player' end
        if sourceUnit == nil then sourceUnit = 'player' end
        if k == "bloodLust" then
            v = br.functions.aura:getLustID()
            if v == 0 then return 0 end
        end
        if not br.readers.common.auraMaxStacks then return 0 end
        return br.readers.common.auraMaxStacks[v] and (br.readers.common.auraMaxStacks[v][thisUnit] or 0) or 0
    end
end
