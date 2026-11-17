local _, br = ...

-- Spell List Loader
-- Loads expansion-specific spell lists lazily:
--   Global.lua          (always, once)
--   CLASS/Class.lua     (once per login; class never changes mid-session)
--   CLASS/SpecName.lua  (once per spec; cached so spec re-visits skip the disk read)
--
-- Classic/TBC have no spec system (br.client.rules.hasSubSpecs == false):
--   only Global.lua + CLASS/Class.lua are loaded.
-- MOP/Retail (br.client.rules.hasSubSpecs == true):
--   Global.lua + CLASS/Class.lua + CLASS/<SpecName>.lua are loaded.

if br.lists == nil then br.lists = {} end

-- Set of spec names already loaded this session, e.g. { Balance=true, Feral=true }
br.lists._loadedSpecs = br.lists._loadedSpecs or {}

-- ---------------------------------------------------------------------------
-- Internal helpers
-- ---------------------------------------------------------------------------

local function getFilesLocation()
    return br.functions.misc:getAddonPath()
end

-- Spell list files read bare globals through br.game (BR's versions: expansion shims, unlocker functions)
local function loadFile(path, label)
    local data = br.game.ReadFile(path)
    if data then
        local func = assert(loadstring(data, label))
        setfenv(func, setmetatable({}, {__index = br.game}))
        func(nil, br)
        return true
    end
    return false
end

-- Strips spaces so "Beast Mastery" → "BeastMastery" for file lookup
local function sanitizeSpecName(name)
    return (name:gsub("%s+", ""))
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

-- Called once after the unlocker is ready. Loads Global.lua + the player's
-- current class (and spec, on MOP/Retail).
function br.lists:loadExpansionSpells()
    local expansion = br.client.flavour
    if not expansion or expansion == "Unknown" then
        local label = expansion or "Unknown"
        br.log:warning(label .. " spell lists not yet implemented!")
        return
    end

    local base, sep = getFilesLocation()
    local expBase = base .. sep .. "Expansions" .. sep .. expansion

    -- 1. Global.lua — always loaded first; initialises br.lists.spells
    local globalPath = expBase .. sep .. "Global.lua"
    if not loadFile(globalPath, expansion .. " Global") then
        br.log:error(expansion .. " spell lists not found (" .. globalPath .. ")")
        return
    end

    br.game.print("Loading " .. expansion .. " spell lists...")

    -- 2. CLASS/Class.lua
    local class = br.game.select(2, br.game.UnitClass("player"))
    if class then
        local classPath = expBase .. sep .. class .. sep .. "Class.lua"
        if not loadFile(classPath, expansion .. " " .. class .. " Class") then
            br.log:warning(class .. " Class.lua not found for " .. expansion)
        end
        -- a class with no list yet still gets an (empty) one: the spell compiler reads it for every profile
        br.lists.spells[class] = br.lists.spells[class] or { Shared = {} }
    end

    -- 3. CLASS/SpecName.lua — only on expansions with a spec system
    if br.client.rules.hasSubSpecs then
        local specName = sanitizeSpecName(br.loader.selectedSpec or "")
        if specName ~= "" then
            br.lists:loadSpecSpells(specName)
        end
    end
end

-- The spec's file name: its key in br.lists.spec, found by spec ID. The client's own spec name is translated
-- (Feral is "Wildheit" on a German client), so it is only the fallback while no spec ID is known.
local function specFileName(class, clientName)
    local specID = br.loader and br.loader.selectedSpecID
    for name, id in pairs(br.lists.spec and br.lists.spec[class] or {}) do
        if id == specID then return name end
    end
    return clientName
end

-- Lazy-loads a single spec file. Safe to call multiple times; skips if already
-- loaded this session. Only meaningful when br.client.rules.hasSubSpecs == true.
function br.lists:loadSpecSpells(specName)
    if not br.client.rules.hasSubSpecs then return end

    local class = br.game.select(2, br.game.UnitClass("player"))
    if not class then return end
    specName = specFileName(class, sanitizeSpecName(specName))
    if specName == "" or br.lists._loadedSpecs[specName] then return end

    local base, sep = getFilesLocation()
    local expBase = base .. sep .. "Expansions" .. sep .. br.client.flavour

    local specPath = expBase .. sep .. class .. sep .. specName .. ".lua"
    -- tried once, found or not: a spec with no file (a class's Initial) would warn on every profile load
    br.lists._loadedSpecs[specName] = true
    if not loadFile(specPath, br.client.flavour .. " " .. class .. " " .. specName) then
        br.log:warning(specName .. ".lua not found for " .. class .. " in " .. br.client.flavour)
    end
end
