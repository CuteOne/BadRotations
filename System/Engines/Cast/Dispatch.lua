local _, br = ...
local cast = br.engines.cast
local E = cast.internal

-- Dispatch: failure reports, the cast itself (castingSpell), unit and range checks and
-- the AoE / single-target dispatchers.

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: printReport (failure messages after the gates)
--
-- Records why a cast was refused for "/br why" and, by the Debug Level,
-- prints it. Reads the call's unit and options from ctx (ctx.unit, ctx.debug, ctx.minUnits,
-- ctx.effectRng), set by createCastFunction. Always returns false.
-- ─────────────────────────────────────────────────────────────────────────────

-- Reason text -> code shown in "/br why" and the [CAST FAIL] prefix
local REPORT_CODES = {
	["No Unit"]               = "NO_UNIT",
	["Below Min Units"]       = "MIN_UNITS",
	["Below Min Units Facing"]= "MIN_UNITS_FACING",
	["Below Min Units Cone"]  = "MIN_UNITS_CONE",
	["Below Min Units Rect"]  = "MIN_UNITS_RECT",
	["No Shape"]              = "NO_SHAPE",
	["Not Dead"]              = "NOT_DEAD",
	["No Range"]              = "NO_RANGE",
	["Not Safe"]              = "NOT_SAFE",
	["Invalid Unit"]          = "INVALID_UNIT",
	["No Control"]            = "NO_CONTROL",
	["Cast Failed"]           = "CAST_FAILED",
	["Send Error"]            = "SEND_ERROR",
}

-- Seconds a spell is held after the game threw on its send (see the send in E.dispatch)
E.SEND_ERROR_HOLD = 2

-- Refusals that are part of normal play, not a problem
local EXPECTED_REPORTS = {
	["No Unit"] = true, ["Below Min Units"] = true, ["Below Min Units Facing"] = true,
	["Below Min Units Cone"] = true, ["Below Min Units Rect"] = true, ["No Range"] = true,
	["Not Safe"] = true, ["Invalid Unit"] = true, ["No Control"] = true,
}

-- One refusal line: an expected one to Gate.log, a problem to chat (isError: red)
local function reportLine(expected, spellID, reasonCode, isError, msg)
	if expected then return E.writeGateLine(spellID, reasonCode, br.functions.misc:plainText(msg)) end
	if isError then br.log:error(msg) else br.log:systemDebug(msg) end
end

function E.printReport(ctx, debugOnly, debugReason, thisCount)
	if debugReason == nil then debugReason = "" end
	local thisUnit, spellID, minUnits, effectRng = ctx.unit, ctx.spellID, ctx.minUnits, ctx.effectRng
	local reasonCode = REPORT_CODES[debugReason]
		or (debugReason ~= "" and tostring(debugReason):upper():gsub("[^A-Z0-9]+", "_") or "UNKNOWN")
	-- thisCount is a unit count for the min-units reasons, or a ready-made detail string.
	local refusalDetail
	if type(thisCount) == "string" then
		refusalDetail = "unit " .. tostring(thisUnit) .. ", " .. thisCount
	elseif thisCount ~= nil then
		refusalDetail = "count " .. tostring(thisCount)
	elseif thisUnit ~= nil then
		refusalDetail = "unit " .. tostring(thisUnit)
	end
	E.recordRefusal(spellID, reasonCode, refusalDetail)
	if ctx.debug then return false end -- never print for cast.able checks
	local prefix = "[CAST FAIL][" .. reasonCode .. "] "
	-- Routine refusals (no unit, not enough units, out of range, unsafe, out of sight, crowd controlled)
	-- are the cast system handling it: at Debug Level trace they go to Gate.log, never chat. The rest
	-- (cast failed, not dead, a profile mistake, ...) are problems, shown in chat.
	local expected = debugOnly or EXPECTED_REPORTS[debugReason] == true
	if E.showRefusal(expected and "expected" or "problem") then
		if debugReason == "No Unit" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — no unit found in " .. ctx.maxRange .. " yrds.")
		elseif debugReason == "Below Min Units" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — " .. tostring(thisCount) ..
				" enemies in " .. ctx.maxRange .. " yrds, need " .. minUnits .. ".")
		elseif debugReason == "Below Min Units Facing" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — " .. tostring(thisCount) ..
				" facing enemies in " .. ctx.maxRange .. " yrds, need " .. minUnits .. ".")
		elseif debugReason == "Below Min Units Cone" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — " .. tostring(thisCount) ..
				" enemies in " .. ctx.shape .. "° cone/" .. effectRng .. " yrds, need " .. minUnits .. ".")
		elseif debugReason == "Below Min Units Rect" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — " .. tostring(thisCount) ..
				" enemies in " .. effectRng .. "×" .. ctx.shape .. " yrd rect, need " .. minUnits .. ".")
		elseif debugReason == "No Shape" then
			reportLine(expected, spellID, reasonCode, true, prefix .. ctx.spellName .. " — a " .. tostring(thisCount) .. " cast needs its "
				.. (thisCount == "cone" and "angle in degrees" or "full width in yards")
				.. " after the reach: cast.<spell>." .. tostring(thisCount) .. "(reach, "
				.. (thisCount == "cone" and "angle" or "width") .. ", minUnits).")
		elseif debugReason == "Not Dead" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — unit is not dead.")
		elseif debugReason == "No Range" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — unit not in range"
				.. (type(thisCount) == "string" and (" (" .. thisCount .. ")") or "") .. ".")
		elseif debugReason == "Not Safe" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — not safe to AoE.")
		elseif debugReason == "Invalid Unit" then
			if cast:isRejected("los", nil, thisUnit) then
				reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — game reported unit out of line of sight.")
			elseif not br.functions.misc:canSee(thisUnit) then
				reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — unit out of line of sight.")
			else
				reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — unit invalid (unknown reason).")
			end
		elseif debugReason == "No Control" then
			reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — player is crowd controlled.")
		elseif debugReason == "Cast Failed" then
			local wowReason = cast:getFailedReason(ctx.spellID)
			if wowReason and wowReason ~= "" then
				reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — WoW rejected: " .. wowReason)
			else
				reportLine(expected, spellID, reasonCode, false, prefix .. ctx.spellName .. " — no GCD/cast/channel signal after cast attempt.")
			end
		else
			reportLine(expected, spellID, reasonCode, true, prefix ..
				ctx.spellName .. " ID:" .. spellID ..
				" type:" .. ctx.spellType ..
				" range:[" .. ctx.minRange .. "-" .. ctx.maxRange .. "]" ..
				" dist:" .. tostring(br.functions.misc:plainNumber(br.functions.range:getDistance(thisUnit))) ..
				" inRange:" .. tostring(br.game.C_Spell.IsSpellInRange(ctx.spellName, thisUnit)) ..
				" unit:" .. tostring(thisUnit))
		end
	end
	return false
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: castingSpell (was a closure; now module-level for zero reallocation)
--
-- Performs the actual WoW cast API call and post-cast verification.
-- debug=true: used by cast.able — returns true immediately without casting.
-- ─────────────────────────────────────────────────────────────────────────────

function E.castingSpell(ctx, thisUnit, castType, debug)
	if br.game.UnitHealth(thisUnit) <= 0 and castType ~= "dead" then
		E.recordRefusal(ctx.spellID, "UNIT_DEAD", "unit " .. tostring(thisUnit))
		return false
	end

	if cast:isAuraBounced(ctx.spellID, thisUnit) then
		E.recordRefusal(ctx.spellID, "AURA_BOUNCED", "stronger aura already on unit")
		return false
	end

	-- Too low level: the game refused this spell on this unit and no lower rank is left to try (see Tracking.lua), or
	-- none of its ranks fits the unit's level (spell:rankForUnit). sendRankID: the rank this unit takes, sent by name
	-- and rank text below when it's lower than your best; the gates above judged your best rank (a lower one costs
	-- less and reaches as far)
	local sendRankID = ctx.spellID
	if thisUnit ~= nil and castType ~= "pet" and not br.functions.unit:GetUnitIsUnit(thisUnit, "player") then
		sendRankID = br.functions.spell:rankForUnit(ctx.spellID, thisUnit)
	end
	if sendRankID == nil or cast:isRejected("lowlevel", ctx.spellID, thisUnit) then
		E.recordRefusal(ctx.spellID, "TOO_LOW_LEVEL", "unit too low level for every rank left")
		return false
	end

	E.recordPass(ctx.spellID)

	-- cast.able path: no side effects.
	if debug then return true end

	-- Hard CC guard (re-checked here so the timer is set correctly even if the
	-- gate was bypassed via cache).
	if br.functions.combat and br.functions.combat.cannotCast and br.functions.combat:cannotCast(ctx.spellID) then
		E.castTimers[ctx.spellID] = br.game.GetTime() + 0.50
		E.setCastIntentLock(ctx.spellID, 0.50)
		return E.printReport(ctx, false, "No Control")
	end

	E.setCastIntentLock(ctx.spellID, 0.20)
	local snapshot = E.takeCastStartSnapshot(ctx.spellID)

	E.recordBotCast(ctx.spellID, thisUnit, sendRankID)

	-- Condemn patch (Blizzard spell-swap quirk).
	local castName = ctx.spellName
	if br.runner and br.runner.spells
		and (ctx.spellID == br.runner.spells.condemn or ctx.spellID == br.runner.spells.condemnMassacre)
	then
		castName = br.functions.spell:getName(br.runner.spells.execute)
	end

	-- Pet ability dispatch: CastSpellByName cannot activate pet action bar abilities.
	-- Scan the pet action bar for a slot matching the spell name and use CastPetAction.
	if castType == "pet" then
		local slot = br.functions.pet:getBarSlot(castName, true)
		if slot then
			br.game.CastPetAction(slot)
			br.log.rotation:sent(ctx.spellID, castName, thisUnit)
			-- Read the cooldown the game just applied to the bar slot.
			-- GetPetActionCooldown is updated synchronously after CastPetAction,
			-- so cdDuration reflects the real ability cooldown on TBC Classic.
			local cdStart, cdDuration
			if br.game.GetPetActionCooldown then
				cdStart, cdDuration = br.game.GetPetActionCooldown(slot)
			end
			local petCDSec = (cdDuration and cdDuration > 0) and cdDuration
				or (ctx.baseCooldown > 0 and ctx.baseCooldown / 1000)
				or 8  -- fallback: most pet abilities are 8–10 s
			E.castTimers[ctx.spellID] = br.game.GetTime() + math.max(petCDSec, 1)
			E.setCastIntentLock(ctx.spellID, 0.5)
			br.ui.toggles.mainButton:SetNormalTexture(ctx.icon)
			return true
		end
		return E.printReport(ctx, false, "PET_SLOT_NOT_FOUND", castName)
	end

	-- Sending a spell while another cast is running pre-casts it into the queue window.
	local castBeforeKey = E.currentCastKey()
	if br.debug.cast then br.debug.cast:noteSend(ctx.spellID, thisUnit) end
	if br.debug.form then br.debug.form:noteSendAfterLeaving(ctx.spellID) end

	-- A lower rank than the best one known (cast.<spell>.rank(n)) has to be sent by ID: on ranked
	-- clients casting by name sends the highest known rank.
	local bestRankID = br.client.rules.hasSpellRanks and castName == ctx.spellName and br.functions.spell:getSpellID(castName)
	local sent
	local lowerName = sendRankID ~= ctx.spellID and br.functions.spell:rankedCastName(sendRankID, ctx.spellID)
	if lowerName then
		sent = cast:castByRankName(lowerName, thisUnit, sendRankID)
	elseif bestRankID and bestRankID ~= ctx.spellID then
		sent = cast:castByID(ctx.spellID, thisUnit)
	else
		sent = cast:castByName(castName, thisUnit)
	end
	-- The game threw on the call itself (a bad argument; Cast.log has the SEND ERROR): nothing went out, so the
	-- profile isn't told it did, and the spell is held SEND_ERROR_HOLD seconds. Before, the failed send read as a
	-- cast not yet confirmed, held one round trip: Feral Charge went out 7 times in 1.3 s, each a "Usage:
	-- CastSpellByID" error (Forever on Veil, 2026-11-08 14:45)
	if not sent then
		E.undoBotCast(ctx.spellID)
		E.castTimers[ctx.spellID] = br.game.GetTime() + E.SEND_ERROR_HOLD
		return E.printReport(ctx, false, "Send Error")
	end
	if br.game.IsAoEPending() then
		local X, Y, Z = br.game.ObjectPosition(thisUnit)
		br.game.ClickPosition(X, Y, Z)
	end

	local castSucceeded, details = E.verifyCastStarted(ctx.spellID, snapshot, castName)

	-- A pre-cast shows no new cast or GCD until the current cast ends, so it usually
	-- reads as inconclusive. Either way, the decision for this cast is made: the
	-- rotation now waits for the current cast to end (see misc:pause).
	if castBeforeKey ~= nil and (castSucceeded or (details and details.inconclusive)) then
		E.queuedBehindCast = castBeforeKey
	end

	if castSucceeded or (details and details.inconclusive) then E.noteReshiftSpellSent(castName) end

	-- Sent: what happens at its end (its cost charged, its heal landing) waits on a cast: its own, or (pre-cast)
	-- the current one and then its own cast time. Both follow that cast through pushback (E.followCast).
	if castSucceeded or (details and details.inconclusive) then
		local now = br.game.GetTime()
		local hold = br.functions.misc:getRoundTripHold(ctx.latency)
		local _, _, _, _, castEnd = br.game.UnitCastingInfo("player")
		local after = castBeforeKey ~= nil and cast:getCastTime(ctx.spellID) or 0
		local castKey = castBeforeKey or (castEnd and E.currentCastKey()) or nil
		local endsBy = (castEnd and castEnd / 1000 or now) + after + hold
		-- its costs are promised until the client charges them (see E.promiseCosts), unless Clearcasting makes it free
		local free = E.freeWithClearcasting(ctx.spellID)
		if br.debug.cast then br.debug.cast:noteSendCost(ctx.spellID, free) end
		if not free then
			if castBeforeKey == nil and br.game.C_Spell.IsCurrentSpell(ctx.spellID) and castEnd == nil then
				E.promiseCosts(ctx.spellID, now + 6, true)                       -- on-next-swing: until the swing
			else
				E.promiseCosts(ctx.spellID, endsBy, false, castKey, after, hold) -- a cast's end, or the server's reply
			end
		end
		-- a heal is on its way until it lands, Clearcasting or not
		E.promiseHeal(ctx.spellID, thisUnit, endsBy, castKey, after, hold)
		if br.debug.cast then br.debug.cast:noteHealSent(ctx.spellID, thisUnit, castEnd ~= nil) end
	end

	if castSucceeded then
		local sameSpellCastRemain = E.getSameSpellCastRemain(ctx.spellID)
		if sameSpellCastRemain > 0 then
			-- Just started casting this spell: hold it until the cast reaches its own
			-- queue window, where the profile may choose to pre-cast it again.
			local hold = math.max(0.12, sameSpellCastRemain - cast:getQueueWindow())
			E.castTimers[ctx.spellID] = br.game.GetTime() + hold
			E.setCastIntentLock(ctx.spellID, hold)
		else
			E.castTimers[ctx.spellID] = br.game.GetTime() + 1
			local settleLock = 0.12
			if ctx.spellType == "Helpful" then
				settleLock = 0.30
			elseif ctx.spellType == "Harmful" and not br.game.UnitAffectingCombat("player") then
				settleLock = 0.30
			end
			E.setCastIntentLock(ctx.spellID, settleLock)
		end
		br.ui.toggles.mainButton:SetNormalTexture(ctx.icon)
		return true
	end

	if details and details.inconclusive then
		-- Sent, but nothing showed it starting yet (off-GCD spells, or the server's reply is still on
		-- its way). Hold the spell for a server round trip so it isn't sent a second time before the
		-- reply arrives.
		local hold = br.functions.misc:getRoundTripHold(ctx.latency)
		E.castTimers[ctx.spellID] = br.game.GetTime() + hold
		E.setCastIntentLock(ctx.spellID, hold)
		return true -- queued / not yet confirmed; do not spam CAST_FAILED
	end

	E.castTimers[ctx.spellID] = br.game.GetTime() + 0.10
	E.setCastIntentLock(ctx.spellID, 0.20)
	-- A cast-time spell that didn't start while the player moves: the game refused it for moving, so it waits
	-- until they stop, whatever the error is later pinned on (cast:handleCastError)
	if br.functions.misc:isMoving("player") and cast:getCastTime(ctx.spellID) > 0 then
		cast:setRejected("moving", ctx.spellID, br.game.UnitGUID("player"))
	end
	return E.printReport(ctx, false, "Cast Failed")
end

E.rangeDelayTimers = nil -- Track when spells first become in range
E.RANGE_DELAY_PRUNE_INTERVAL = 10
E.rangeDelayNextPrune = 0

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Unit selection helpers
-- ─────────────────────────────────────────────────────────────────────────────

-- resolveUnit: if thisUnit is nil, ask the engine for the best match.
-- Returns the resolved unit token, or nil if nothing found.
function E.resolveUnit(ctx, thisUnit, castType)
	if thisUnit ~= nil then return thisUnit end
	if castType == "norm" or castType == "dead" or castType == "rect" or castType == "cone" then
		return br.functions.unit:getSpellUnit(ctx.baseSpellID, false, ctx.minRange, ctx.maxRange, ctx.spellType)
	elseif castType == "groundCC" or castType == "groundLocation" then
		return nil -- handled as early exits in the dispatch section
	else
		return br.functions.unit:getSpellUnit(ctx.baseSpellID, true, ctx.minRange, ctx.maxRange, ctx.spellType)
	end
end

-- checkUnitValidity: returns true when the unit is acceptable to cast on.
-- Friends and known enemies used to pass before the LoS check ran; every unit
-- other than the player now has to be visible.
function E.checkUnitValidity(thisUnit, castType)
	if br.functions.unit:GetUnitIsUnit(thisUnit, "player") then return true end
	if castType == "pet" then
		-- Pet abilities are cast by the pet, so the player's LoS doesn't apply.
		return br.game.UnitExists(thisUnit) == true
	end
	return E.isUnitVisible(thisUnit)
end

-- The player running in to a standing target, at the melee edge: the server has the player where they were up to
-- a round trip ago, so a melee spell the client calls in range can come back "Out of range" (2026-11-07, Forever:
-- Growl refused 8 times at 0.8-1.0 yd inside melee reach while running in at 7 yd/s; each retry 0.5-1 s later
-- landed). In range only once the player is further inside than they run in a round trip. Both running: the
-- leeway rule (Range.lua) decides instead; a walking target gets no leeway, so the hold stays (2026-11-16:
-- Ravage refused onto spiders walking at 2.5 yd/s). Returns the refusal reason, or nil.
function E.runnerAtMeleeEdge(ctx, thisUnit)
	if ctx.maxRange > 5 then return nil end
	local speed = br.game.GetUnitSpeed("player") or 0
	local range = br.functions.range
	if speed <= 0 or range:getLeeway("player", thisUnit) > 0 then return nil end
	local centre = range:getCenterDistance("player", thisUnit)
	if centre == nil then return nil end
	local inside = range:getMeleeReach("player", thisUnit) - centre
	local needed = speed * br.functions.misc:getRoundTripHold()
	if inside >= needed then return nil end
	return string.format("moving: running in at the melee edge (%.1f yd inside, needs %.1f at %.1f yd/s)",
		inside, needed, speed)
end

-- A moving target near a ranged spell's edge: the server sees it where it was a round trip ago, so a
-- cast the client calls in range can come back "Out of range" (2026-10-26, TBC: Lightning Bolt at
-- 29.9 of 30 yd on a Vale Moth flying in at 6 yd/s). In range only once it's further inside than it
-- moves in a round trip. Returns the refusal reason, or nil.
function E.moverAtRangeEdge(ctx, thisUnit)
	if ctx.maxRange <= 5 then return nil end
	local speed = br.game.GetUnitSpeed(thisUnit) or 0
	if speed <= 0 then return nil end
	local reach = ctx.maxRange - speed * br.functions.misc:getRoundTripHold()
	local distance = br.functions.range:getDistance(thisUnit)
	if distance <= reach then return nil end
	return string.format("moving: target at the range edge (distance %.1f, inside %.1f while it moves %.1f yd/s)",
		distance, reach, speed)
end

-- checkRange: range check with API + moving-hysteresis guard + distance fallback.
-- Returns true when in range, or false plus a short reason naming which check failed
-- (shown by "/br why <spell>").
function E.checkRange(ctx, thisUnit, castType)
	if thisUnit == "player" then return true end
	-- The game just said this spell can't reach this unit; trust it over our math.
	if castType ~= "pet" and cast:isRejected("range", ctx.spellID, thisUnit) then
		return false, "game said out of range moments ago"
	end
	-- A harmful spell with no range of its own (a next-swing spell such as Maul) lands only in melee,
	-- but the game reports it in range at any distance, so measure melee instead.
	-- Forever's client gives every melee ability range 0 too, so the running-in hold applies here as well
	-- (2026-11-16: Ravage refused "Out of range" 0.05-0.15 yd inside the melee limit, running in at Prowl speed).
	if castType ~= "pet" and ctx.hasNoRange and ctx.spellType == "Harmful" then
		local distance = br.functions.range:getDistance(thisUnit)
		if distance < 5 then
			local runningIn = E.runnerAtMeleeEdge(ctx, thisUnit)
			if runningIn then return false, runningIn end
			return true
		end
		return false, string.format("no range of its own: needs melee (distance %.1f)", distance or -1)
	end
	-- For pet castType, IsSpellInRange evaluates from the PLAYER's position — not the
	-- pet's — so it cannot reliably gate melee or short-range pet abilities.  Skip the
	-- API check entirely for pet spells and always measure pet-to-target distance directly.
	if castType ~= "pet" then
		local spellInRange = br.game.C_Spell.IsSpellInRange(ctx.spellName, thisUnit)
		if br.debug.range and br.debug.range.noteGameAnswer then
			br.debug.range:noteGameAnswer(ctx.spellID, ctx.spellName, ctx.maxRange, thisUnit, spellInRange)
		end
		if spellInRange == false then
			local timerKey = ctx.spellID .. "_" .. (br.game.UnitGUID(thisUnit) or thisUnit)
			E.rangeDelayTimers[timerKey] = nil
			return false, string.format("IsSpellInRange=false (distance %.1f)",
				br.functions.range:getDistance(thisUnit) or -1)
		end
		if spellInRange == true then
			-- A melee spell while either unit moves: the client's answer can count the running leeway
			-- the server only gives when both run (2026-10-19, TBC: Ravage sent at 4.4-5.1 yd edge to
			-- edge onto a walking mob, refused). getDistance applies the melee rule then.
			if ctx.maxRange <= 5 and ((br.game.GetUnitSpeed("player") or 0) > 0 or (br.game.GetUnitSpeed(thisUnit) or 0) > 0)
				and br.functions.range:getDistance(thisUnit) >= 5
			then
				return false, "moving: the game says in range, the melee rule doesn't"
			end
			local runningIn = E.runnerAtMeleeEdge(ctx, thisUnit)
			if runningIn then return false, runningIn end
			local atEdge = E.moverAtRangeEdge(ctx, thisUnit)
			if atEdge then return false, atEdge end
			if br.functions.misc:isMoving("player") and ctx.maxRange > 0 then
				local now      = br.game.GetTime()
				-- Entries are keyed per spell + unit GUID and were only ever cleared on
				-- leaving range, so dead/despawned units piled up. Sweep ones not checked lately.
				if now >= E.rangeDelayNextPrune then
					E.rangeDelayNextPrune = now + E.RANGE_DELAY_PRUNE_INTERVAL
					for k, entry in pairs(E.rangeDelayTimers) do
						if now - entry.seen > E.RANGE_DELAY_PRUNE_INTERVAL then E.rangeDelayTimers[k] = nil end
					end
				end
				local timerKey = ctx.spellID .. "_" .. (br.game.UnitGUID(thisUnit) or thisUnit)
				local entry = E.rangeDelayTimers[timerKey]
				if entry == nil then
					E.rangeDelayTimers[timerKey] = { started = now, seen = now }
					return false, "moving: just came into range, waiting 0.5s"
				end
				entry.seen = now
				if (now - entry.started) < 0.5 then
					return false, "moving: just came into range, waiting 0.5s"
				end
			end
			return true
		end
	end
	-- nil from IsSpellInRange (or pet castType): measure distance directly.
	-- For pet castType, getDistance(pettarget, "pet") measures pet-to-target distance.
	local distance = (castType == "pet")
		and br.functions.range:getDistance(thisUnit, "pet")
		or  br.functions.range:getDistance(thisUnit)

	-- getDistance is 0 in melee, else edge to edge (what spell ranges are measured against).
	-- maxRange 0 (pet melee abilities): melee.
	if ctx.maxRange == 0 then
		if distance < 5 then
			local runningIn = castType ~= "pet" and E.runnerAtMeleeEdge(ctx, thisUnit)
			if runningIn then return false, runningIn end
			return true
		end
		return false, string.format("IsSpellInRange=nil, distance %.1f: not in melee", distance or -1)
	end
	if distance >= ctx.minRange and distance <= ctx.maxRange then
		local atEdge = castType ~= "pet" and E.moverAtRangeEdge(ctx, thisUnit)
		if atEdge then return false, atEdge end
		return true
	end
	return false, string.format("IsSpellInRange=nil, distance %.1f, needs %.1f to %.1f",
		distance or -1, ctx.minRange, ctx.maxRange)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Dispatch helpers (AoE and ST)
-- ─────────────────────────────────────────────────────────────────────────────

function E.dispatchAoE(ctx, thisUnit, castType, minUnits, effectRng, enemies, debug)
	-- A cone or rect without its shape can't be counted: guessing one would count wrong units
	if (castType == "cone" or castType == "rect") and ctx.shape == nil then
		return E.printReport(ctx, false, "No Shape", castType)
	end
	local enemyCount = enemies
		or (castType == "ground"    and #br.engines.enemiesEngineFunctions:getEnemies(thisUnit, effectRng)) -- around the spot
		or (castType == "aoe"       and #br.engines.enemiesEngineFunctions:getEnemies("player", ctx.maxRange))
		or (castType == "cone"      and br.engines.enemiesEngineFunctions:getEnemiesInCone(effectRng, ctx.shape))
		or (castType == "rect"      and br.engines.enemiesEngineFunctions:getEnemiesInRect(effectRng, ctx.shape))
		or (castType == "targetAOE" and #br.engines.enemiesEngineFunctions:getEnemies(thisUnit, effectRng))
		or 0
	if enemyCount >= minUnits then
		-- The safety check counts every unit in reach itself. It used to be handed this count of
		-- valid enemies as its "all units" count, so it compared the count with itself and an AoE
		-- was always safe: in game, Demoralizing Roar pulled a neutral mob standing nearby.
		if br.functions.range:isSafeToAoE(ctx.spellID, thisUnit, effectRng, minUnits, castType, ctx.shape)
			or br.functions.unit:isDummy("target")
		then
			return E.castingSpell(ctx, thisUnit, castType, debug)
		end
		return E.printReport(ctx, false, "Not Safe")
	end
	if castType == "cone" then return E.printReport(ctx, false, "Below Min Units Cone", enemyCount) end
	if castType == "rect" then return E.printReport(ctx, false, "Below Min Units Rect", enemyCount) end
	return E.printReport(ctx, false, "Below Min Units", enemyCount)
end

-- Why a unit counts as not faced, for the refusal record: the game's own "wrong way" error, and
-- how far off the facing the unit stands (from the positions, whichever check decided)
local function plain(value) return br.functions.misc:plainNumber(value) end
local function facingDetail(ctx, thisUnit, castType)
	local who = castType == "pet" and "pet" or "player"
	local parts = { "unit " .. tostring(thisUnit) }
	if castType ~= "pet" and cast:isRejected("facing", ctx.spellID, thisUnit) then
		parts[#parts + 1] = "the game said wrong way"
	end
	local angle, centres = br.functions.unit:getFacingAngle(who, thisUnit)
	if angle then
		parts[#parts + 1] = ("%d° off, centres %.1fyd apart, edge %.1fyd"):format(plain(angle), plain(centres),
			plain(br.functions.range:getEdgeDistance(who, thisUnit) or 0))
	end
	return table.concat(parts, ", ")
end

function E.dispatchST(ctx, thisUnit, castType, minUnits, enemies, debug)
	-- A harmful spell with no range, cast on the player, hits everything around the player
	-- (Demoralizing Roar, Thunder Clap): it gets the AoE safety check, so it doesn't pull neutral or
	-- not-yet-engaged mobs standing nearby. Without a radius from the call, 10 yards.
	if thisUnit == "player" and castType == "norm" and ctx.spellType == "Harmful"
		and br.game.C_Spell.SpellHasRange and not br.game.C_Spell.SpellHasRange(ctx.spellName)
		and not br.functions.range:isSafeToAoE(ctx.spellID, "player", math.max(ctx.effectRng or 5, 10), 1, "aoe")
	then
		return E.printReport(ctx, false, "Not Safe")
	end
	-- getFacing returns true/false/nil. nil means "can't determine" (no unlocker, or positions
	-- unavailable). Treat nil as OK — only block when the API definitively says not facing.
	local facingOk = (castType == "norm" and br.functions.unit:getFacing("player", thisUnit) ~= false
			and not cast:isRejected("facing", ctx.spellID, thisUnit))
		or (castType == "pet" and br.functions.unit:getFacing("pet", thisUnit) ~= false)
		or ctx.spellType == "Helpful"
		or ctx.spellType == "Unknown"
	if not facingOk then
		E.recordRefusal(ctx.spellID, "NOT_FACING", facingDetail(ctx, thisUnit, castType))
		return false
	end
	if minUnits == 1 or ctx.spellType == "Helpful" or ctx.spellType == "Unknown" then
		return E.castingSpell(ctx, thisUnit, castType, debug)
	end
	-- Only count the enemies in front when the call needs more than one
	local enemyFacingCount = enemies or #br.engines.enemiesEngineFunctions:getEnemies("player", ctx.maxRange, false, true) or 0
	if enemyFacingCount >= minUnits then
		return E.castingSpell(ctx, thisUnit, castType, debug)
	end
	return E.printReport(ctx, false, "Below Min Units Facing", enemyFacingCount)
end
