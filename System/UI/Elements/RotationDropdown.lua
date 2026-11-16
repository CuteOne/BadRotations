local DiesalGUI = _G.LibStub("DiesalGUI-1.0")
local _, br = ...
function br.ui:createRotationDropdown(parent, itemlist, tooltip)
    local newDropdown = DiesalGUI:Create("Dropdown")
    local text = "Rotation"

    newDropdown:SetParent(parent.titleBar)
    newDropdown:SetPoint("TOPRIGHT", parent.closeButton, "TOPLEFT", 0, -2)

    newDropdown:SetList(itemlist)

    -- The selected profile (settingsManagement:loadSelection sets a valid one); the first when it isn't
    local drop = br.data.settings[br.loader.selectedSpec][text .. "Drop"]
    if drop == nil or drop > #itemlist then br.data.settings[br.loader.selectedSpec][text .. "Drop"] = 1 end
    -- Set Values
    local value = br.data.settings[br.loader.selectedSpec][text .. "Drop"]
    br.loader.selectedProfile = value
    br.loader.selectedProfileName = itemlist[value]
    newDropdown:SetValue(value)

    newDropdown:SetEventListener(
        "OnValueChanged",
        function(this, event, key, value, selection)
            if br.game.UnitAffectingCombat("player") then
                br.log:warning("Unable to change profile in combat. Please try again when combat ends.")
            else
                -- Save the current profile before switching (saving after would write it into the new one)
                br.ui.settingsManagement:saveIfLoaded(true)
                br.data.settings[br.loader.selectedSpec][text .. "Drop"] = key
                br.data.settings[br.loader.selectedSpec][text .. "DropValue"] = value
                br.loader.selectedProfile = key
                br.loader.selectedProfileName = value
                br.ui.settingsManagement:saveSelection()
                br.bootstrap:reloadProfile()
            end
        end
    )
    if tooltip then br.ui.elementOptions.cursorTooltip(newDropdown, tooltip) end

    newDropdown:ApplySettings()

    parent:AddChild(newDropdown)

    return newDropdown
end
