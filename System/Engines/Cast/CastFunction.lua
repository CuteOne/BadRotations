local _, br = ...
local cast = br.engines.cast
local E = cast.internal

-- Entry point: createCastFunction (cast.<spell> and cast.able.<spell>) and the cast queue.

-- Spells queued to cast (by /br queue or the Queue Casting option): { id, name, target, ... }
cast.queue = cast.queue or {}

--- Where spellID sits in the Queue Casting queue (1 = next), or nil when it isn't queued.
-- if br.engines.cast:queuedIndex(spellID) then
function cast:queuedIndex(spellID)
	for i = 1, #cast.queue do
		if cast.queue[i].id == spellID then return i end
	end
	return nil
end

-- True while a profile's .whileCasting cast or item use runs (API/Cast.lua, API/Use.lua): it may
-- go out during the player's own cast or channel. Cleared each tick (Rotation:startRotation), in
-- case a profile error left it set.
cast.allowWhileCasting = false

-- Names of the crowd control spells in br.lists.longCC (by name: the list holds one rank's ID), built once
local ccNames
local function isCrowdControlSpell(spellID)
	if ccNames == nil then
		ccNames = {}
		for id in pairs(br.lists.longCC or {}) do
			local name = br.functions.spell:getName(id)
			if name then ccNames[name] = true end
		end
	end
	local name = br.functions.spell:getName(spellID)
	return name ~= nil and ccNames[name] == true
end

-- The player's cast state only changes with a send, an item use or a cast stop (cast.actions), so
-- ownCastHold below is asked again only in a new tick or after one
local holdTime, holdActions, holdReason

-- misc:ownCastHold, remembered for the tick until BR does something
local function ownCastHold()
	local now = br.game.GetTime()
	if holdTime ~= now or holdActions ~= cast.actions then
		holdTime, holdActions, holdReason = now, cast.actions, br.functions.misc:ownCastHold()
	end
	return holdReason
end

--- Runs call(...) with sends allowed during the player's own cast or channel.
-- @return what call returns
function cast:callWhileCasting(call, ...)
	local before = cast.allowWhileCasting
	cast.allowWhileCasting = true
	local result, detail = call(...)
	cast.allowWhileCasting = before
	return result, detail
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: createCastFunction (public entry point)
--
-- cast.able.X() calls this with debug=true  → run pipeline, return bool, no cast.
-- cast.X()      calls this with debug=false → run pipeline, cast, return bool.
--
-- Profile-level API is unchanged.  The internal structure is now:
--   1. Resolve spell ID table → single spellID
--   2. Guard: isCastingSpell / intentLock (intent lock skipped on debug=true)
--   3. buildSpellContext (or reuse per-tick gate cache)
--   4. Quaking Helper affix check
--   5. runGates (all gate checks, each with structured debug output)
--   6. Normalise parameters
--   7. Pre-fill enemies counts
--   8. resolveUnit / special-unit early exits
--   9. checkUnitValidity + checkRange
--  10. dispatchAoE or dispatchST → castingSpell
-- ─────────────────────────────────────────────────────────────────────────────
local function runCastFunction(self, thisUnit, castType, minUnits, effectRng, spellID, index, predict, predictPad,
							   enemies, debug)
	-- ── Step 1: Resolve spell ID table → single spellID ──────────────────────
	if type(spellID) == "table" then
		if castType == "pet" then
			-- TBC Classic does not expose FindSpellBookSlotBySpellID or a pet-aware
			-- IsSpellKnown.  Scan the pet action bar by name to find which rank the
			-- pet knows: GetPetActionInfo always exposes the pet's current learned rank.
			for i = #spellID, 1, -1 do
				local name = br.functions.spell:getName(spellID[i])
				if name and br.functions.pet:getBarSlot(name) then
					spellID = spellID[i]
					break
				end
			end
		else
			for i = #spellID, 1, -1 do
				if br.functions.spell:isKnown(spellID[i]) then
					spellID = spellID[i]
					break
				end
			end
		end
	end
	-- 0 is a deliberate "no such spell for this character" (e.g. cast.racial() for a race
	-- without a damage racial): not castable, and not an error worth printing.
	if spellID == 0 then return false end
	if spellID == nil or br.functions.spell:getName(spellID) == nil then
		br.log:error("Invalid spell ID " .. br.log.highlight(tostring(spellID)) .. " for key " .. br.log.highlight(tostring(index)))
		return false
	end

	-- ── Step 2: Normalise call parameters ────────────────────────────────────
	if castType == nil  then castType  = "norm" end
	if minUnits == nil  then minUnits  = 1      end
	if effectRng == nil then effectRng = 5      end
	if debug == nil     then debug     = false   end

	-- ── Step 3: Fast guards (no ctx needed) ──────────────────────────────────
	-- Never recast a spell that is already being cast/channelled, until it's inside
	-- the queue window where it may be pre-cast behind itself.
	if E.isCastingOutsideQueueWindow(spellID) then
		E.recordRefusal(spellID, "ALREADY_CASTING", "casting it, outside the queue window")
		return false
	end
	-- The player's own cast or channel holds new sends (misc:ownCastHold), unless the profile
	-- marked this one .whileCasting
	if not cast.allowWhileCasting then
		local hold = ownCastHold()
		if hold then
			E.recordRefusal(spellID, "OWN_CAST", hold)
			return false
		end
	end
	-- An opener step is waiting: nothing after it in the rotation goes first
	if E.openerHolds and E.openerHolds() then
		E.recordRefusal(spellID, "OPENER", "an opener step is waiting its turn")
		return false
	end
	-- Intent lock prevents rapid recasting (skipped for cast.able checks).
	if not debug and E.isCastIntentLocked(spellID) then
		E.recordRefusal(spellID, "INTENT_LOCK", "just cast; settling")
		return false
	end

	-- ── Step 4: Empowered-spell bypass (Evoker) ───────────────────────────────
	-- When an empowered cast is in progress, only that spell bypasses normal gates.
	local isEmpoweredBypass = br.empowerID ~= nil and br.empowerID ~= 0 and spellID == br.empowerID

	-- ── Step 5: Build spell context (or reuse per-tick cache) ─────────────────
	-- The cache key includes the raw thisUnit arg (before unit resolution) because
	-- the gate checks that involve thisUnit (dies-soon, dead-check) must see the
	-- same argument both times to be valid cache hits.
	local cacheKey = E.gateCacheKey(spellID, castType, thisUnit)
	local ctx = not isEmpoweredBypass and E.gateCacheGet(cacheKey) or nil
	local gatesPassed = (ctx ~= nil) -- cache hit → gates already passed this tick

	if ctx == nil then
		-- Initialise shared tables on first use.
		if E.castTimers == nil then
			E.castTimers = {}
		end
		if E.castTimers[spellID] == nil then E.castTimers[spellID] = 0 end -- 0 so t < GetTime() is immediately true
		if E.rangeDelayTimers == nil then E.rangeDelayTimers = {} end

		-- Most spells asked about during the GCD are on cooldown: refuse those before the context
		local spellCD
		if not isEmpoweredBypass then
			local mightPass
			mightPass, spellCD = E.cooldownPrecheck(spellID, castType, debug)
			if not mightPass then return false end
		end

		ctx = E.buildSpellContext(spellID, predict, predictPad, castType, effectRng, spellCD)
	end

	-- ── Step 6: Quaking Helper (M+ affix) ────────────────────────────────────
	if not gatesPassed and br.functions.misc:getOptionCheck("Quaking Helper") then
		local channeledSpell = false
		local costTable = br.game.C_Spell.GetSpellPowerCost(spellID) or {}
		for _, costInfo in pairs(costTable) do
			if costInfo.costPerSec > 0 then channeledSpell = true end
		end
		local quakeRemain = br.functions.aura:getDebuffRemain("player", br.functions.spell:getHighestSpellID("quaking"))
		if quakeRemain > 0 then
			if (ctx.rawCastTime > 0 and quakeRemain <= ((ctx.rawCastTime + 300) / 1000))
				or (ctx.rawCastTime == 0 and channeledSpell and quakeRemain < 1.5)
			then
				return false
			end
		end
	end

	-- ── Step 7: Run gate checks (skipped on cache hit or empowered bypass) ───
	if not gatesPassed and not isEmpoweredBypass then
		local passed, _ = E.runGates(ctx, thisUnit, castType, debug)
		if not passed then return false end
		-- Cache the passing context so cast.X() in the same tick skips re-running.
		if debug then
			E.gateCacheStore(cacheKey, ctx)
		end
	end

	-- ── Step 8: Normalise castType "known" → "norm" ───────────────────────────
	if castType == "known" then castType = "norm" end

	-- ── Step 9: Pre-fill enemies count from pre-calculated tables ─────────────
	-- Not for cone or rect: their lists are keyed by reach only, and the cast's shape may differ
	if enemies == nil then
		local eKey, lists = "yards" .. effectRng, br.engines.enemiesEngine.lists
		if (castType == "norm" or castType == "pet") and lists[eKey .. "f"] ~= nil then
			enemies = #lists[eKey .. "f"]
		elseif castType == "aoe" then
			if thisUnit == "player" and lists[eKey] ~= nil then
				enemies = #lists[eKey]
			elseif lists[eKey .. "t"] ~= nil then
				enemies = #lists[eKey .. "t"]
			end
		elseif castType == "targetAOE" and lists[eKey .. "t"] ~= nil then
			enemies = #lists[eKey .. "t"]
		end
	end

	-- ── Step 10: What this call asked for, for printReport ─────────────────────
	ctx.debug, ctx.minUnits, ctx.effectRng = debug, minUnits, effectRng
	-- A cone's angle (degrees) or a rect's full width (yards): the slot after the reach
	ctx.shape = (castType == "cone" or castType == "rect") and tonumber(predict) or nil

	-- ── Step 11: Unit resolution ──────────────────────────────────────────────
	if thisUnit == nil then
		-- groundCC/groundLocation need a unit or location from the caller; resolveUnit has none for them
		thisUnit = E.resolveUnit(ctx, nil, castType)
	end
	ctx.unit = thisUnit

	if thisUnit == nil or thisUnit == "None" then
		E.printReport(ctx, true, "No Unit")
		return false
	end

	-- ── Step 12: Special unit / ground-targeted early exits ───────────────────
	-- "best": the ground spot covering the most units (allies for a helpful spell); cast.able asks
	-- whether there is one
	if thisUnit == "best" then
		local helpful = ctx.spellType == "Helpful"
		if debug then
			return br.functions.custom:findGroundLocation(spellID, effectRng, minUnits, ctx.maxRange, ctx.minRange, helpful) ~= nil
		end
		return br.functions.custom:castGroundAtBestLocation(spellID, effectRng, minUnits, ctx.maxRange, ctx.minRange, helpful)
	end

	if thisUnit == "playerGround" or thisUnit == "targetGround" or castType == "groundCC" then
		local targetUnit = (thisUnit == "playerGround") and "player" or "target"
		if castType == "groundCC" then targetUnit = thisUnit end
		if br.functions.range:getDistance(targetUnit) < ctx.maxRange
			or br.game.C_Spell.IsSpellInRange(ctx.spellName, targetUnit) == true
		then
			if debug then return true end
			return br.functions.custom:castGroundAtUnit(spellID, effectRng, minUnits, ctx.maxRange, ctx.minRange, castType, targetUnit)
		end
		return false
	end

	if thisUnit == "groundLocation" then
		if debug then return true end
		return br.engines.cast:castGroundLocation(castType, minUnits, ctx.baseSpellID, ctx.maxRange, ctx.minRange, effectRng)
	end

	-- ── Step 13: Unit validity check ──────────────────────────────────────────
	if not E.checkUnitValidity(thisUnit, castType) then
		return E.printReport(ctx, false, "Invalid Unit")
	end

	-- The player just cancelled this spell on this unit (cast:noteInterrupted): their "no" holds until
	-- they change target, combat starts, or 3 s pass
	if castType ~= "pet" and br.engines.cast:isRejected("cancelled", spellID, thisUnit) then
		E.recordRefusal(spellID, "PLAYER_CANCELLED", "you cancelled it on this unit")
		return false
	end

	-- An evading unit (unit:isEvading): its damage spells wait until an attack lands on it again
	if ctx.spellType == "Harmful" and br.functions.unit:isEvading(thisUnit) then
		E.recordRefusal(spellID, "EVADING", "it evades your attacks")
		return false
	end

	-- A damage spell at a unit you can't attack (a friendly target): the game only answers "Invalid target"
	if ctx.spellType == "Harmful" and thisUnit ~= "player" and not br.game.UnitCanAttack("player", thisUnit) then
		E.recordRefusal(spellID, "CANNOT_ATTACK", "you can't attack this unit")
		return false
	end

	-- A damage spell only at a unit BR may attack (misc:isValidUnit: 2026-12-06, the user: anything BR casts
	-- on needs to be a valid target). Crowd control is exempt: "Don't break CCs" makes a controlled mob
	-- invalid, and renewing the control on it is the point.
	if ctx.spellType == "Harmful" and not br.functions.unit:GetUnitIsUnit(thisUnit, "player")
		and not isCrowdControlSpell(spellID)
	then
		local valid, reason = br.functions.misc:isValidUnit(thisUnit)
		if not valid then
			E.recordRefusal(spellID, "INVALID_TARGET", reason or "not a unit BR may attack")
			return false
		end
	end

	-- The combat log said this kind of mob is immune to this spell (cast:noteImmune)
	if castType ~= "pet" and br.engines.cast:isImmune(spellID, thisUnit) then
		E.recordRefusal(spellID, "IMMUNE", "the combat log said this kind of mob is immune to this spell")
		return false
	end

	-- The game refused this spell while the player moved: not sent again until they stop
	if br.engines.cast:isRejected("moving", spellID, "player") then
		E.recordRefusal(spellID, "MOVING", "the game refused it while you move; waits until you stop")
		return false
	end
	if br.engines.cast:isStunRefused(spellID) then
		E.recordRefusal(spellID, "STUNNED", "the game just said you're stunned; tries again in a second")
		return false
	end
	if br.engines.cast:isRejected("outdoors", spellID, "player") then
		E.recordRefusal(spellID, "OUTDOORS", "the game just said it only works outside")
		return false
	end

	-- ── Step 14: Range check ──────────────────────────────────────────────────
	local inRange, rangeDetail = E.checkRange(ctx, thisUnit, castType)
	if not inRange then
		return E.printReport(ctx, false, "No Range", rangeDetail)
	end

	-- ── Step 15: Dead-friend cast type ────────────────────────────────────────
	if castType == "dead" then
		if br.game.UnitIsPlayer(thisUnit)
			and br.functions.unit:GetUnitIsDeadOrGhost(thisUnit)
			and br.functions.unit:GetUnitIsFriend(thisUnit, "player")
		then
			return E.castingSpell(ctx, thisUnit, castType, debug)
		end
		return E.printReport(ctx, false, "Not Dead")
	end

	-- ── Step 16: AoE dispatch ─────────────────────────────────────────────────
	if castType == "ground" or castType == "aoe" or castType == "cone"
		or castType == "rect" or castType == "targetAOE"
	then
		return E.dispatchAoE(ctx, thisUnit, castType, minUnits, effectRng, enemies, debug)
	end

	-- ── Step 17: Single-target dispatch ──────────────────────────────────────
	if castType == "norm" or castType == "pet" then
		return E.dispatchST(ctx, thisUnit, castType, minUnits, enemies, debug)
	end

	return false
end

-- cast.able (debug = true) only asks: E.asking tells the refusal records (Gates.lua recordRefusal)
-- that a refusal now isn't one of a cast the profile wanted. Kept for nested calls.
local function finishAsking(was, ...)
	E.asking = was
	return ...
end
function cast:createCastFunction(thisUnit, castType, minUnits, effectRng, spellID, index, predict, predictPad, enemies,
								 debug)
	local was = E.asking
	E.asking = debug == true
	if br.debug.unused then br.debug.unused:asked(spellID) end
	return finishAsking(was, runCastFunction(self, thisUnit, castType, minUnits, effectRng, spellID, index, predict,
		predictPad, enemies, debug))
end

-- Cast Spell Queue
function cast:castQueue()
	-- Catch for spells not registering on Combat log
	if br.runner ~= nil then
		if #cast.queue > 0 and not br.game.IsAoEPending() then
			local now = br.game.GetTime()
			-- TTL: expire queue entries older than 3 GCDs to prevent indefinite retry of stale spells
			local ttl = (br.runner.state.gcdMax or 1.5) * 3
			local i = 1
			while i <= #cast.queue do
				local entry = cast.queue[i]
				if entry.queuedAt and (now - entry.queuedAt) > ttl then
					br.game.tremove(cast.queue, i)
					if not br.functions.misc:isChecked("Mute Queue") then
						br.log:say("Queue", br.log.highlight(tostring(entry.name)) .. " expired")
					end
				else
					i = i + 1
				end
			end
			for j = 1, #cast.queue do
				local entry = cast.queue[j]
				-- Entries hold id, name, target and queuedAt (Readers/combatlog.lua); castType and the
				-- AoE settings are optional and default like a plain cast.<spell>(target).
				if br.engines.cast:createCastFunction(entry.target, entry.castType, entry.minUnits, entry.effectRng,
					entry.id, entry.name) then return true end
			end
		end
	end
	return
end

-- Queued casts first each tick: a queued cast going out ends the tick. The queue empties when Queue
-- Casting is off, the player dies or combat ends.
br.lifecycle:onTick(10, "queued casts", function()
	local misc, queue = br.functions.misc, cast.queue
	local queueOn = misc:isChecked("Queue Casting")
	if queueOn and #queue > 0 and not br.game.UnitChannelInfo("player") then
		if cast:castQueue() then return true end
	end
	local dead = br.functions.unit:GetUnitIsDeadOrGhost("player")
	local inCombat = br.game.UnitAffectingCombat("player")
	if (not queueOn or dead or not inCombat) and #queue ~= 0 then
		br.game.wipe(queue)
		if not misc:isChecked("Mute Queue") then
			if not queueOn then br.log:say("Queue", "Cleared: queue system disabled") end
			if dead then br.log:say("Queue", "Cleared: player death detected") end
			if not inCombat then br.log:say("Queue", "Cleared: no combat detected") end
		end
	end
end)
br.lifecycle:onPowerOff(10, "queued casts", function()
	local queue = cast.queue
	if queue == nil or #queue == 0 then return end
	br.game.wipe(queue)
	if not br.functions.misc:isChecked("Mute Queue") then br.log:say("Queue", "Cleared: BR disabled") end
end)
