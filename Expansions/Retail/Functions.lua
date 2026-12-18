-- Retail WoW API Compatibility Layer
-- Handles API differences in Retail (Dragonflight/The War Within/etc.)
local _, br = ...

if not br.client.isRetail then return end

-- The unlocker's version of a game name, else the client's (Expansions/Layers.lua)
local base = br.client.base

-- Returns the effective spec id for the player (forces Initial for all classes below level 10 in Retail)
br.client.getEffectiveSpecID = function()
    local class  = select(2, br.game.UnitClass("player"))
    local level  = br.game.UnitLevel("player")
    local specID = br.game.C_SpecializationInfo.GetSpecializationInfo(br.game.C_SpecializationInfo.GetSpecialization())
    if level and level < 10
        and class and br.lists and br.lists.spec
        and br.lists.spec[class] and br.lists.spec[class].Initial
    then
        return br.lists.spec[class].Initial
    end
    return specID
end

-- Talent System - Retail uses C_Traits API (Dragonflight talent trees)
br.client.getTalentInfo = function(spec, spellTalents)
    local talents = {}

    -- Initial profiles (spec > 1400) don't have talents
    if spec > 1400 then return talents end

    local configId = base.C_ClassTalents and base.C_ClassTalents.GetActiveConfigID and base.C_ClassTalents.GetActiveConfigID()
    if not configId then return talents end

    local configInfo = base.C_Traits and base.C_Traits.GetConfigInfo and base.C_Traits.GetConfigInfo(configId)
    if not configInfo then return talents end

    -- Helper to get active talents from a node
    local function getActiveTalents(node, configId)
        local activeTalents = {}
        if not node.entryIDsWithCommittedRanks then return activeTalents end

        for _, entryID in pairs(node.entryIDsWithCommittedRanks) do
            local entryInfo = base.C_Traits.GetEntryInfo(configId, entryID)
            if entryInfo and entryInfo.definitionID then
                local definitionInfo = base.C_Traits.GetDefinitionInfo(entryInfo.definitionID)
                if definitionInfo and definitionInfo.spellID then
                    activeTalents[definitionInfo.spellID] = {
                        active = true,
                        rank = node.activeRank or 0
                    }
                end
            end
        end
        return activeTalents
    end

    -- Traverse all talent trees
    for _, treeId in pairs(configInfo.treeIDs) do
        local nodes = base.C_Traits.GetTreeNodes(treeId)
        if nodes then
            for _, nodeId in pairs(nodes) do
                local node = base.C_Traits.GetNodeInfo(configId, nodeId)
                if node then
                    local activeTalents = getActiveTalents(node, configId)

                    -- Process all entries in this node
                    for _, entryID in pairs(node.entryIDs or {}) do
                        local entryInfo = base.C_Traits.GetEntryInfo(configId, entryID)
                        if entryInfo and entryInfo.definitionID then
                            local definitionInfo = base.C_Traits.GetDefinitionInfo(entryInfo.definitionID)
                            if definitionInfo and definitionInfo.spellID then
                                local talentID = definitionInfo.spellID
                                if talentID then
                                    talents[talentID] = {
                                        active = activeTalents[talentID] and true or false,
                                        rank = activeTalents[talentID] and activeTalents[talentID].rank or 0,
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return talents
end

-- IsPlayerSpell / IsSpellKnown: deprecated in 11.2.0 (Retail's range for them ends there on
-- warcraft.wiki.gg); BR's known check (System/Functions/Spell.lua) still calls them. Where the client lacks
-- them, from C_SpellBook, as Blizzard's Deprecated_SpellBook.lua maps them. Clients that have them are untouched.
-- C_SpellBook is looked up when called: an unlocker installs its own after this file loads.
if not base.IsPlayerSpell then
    br.client.polyfills.IsPlayerSpell = function(spellID)
        return base.C_SpellBook.IsSpellKnown(spellID, 0) -- Enum.SpellBookSpellBank.Player
    end
end
if not base.IsSpellKnown then
    br.client.polyfills.IsSpellKnown = function(spellID, isPet)
        return base.C_SpellBook.IsSpellInSpellBook(spellID, isPet and 1 or 0, false) -- Pet 1, Player 0; no overrides
    end
end
