local _, br = ...
br.engines.lootEngine = br.engines.lootEngine or {}
local lootEngine = br.engines.lootEngine

-----------------------------------------Loot Engine--------------------------------------
if not lootEngine.metaTable then
	-- Localizing commonly used functions
	local tinsert, tremove, GetTime = br.game.tinsert, br.game.tremove, br.game.GetTime
	local ClearTarget = br.game.ClearTarget
	-- The functions an unlocker adapter may install (CanLootUnit, InteractUnit, the Unit* reads) are looked up in
	-- br.game when called, never kept from load: Veil's adapter installs its own on BR's first pulse, after this file
	-- loads. A CanLootUnit kept from load was the client's, which doesn't take Veil's GUIDs and answered no, so
	-- lootCount dropped every corpse as looted and BR never looted one (2026-11-15: Loot.log re-listed a Burning Blade
	-- Augur as lootable every 0.5 s, no interact; broken since 2026-11-11, when the Veil loader's stand-ins left _G).

	local MAX_LOOT_OPENS = 3    -- Times we may OPEN a corpse's loot window while loot still
	                           -- remains (with bag space) before treating the leftover as a
	                           -- unique/quest/already-owned item we can't take, and skipping it.
	local WINDOW_TIMEOUT = 1.0 -- Seconds to wait for LOOT_OPENED after an interact before
	                           -- releasing the in-flight state and retrying (was an implicit 3s stall).
	local REINTERACT_GAP = 1.0 -- Seconds after an interact or a window close before the same corpse
	                           -- is interacted again. Right at LOOT_CLOSED, CanLootUnit can still say
	                           -- loot is left (fast-loot addons): BRLoot.log 2026-10-12 had re-interacts
	                           -- 0.1 s after a close, on corpses with nothing left.

	-- Note: lootable table is managed by EnemiesEngine (br.engines.enemiesEngine.lootable)
	lootEngine.lootUnit = nil         -- Current unit to loot
	lootEngine.lootGUID = nil         -- GUID of the unit we last fired an interact on
	lootEngine.windowGUID = nil       -- Corpse the open loot window belongs to (BR's or the player's)
	lootEngine.oldMessage = nil       -- For debug message tracking
	lootEngine.lastBagWarning = 0     -- Throttle bag full warnings
	lootEngine.lootAttempts = {}      -- Last interact or window close per GUID (paces re-interacts)
	lootEngine.lootOpenCount = {}     -- Times the loot window opened per GUID (unique-item detection)
	lootEngine.lootSkipList = {}      -- GUIDs to skip this session (loot that can't be taken)
	lootEngine.isLooting = false      -- Interact fired, awaiting loot window
	lootEngine.lootWindowOpen = false -- Track if loot window is currently open
	lootEngine.lootShown = false      -- LOOT_READY/LOOT_OPENED already handled for this loot
	lootEngine.windowClosedAt = 0     -- GetTime() the last loot window closed (anyone's)
	lootEngine.windowOpenedAt = nil   -- GetTime() the last loot window opened (anyone's)
	lootEngine.lootStartTime = 0      -- GetTime() the current interact was fired (timeout ref)
	lootEngine.metaTable = {}         -- MetaTable for the engine
	lootEngine.metaTable.__index = {
		name = "Loot Engine",
		author = "CuteOne",
	}

	setmetatable(lootEngine, lootEngine.metaTable)

	-- Debug function: every line goes to Loot.log; only lines given chat text (true: the same text)
	-- also show as a system line under Addon Debug Messages. Each step in chat was spam. A message
	-- isn't repeated in a row.
	function lootEngine:debug(message, chat)
		if message and self.oldMessage ~= message then
			self.oldMessage = message
			if br.debug.loot then br.debug.loot:line(message) end
			if chat then br.log:systemDebug("<LootEngine> " .. (chat == true and message or chat)) end
		end
	end

	-- The short corpse tag the debug lines use (different corpses of the same mob differ)
	function lootEngine:tag(guid)
		return br.debug.loot and br.debug.loot:tag(guid) or ""
	end

	-- "N.N yd centre to centre (flat ..., height ..., its reach ..., bounding ...)" for the debug lines:
	-- the distance the interact range is checked on (range:isInInteractRange), and its parts
	function lootEngine:edgeText(unit)
		local range, misc = br.functions.range, br.functions.misc
		local function plain(n) return misc:plainNumber(n) end
		local centre, flat, dz = range:getCenterDistance("player", unit)
		if not centre then return "no position" end
		local bounding = br.game.UnitBoundingRadius and br.game.UnitBoundingRadius(unit)
		return ("%.1f yd centre to centre (flat %.1f, height %+.1f, its reach %.1f%s)"):format(plain(centre),
			plain(flat), plain(dz), plain(range:getCombatReach(unit)),
			bounding and (", bounding %.1f"):format(plain(bounding)) or "")
	end

	-- The lootable corpse with this GUID (a unit the enemies engine keeps), or nil
	function lootEngine:corpseFor(guid)
		if guid == nil then return nil end
		for unit, entry in pairs(br.engines.enemiesEngine.lootable) do
			if entry.guid == guid then return unit end
		end
	end

	-- Check if available bag slots, return number of free slots
	function lootEngine:emptySlots()
		local openSlots = 0
		for i = 0, 4 do -- Check each bag
			local numBagSlots = br.game.C_Container.GetContainerNumSlots(i)
			if numBagSlots > 0 then -- Only look for slots if bag present
				openSlots = openSlots + select(1, br.game.C_Container.GetContainerNumFreeSlots(i))
			end
		end
		return openSlots
	end

	-- Count lootable units and set the next loot target
	function lootEngine:lootCount()
		local lootCount = 0
		self.lootUnit = nil
		local closestUnit = nil
		local closestDistance = 999

		-- Use the lootable table from EnemiesEngine
		local lootableTable = br.engines.enemiesEngine.lootable
		for k, v in pairs(lootableTable) do
			if v ~= nil and v.unit ~= nil and v.guid ~= nil then
				local thisUnit = v.unit
				local thisGUID = v.guid
				-- Verify the unit still exists and has loot
				if br.functions.unit:GetObjectExists(thisUnit) then
					local hasLoot = br.game.CanLootUnit(thisGUID)
					if hasLoot then
						-- Ignore (but keep) GUIDs we've skip-listed this session so a blocked
						-- unique item never starves looting of other nearby corpses.
						if not self.lootSkipList[thisGUID] then
							lootCount = lootCount + 1
							-- Find the closest lootable unit instead of just the first
							local distance = br.functions.range:getDistance(thisUnit)
							if distance < closestDistance then
								closestDistance = distance
								closestUnit = thisUnit
							end
						end
					else
						-- No longer has loot, remove from table
						lootableTable[k] = nil
					end
				else
					-- Unit no longer exists, remove from table
					lootableTable[k] = nil
				end
			end
		end

		-- Set the closest unit as the loot target
		if closestUnit then
			self.lootUnit = closestUnit
		end

		return lootCount
	end

	-- An interact whose loot window never opened within WINDOW_TIMEOUT is released so it can be
	-- retried: a window that fails to open is a range/LoS/timing miss, NOT a blocked item, so it
	-- never counts toward the skip logic. Checked on every auto-loot pass, not only when a corpse is
	-- picked: BRLoot.log 2026-10-12 had one held for 315 s while no corpse was lootable, and windows
	-- the player opened meanwhile were counted as BR's.
	function lootEngine:releaseStaleInteract(now)
		if not self.isLooting or self.lootWindowOpen or (now - self.lootStartTime) <= WINDOW_TIMEOUT then return end
		self:debug("Interact on " .. lootEngine:tag(self.lootGUID) .. " produced no loot window in "
			.. ("%.1f"):format(now - self.lootStartTime) .. "s - will retry", true)
		self.isLooting = false
		self.lootGUID = nil
	end

	-- True while a loot window is open or closed under REINTERACT_GAP ago (anyone's window: BR's, the
	-- tracker's or the player's). Another interact then gets "Item is already being used" or nothing.
	function lootEngine:isWindowBusy(now)
		return self.lootWindowOpen or (now or GetTime()) - self.windowClosedAt < REINTERACT_GAP
	end

	-- The corpse a loot window belongs to: BR's interact, else the game's loot source (a window the
	-- player opened, e.g. skinning). Nil when the client can't say (no GetLootSourceInfo, or a
	-- fast-loot addon already emptied the slots).
	function lootEngine:windowSource()
		if self.lootGUID then return self.lootGUID end
		local getSource, numItems = br.game.GetLootSourceInfo, br.game.GetNumLootItems
		if not getSource or not numItems then return nil end
		for slot = 1, numItems() or 0 do
			local guid = getSource(slot)
			if guid and br.functions.misc:canUseValue(guid) then return guid end
		end
	end

	-- Main looting logic
	function lootEngine:getLoot(lootUnit)
		if not lootUnit then
			self:debug("getLoot called with nil unit")
			return
		end

		-- Verify unit still exists
		if not br.functions.unit:GetObjectExists(lootUnit) then
			self:debug("Loot unit no longer exists")
			self.lootUnit = nil
			return
		end

		local now = GetTime()

		-- A loot window is up: LOOT_OPENED cleared isLooting, so without this the next pass
		-- interacted with the same corpse again and counted a second open toward MAX_LOOT_OPENS.
		if self.lootWindowOpen then return end

		-- While still waiting on a window, do nothing.
		self:releaseStaleInteract(now)
		if self.isLooting then return end

		local unitGUID = br.game.UnitGUID(lootUnit)
		if not unitGUID then
			self:debug("Could not get GUID for loot unit")
			return
		end

		-- Verify unit still has loot; if it's been fully looted, clear its tracking.
		if not br.game.CanLootUnit(unitGUID) then
			self:debug("Unit no longer has loot available")
			if br.engines.enemiesEngine.lootable[lootUnit] then
				br.engines.enemiesEngine.lootable[lootUnit] = nil
			end
			self.lootOpenCount[unitGUID] = nil
			self.lootUnit = nil
			return
		end

		-- Already skip-listed: drop the selection and move on.
		if self.lootSkipList[unitGUID] then
			self.lootUnit = nil
			return
		end

		-- Unique/blocked-item detection. We only reach here when the corpse STILL has
		-- loot. If we've already OPENED its loot window MAX_LOOT_OPENS times and have bag
		-- space, the leftover can't be taken (unique / quest / already owned) — skip it
		-- so it doesn't loop forever. This counts *successful window opens*, never failed
		-- interacts, so a corpse that is merely out of range is retried indefinitely
		-- rather than being wrongly blacklisted (the old attempt-count bug).
		if (self.lootOpenCount[unitGUID] or 0) >= MAX_LOOT_OPENS and self:emptySlots() > 0 then
			self:debug("Skipping " .. (br.game.UnitName(lootUnit) or "unknown") .. " - loot remained after "
				.. MAX_LOOT_OPENS .. " window opens (likely a unique/quest item)", true)
			self.lootSkipList[unitGUID] = true
			if br.engines.enemiesEngine.lootable[lootUnit] then
				br.engines.enemiesEngine.lootable[lootUnit] = nil
			end
			self.lootUnit = nil
			return
		end

		-- Just interacted, or its window just closed: let CanLootUnit catch up first.
		if now - (self.lootAttempts[unitGUID] or -REINTERACT_GAP) < REINTERACT_GAP then
			self:debug("Waiting on " .. lootEngine:tag(unitGUID) .. ": interacted or closed under "
				.. REINTERACT_GAP .. "s ago")
			return
		end

		-- Range + line of sight. An interact from too far opens no window and costs a retry.
		if not br.functions.range:isInInteractRange(lootUnit) then
			self:debug("Loot unit not yet in interact range: " .. lootEngine:edgeText(lootUnit))
			return
		end
		if not br.functions.misc:getLineOfSight("player", lootUnit) then
			self:debug("No line of sight to loot unit")
			return
		end

		-- Respect rotation pause states (dead/eating/drinking/pause-mode/etc.).
		if br.functions.misc:pause(true) then return end

		-- Fire the interact. InteractUnit/ObjectInteract take the unit directly, so we
		-- never change the player's target to loot (no ClearTarget cleanup needed).
		local interactFunc = br.game.InteractUnit or br.game.ObjectInteract
		if not interactFunc then
			self:debug("ERROR: No interact function available (InteractUnit or ObjectInteract)", true)
			return
		end

		local name = br.game.UnitName(lootUnit) or "unknown"
		self:debug("Looting " .. name .. " " .. lootEngine:tag(unitGUID) .. " at " .. lootEngine:edgeText(lootUnit),
			"Looting " .. name)
		self.lootGUID = unitGUID
		self.lootShown = false
		self.lootAttempts[unitGUID] = now
		self.isLooting = true
		self.lootStartTime = now
		interactFunc(lootUnit)
		if br.debug.cast then br.debug.cast:noteInteract("loot") end
		-- Manual looting (when the game's auto-loot cvar is off) is handled by LOOT_OPENED.
	end

	-- Auto-loot functionality (called from rotation loop)
	function lootEngine:autoLoot()
		if not br.functions.misc:getOptionCheck("Auto Loot") then return end

		-- Single pacing throttle, driven by the "Auto Loot" spinner (delay in seconds). First, so the
		-- checks below (stealth auras, a bag scan) run at that pace rather than every tick; the
		-- in-flight isLooting/window state machine in getLoot prevents interact spam.
		local delay = br.functions.misc:getValue("Auto Loot")
		if not delay or delay <= 0 then delay = 0.5 end
		if not br.functions.misc:useTimer("autoLoot", delay) then return end
		self:releaseStaleInteract(GetTime())

		-- Combat policy: loot out of combat, or solo in combat only when no enemies are within
		-- 10y (e.g. AoE farming where the mobs we're looting are already dead). Never in combat in a
		-- group: the fight goes on elsewhere (2026-10-26, Gruul's Lair: Maulgar was looted with his
		-- council 23-34 yd away, the window up 7 s). getLoot doesn't block on combat, so this single
		-- gate governs the policy.
		if br.functions.misc:isInCombat("player") then
			if br.functions.unit:isInGroup() then return end
			local nearbyEnemies = br.engines.enemiesEngineFunctions:getEnemies("player", 10)
			if nearbyEnemies and nearbyEnemies[1] ~= nil then
				return
			end
		end

		-- Player-state gates (cheapest first).
		if br.game.UnitCastingInfo("player") ~= nil or br.game.UnitChannelInfo("player") ~= nil then return end -- don't interrupt casting
		-- ...nor a cast BR has just sent: its cast bar only shows once the game answers, a round trip on
		-- (2026-10-26: the after-fight Healing Wave went out the frame the corpse was clicked, and the
		-- click interrupted it)
		local _, _, sentAt = br.engines.cast:getLastSend()
		if sentAt and br.game.GetTime() - sentAt < br.functions.misc:getRoundTripHold() then return end
		if br.game.IsMounted("player") then return end                                                  -- don't loot while mounted
		if br.game.GetUnitSpeed("player") > 0 then return end                                            -- don't loot while moving
		if br.game.UnitIsDeadOrGhost("player") then return end                                           -- don't loot while dead

		-- Looting interacts with the corpse, which breaks Stealth/Prowl. Don't auto-loot
		-- while stealthed at all — respect the player's intent to stay hidden (whether for
		-- a nearby hostile, an opener, or any other reason); breaking it to grab loot would
		-- drop stealth and can get us detected and aggro'd.
		--
		-- By the player's buffs in the spell list: a class without one has no key (prowl on a
		-- Rogue, stealth on a Druid), and ranked Prowl resolves to the rank in use.
		local aura = br.functions.aura
		if aura:isBuffUp("prowl") or aura:isBuffUp("stealth") or aura:isBuffUp("shadowmeld") or aura:isBuffUp("vanish") then
			return -- stealthed: don't break it to loot
		end

		-- Bag space.
		if self:emptySlots() == 0 then
			local now = GetTime()
			if (now - self.lastBagWarning) > 30 then -- warn at most once per 30s
				br.ui.chatOverlay:Show("Bags are full, nothing will be looted!")
				self.lastBagWarning = now
			end
			return
		end

		-- Pick the closest lootable corpse (skip-listed GUIDs are ignored) and loot it.
		if self:lootCount() == 0 then return end
		if self.lootUnit then
			self:getLoot(self.lootUnit)
		end
	end

	-- Clean up stale loot attempts (prevent memory leak)
	function lootEngine:cleanupAttempts()
		local now = GetTime()
		for guid, timestamp in pairs(self.lootAttempts) do
			-- Remove attempts older than 30 seconds and reset their retry count
			-- (allows re-attempting a GUID encountered again after a long absence)
			if (now - timestamp) > 30 then
				self.lootAttempts[guid] = nil
				self.lootOpenCount[guid] = nil
				-- Note: lootSkipList entries are intentionally kept for the session
			end
		end
	end

	-- Get statistics about current loot state
	function lootEngine:getStats()
		local stats = {
			lootableCount = 0,
			freeSlots = self:emptySlots(),
			currentTarget = self.lootUnit,
			attemptsTracked = 0,
		}

		-- Count lootable units
		for k, _ in pairs(br.engines.enemiesEngine.lootable) do
			if br.engines.enemiesEngine.lootable[k] ~= nil then
				stats.lootableCount = stats.lootableCount + 1
			end
		end

		-- Count tracked attempts
		for _ in pairs(self.lootAttempts) do
			stats.attemptsTracked = stats.attemptsTracked + 1
		end

		return stats
	end

	-- Handle manual looting when Auto Loot game option is disabled
	function lootEngine:manuallyLootAll()
		if not br.game.LootFrame:IsShown() then return end

		local numItems = br.game.GetNumLootItems()
		if numItems == 0 then return end

		self:debug("Manually looting " .. numItems .. " items")

		-- Loot all items
		for slot = 1, numItems do
			if br.game.LootSlotHasItem(slot) then
				br.game.LootSlot(slot)
			end
		end

		-- Close loot window
		br.game.CloseLoot()
	end

	-- Handle Bind on Pickup confirmation
	function lootEngine:confirmBindOnPickup(slot)
		-- Get info about the item being looted
		local itemLink = br.game.GetLootSlotLink(slot)
		if itemLink then
			self:debug("Auto-confirming BoP loot: " .. itemLink, true)
		else
			self:debug("Auto-confirming BoP loot at slot " .. slot, true)
		end

		-- Confirm the binding
		br.game.ConfirmLootSlot(slot)

		-- After confirming BoP, check if we need to manually loot remaining items
		if br.game.GetCVar("AutoLootDefault") == "0" then
			-- Small delay to allow the confirmation to process
			br.game.C_Timer.After(0.1, function()
				lootEngine:manuallyLootAll()
			end)
		end
	end

	-- Initialize the engine (called when addon loads)
	function lootEngine:init()
		self:debug("Loot Engine initialized")

		-- Periodic cleanup, every 30 seconds
		br.game.C_Timer.NewTicker(30, function() lootEngine:cleanupAttempts() end)

		-- Register for loot events
		-- The interact worked: loot is ready. LOOT_READY comes first, and with a fast-loot addon it
		-- can be the only one: the addon takes everything and closes the loot before LOOT_OPENED, so
		-- waiting for LOOT_OPENED alone timed out and interacted with the corpse again. Whichever
		-- comes first counts, once per interact.
		local function lootShown()
			lootEngine.lootWindowOpen = true
			lootEngine.windowOpenedAt = GetTime()
			lootEngine.isLooting = false
			if lootEngine.lootShown then return end
			lootEngine.lootShown = true
			lootEngine.windowGUID = lootEngine:windowSource()
			-- Where the window opened from, the player's windows too: the interact range on big corpses
			-- (2026-10-26: Gruul, reach 10, opened by hand at ~11 yd centre to centre; BR's rule is 5.5)
			local corpse = lootEngine.lootUnit or lootEngine:corpseFor(lootEngine.windowGUID)
			-- Count this successful open against the GUID we interacted with. Repeated
			-- opens with loot still remaining are how getLoot detects unlootable
			-- (unique/quest/already-owned) items — see MAX_LOOT_OPENS.
			if lootEngine.lootGUID then
				lootEngine.lootOpenCount[lootEngine.lootGUID] = (lootEngine.lootOpenCount[lootEngine.lootGUID] or 0) + 1
			end
			lootEngine:debug("Loot window opened" .. (lootEngine.lootGUID
				and (" (BR's interact on " .. lootEngine:tag(lootEngine.lootGUID) .. ")")
				or (" (not BR's interact) on " .. (lootEngine.windowGUID and lootEngine:tag(lootEngine.windowGUID) or "an unknown corpse")))
				.. (corpse and br.functions.unit:GetObjectExists(corpse) and (" at " .. lootEngine:edgeText(corpse)) or ""))

			-- Remove the unit from lootable table now that loot window opened successfully
			if lootEngine.lootUnit then
				-- Find and remove the unit from the lootable table (indexed by unit token)
				if br.engines.enemiesEngine.lootable[lootEngine.lootUnit] then
					br.engines.enemiesEngine.lootable[lootEngine.lootUnit] = nil
					lootEngine:debug("Removed " .. (br.game.UnitName(lootEngine.lootUnit) or "unknown") .. " from lootable table")
				end
			end

			-- If program Auto Loot is enabled and game Auto Loot is disabled, manually loot
			if br.functions.misc:getOptionCheck("Auto Loot") and br.game.GetCVar("AutoLootDefault") == "0" then
				-- Small delay to ensure loot frame is fully populated
				br.game.C_Timer.After(0.1, function()
					lootEngine:manuallyLootAll()
				end)
			end
		end

		local eventFrame = br.game.CreateFrame("Frame")
		pcall(eventFrame.RegisterEvent, eventFrame, "LOOT_READY") -- not on every client
		eventFrame:RegisterEvent("LOOT_OPENED")
		eventFrame:RegisterEvent("LOOT_CLOSED")
		eventFrame:RegisterEvent("LOOT_BIND_CONFIRM")
		eventFrame:SetScript("OnEvent", function(self, event, ...)
			if event == "LOOT_READY" or event == "LOOT_OPENED" then
				lootShown()

			elseif event == "LOOT_CLOSED" then
				lootEngine.lootWindowOpen = false
				lootEngine.lootShown = false
				lootEngine.isLooting = false
				lootEngine.lootStartTime = 0
				lootEngine.windowClosedAt = GetTime()
				-- If the corpse we just looted is now empty, clear its open-count so the
				-- tracking starts fresh next time. If loot remains (a blocked unique item),
				-- keep the count so getLoot can skip it after MAX_LOOT_OPENS.
				local lootLeft = lootEngine.lootGUID and br.game.CanLootUnit(lootEngine.lootGUID)
				if lootEngine.lootGUID and not lootLeft then
					lootEngine.lootOpenCount[lootEngine.lootGUID] = nil
				end
				-- The re-interact gap starts at every close, the player's windows too: right after a
				-- skinning window closed, CanLootUnit still said loot was left and BR interacted 0.2-0.5 s
				-- later for no window (BRLoot.log 2026-10-13).
				if lootEngine.windowGUID then lootEngine.lootAttempts[lootEngine.windowGUID] = GetTime() end
				lootEngine.windowGUID = nil
				lootEngine:debug("Loot window closed" .. (lootEngine.lootGUID
					and (", " .. lootEngine:tag(lootEngine.lootGUID) .. (lootLeft and " still has loot" or " emptied")) or ""))
				lootEngine.lootGUID = nil
				lootEngine.lootUnit = nil

			elseif event == "LOOT_BIND_CONFIRM" then
				-- Auto-confirm Bind on Pickup items when program Auto Loot is enabled
				local slot = ...
				if slot and br.functions.misc:getOptionCheck("Auto Loot") then
					lootEngine:confirmBindOnPickup(slot)
				end
			end
		end)
	end
end

br.lifecycle:onStart(40, "loot engine", function() lootEngine:init() end)
br.lifecycle:onTick(60, "auto loot", function() lootEngine:autoLoot() end)
