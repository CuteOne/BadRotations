local _, br = ...
br.unlockers = br.unlockers or {}
local unlockers = br.unlockers

br.unlockers.selected = "None"
-- The unlocker's own API table, set by its adapter (diagnostics list names from it)
br.unlockers.raw = nil
-- The unlocker's protected call, protect(fn, ...), on clients with secret values: BR's scripts,
-- timers and hooks run inside it so they may use those values (System/Secrets.lua). An adapter sets
-- it when its unlocker has one, as soon as its file loads (BR's frames get events before the first
-- pulse picks the adapter; Unlockers/daemonic.lua loads before this file, so it isn't reset here).
-- Without it, BR pauses on values it can't use.

-- Unlocker adapters, in priority order. Each adapter file (Unlockers/*.lua)
-- defines br.unlockers:<fn>(): it sets up its functions (written into br.game, they land in
-- br.unlockers.functions, Expansions/Layers.lua) and returns true only when its
-- unlocker is present, and returns false quietly otherwise. Detection and the
-- "no unlocker" case are handled here, not by any adapter. Unlockers/README.md is the contract.
local adapters = {
    { name = "NN",       fn = "NNUnlock" },
    { name = "Daemonic", fn = "DaemonicUnlock" },
}
local reportedNoUnlocker = false

-- Adapters that don't ship with BR (loaded alongside it by their unlocker)
-- register here. They're tried before the built-in ones, since they are only
-- present when their unlocker explicitly loaded them.
function unlockers:registerAdapter(name, unlock)
    table.insert(adapters, 1, { name = name, unlock = unlock })
end

-- The functions BR needs that the game doesn't have (Unlockers/README.md says what each returns). Once an
-- adapter is picked, the ones neither it nor the client provides are listed in unlockers.missing
-- (Session.log). UnitFlags, WorldToScreen and FaceDirection are optional: BR does without them (no unit
-- flag checks, no drawings, no /br disengage).
unlockers.needed = {
    "GetObjectCount", "GetObjectWithIndex", "GetObjectWithGUID", "ObjectPointer", "ObjectExists",
    "ObjectIsUnit", "ObjectIsGameObject", "ObjectID", "ObjectName",
    "ObjectPosition", "ObjectFacing", "UnitTarget", "UnitCreator", "UnitBoundingRadius", "UnitCombatReach",
    "TraceLine",
    "IsAoEPending", "CancelPendingSpell", "ClickPosition", "GetMousePosition", "ScreenToWorld",
    "ObjectInteract",
    "ReadFile", "WriteFile", "CreateDirectory", "DirectoryExists", "GetDirectoryFiles", "GetWoWDirectory",
}
unlockers.missing = {}
-- An adapter whose unlocker appends to files by itself sets unlockers.nativeAppend; for the others
-- append is done here, by reading the file and writing it back with the text added.
unlockers.nativeAppend = false
-- Once, when the adapter is picked (loadUnlockerAPI runs until one is)
local function emulateAppend()
    local write, read = br.client.base.WriteFile, br.client.base.ReadFile
    if unlockers.nativeAppend or write == nil or read == nil then return end
    br.client.overrides.WriteFile = function(path, text, append, ...)
        if append then
            local ok, current = pcall(read, path)
            -- a read that failed would turn the append into a write of the new text alone: the file kept, the
            -- caller told (false); a file not there yet reads nil and is made
            if not ok then return false end
            if type(current) == "string" then text = current .. text end
        end
        return write(path, text, false, ...)
    end
end

function unlockers:loadUnlockerAPI()
    local unlocked = false
    for _, adapter in ipairs(adapters) do
        local unlock = adapter.unlock or unlockers[adapter.fn]
        if unlock ~= nil and unlock(unlockers) then
            unlockers.selected = adapter.name
            unlocked = true
            break
        end
    end
    if unlocked then
        emulateAppend()
        for _, name in ipairs(unlockers.needed) do
            if unlockers.functions[name] == nil then unlockers.missing[#unlockers.missing + 1] = name end
        end
    end

    -- Called every pulse until an unlocker is found, so report only once.
    if not unlocked and not reportedNoUnlocker then
        reportedNoUnlocker = true
        br.game.print("No supported unlocker detected.")
    end

    if unlocked then
        -- Set Spell Queue Window to 400ms for smoother cast queueing.
        -- Save the player's original value first so we can restore it on logout.
        br.unlockers.origQueueWindow = br.game.C_CVar and br.game.C_CVar.GetCVar("SpellQueueWindow")
        br.game.RunMacroText("/console SpellQueueWindow 400")
        -- MEDIA PATH: the client only loads textures and fonts from its own Interface folder (paths
        -- to BR's own folder fail with "file not found", measured on Forever). The "3rd Party Files/Media"
        -- folder is copied to Interface\AddOns\Media; BR installed as a normal addon has its own copy.
        local DiesalStyle = br.game.LibStub("DiesalStyle-1.0")
        if DiesalStyle.SetMediaPath then
            DiesalStyle:SetMediaPath("Interface\\AddOns\\Media\\", "Interface\\AddOns\\BadRotations\\Libs\\DiesalStyle-1.0\\Media\\")
            DiesalStyle:ReloadMedia()
            if DiesalStyle.GetLoadingMedia and not DiesalStyle:GetLoadingMedia("texture", "DiesalGUIcons") then
                br.log:warning("BR's icons and fonts aren't installed: copy BadRotations' \"3rd Party Files\\Media\" folder"
                    .. " to Interface\\AddOns\\Media in your WoW folder, then /reload.")
            end
        end
    end
    return unlocked
end

-- On logout (and /reload): give the player back the Spell Queue Window BR changed
br.lifecycle:onLogout(10, "spell queue window", function()
    if unlockers.origQueueWindow then
        br.game.RunMacroText("/console SpellQueueWindow " .. unlockers.origQueueWindow)
    end
end)
