local _, br = ...
br.ui.minimapButton = br.ui.minimapButton or {}
local minimapButton = br.ui.minimapButton

-- Minimap Button
function br.ui:MinimapButton()
	-- Function to define the shapes of the minimap
	local function defineMinimapShapes()
		return {
			["ROUND"] = {true,true,true,true},
			["SQUARE"] = {false,false,false,false},
			["CORNER-TOPLEFT"] = {false,false,false,true},
			["CORNER-TOPRIGHT"] = {false, false, true, false},
			["CORNER-BOTTOMLEFT"] = {false, true, false, false},
			["CORNER-BOTTOMRIGHT"] = {true, false, false, false},
			["SIDE-LEFT"] = {false, true, false, true},
			["SIDE-RIGHT"] = {true,false,true,false},
			["SIDE-TOP"] = {false,false,true,true},
			["SIDE-BOTTOM"] = {true,true,false,false},
			["TRICORNER-TOPLEFT"] = {false,true,true,true},
			["TRICORNER-TOPRIGHT"] = {true,false,true,true},
			["TRICORNER-BOTTOMLEFT"] = {true,true,false,true},
			["TRICORNER-BOTTOMRIGHT"] = {true,true,true,false},
		}
	end

	-- Function to calculate the position based on a given angle
	local function calculatePosition(angle)
		local x, y, q = math.cos(angle), math.sin(angle), 1
		if x < 0 then q = q + 1 end
		if y > 0 then q = q + 2 end
		return x, y, q
	end

	-- Function to set the position of the minimap button based on calculations
	local function setPosition(self, x, y, q, quad_table)
		local w = (br.game.Minimap:GetWidth() / 2) + 5
		local h = (br.game.Minimap:GetHeight() / 2) + 5
		if quad_table[q] then
			x, y = x * w, y * h
		else
			-- Calculate the radius based on the Minimap's width and height
			local radiusw = math.sqrt(2 * (w)^2) - 10
			local radiush = math.sqrt(2 * (h)^2) - 10

			-- Clamp the x and y values to ensure they are within the Minimap's bounds
			x = math.max(-w, math.min(x * radiusw, w))
			y = math.max(-h, math.min(y * radiush, h))
		end
		br.data.settings.minimapButton.pos.x = x
		br.data.settings.minimapButton.pos.y = y
		self:ClearAllPoints()
		self:SetPoint("CENTER", br.game.Minimap, "CENTER", x, y)
	end

	-- Define minimap shapes
	local minimap_shape_quads = defineMinimapShapes()

	-- Update button position based on shape and angle
	local function update_position(self, position)
		local angle = math.rad(position or 225)
		local x, y, q = calculatePosition(angle)
		local shape = br.game.GetMinimapShape and br.game.GetMinimapShape() or "ROUND"
		local quad_table = minimap_shape_quads[shape]
		setPosition(self, x, y, q, quad_table)
	end

	-- local dragMode = nil -- "free", nil
	local function moveButton(self)
		local centerX, centerY = br.game.Minimap:GetCenter()
		local x, y = br.game.GetCursorPosition()
		x, y = x / self:GetEffectiveScale(), y / self:GetEffectiveScale()
		local pos = math.deg(math.atan2(y - centerY, x - centerX)) % 360
		update_position(self, pos)
	end

	-- Function to create the MinimapButton and set its properties
	local function createMinimapButton()
		br.ui.minimapButton.frame = br.game.CreateFrame("Button", "BadRotationsButton", br.game.Minimap)
		br.ui.minimapButton.frame:SetHeight(25)
		br.ui.minimapButton.frame:SetWidth(25)
		br.ui.minimapButton.frame:SetFrameStrata("MEDIUM")
		local x, y
		if not br.data.settings.minimapButton then
			x = 75.70
			y = -6.63
		else
			x = br.data.settings.minimapButton.pos.x or 75.70
			y = br.data.settings.minimapButton.pos.y or -6.63
		end
		-- Ensure explicit anchoring to the Minimap and validate x/y
		br.ui.minimapButton.frame:ClearAllPoints()
		if type(x) == "number" and type(y) == "number" and br.game.Minimap then
			br.ui.minimapButton.frame:SetPoint("CENTER", br.game.Minimap, "CENTER", x, y)
		else
			br.ui.minimapButton.frame:SetPoint("CENTER", br.game.Minimap or br.game.UIParent, "CENTER", 75.70, -6.63)
		end
		br.ui.minimapButton.frame:SetMovable(true)
		br.ui.minimapButton.frame:SetUserPlaced(true)
		br.ui.minimapButton.frame:SetNormalTexture("Interface\\HelpFrame\\HotIssueIcon.blp")
		br.ui.minimapButton.frame:SetPushedTexture("Interface\\HelpFrame\\HotIssueIcon.blp")
		br.ui.minimapButton.frame:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-Background.blp")
	end

	local function handleOnMouseDown(self, button)
		if button == "RightButton" then
			br.ui:toggleWindow("profile")
		end
		if button == "MiddleButton" then
			if br.ui.window.help.parent == nil then
				br.ui:createHelpWindow()
			else
				br.ui:toggleWindow("help")
			end
		end
		if br.game.IsShiftKeyDown() and br.game.IsAltKeyDown() then
			self:SetScript("OnUpdate", moveButton)
		end
	end

	local function handleOnMouseUp(self)
		self:SetScript("OnUpdate", nil)
	end

	local function handleOnClick(self, button)
		if not br.unlocked then
			br.log:error("Cannot start: BR can not complete loading. Please check requirements.")
		end
		if button == "LeftButton" then
			if br.game.IsShiftKeyDown() and not br.game.IsAltKeyDown() then
				if br.data.settings[br.loader.selectedSpec].toggles["Main"] == 1 then
					br.data.settings[br.loader.selectedSpec].toggles["Main"] = 0
					br.ui.toggles.mainButton:Hide()
				else
					br.data.settings[br.loader.selectedSpec].toggles["Main"] = 1
					br.ui.toggles.mainButton:Show()
				end
			elseif not br.game.IsShiftKeyDown() and not br.game.IsAltKeyDown() then
				br.ui:toggleWindow("config")
			end
		end
	end

	local function handleOnEnter(self)
		br.game.GameTooltip:SetOwner(br.game.Minimap, "ANCHOR_CURSOR", 50, 50)
		br.game.GameTooltip:SetText("BadRotations", 214 / 255, 25 / 255, 25 / 255)
		br.game.GameTooltip:AddLine("by CuteOne")
		br.game.GameTooltip:AddLine("Left Click to toggle config frame.", 1, 1, 1, true)
		br.game.GameTooltip:AddLine("Shift+Left Click to toggle toggles frame.", 1, 1, 1, true)
		br.game.GameTooltip:AddLine("Alt+Shift+LeftButton to drag.", 1, 1, 1, true)
		br.game.GameTooltip:AddLine("Right Click to open profile options.", 1, 1, 1, true)
		br.game.GameTooltip:AddLine("Middle Click to open help frame.", 1, 1, 1, true)
		br.game.GameTooltip:Show()
	end

	local function handleOnLeave(self)
		br.game.GameTooltip:Hide()
	end

	createMinimapButton()
	br.ui.minimapButton.frame:SetScript("OnMouseDown", handleOnMouseDown)
	br.ui.minimapButton.frame:SetScript("OnMouseUp", handleOnMouseUp)
	br.ui.minimapButton.frame:SetScript("OnClick", handleOnClick)
	br.ui.minimapButton.frame:SetScript("OnEnter", handleOnEnter)
	br.ui.minimapButton.frame:SetScript("OnLeave", handleOnLeave)
end

br.lifecycle:onStart(10, "minimap button", function() br.ui:MinimapButton() end)
