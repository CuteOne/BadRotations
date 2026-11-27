local _, br = ...
local cast = br.engines.cast
local E = cast.internal

-- Spell context and gates: refusal records ("/br why"), per-frame values and spell facts,
-- buildSpellContext, the gate checks and the per-tick gate cache.

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: createCastFunction infrastructure
--
-- These module-level helpers are shared across every createCastFunction call.
-- Splitting them out of the function body means they are allocated once (not
-- once per call) and can be read, tested, and debugged independently.
-- ─────────────────────────────────────────────────────────────────────────────

-- Gate.log throttle: a line at most once per 2 s per spell and reason, so a spell asked for every
-- tick doesn't fill the file. (No quiet time after a reload: the first fight's refusals count too.)
local gateDebugThrottle = {}
local GATE_DEBUG_THROTTLE_SECS = 2.0

-- Last reason each spell was refused, for "/br why <spell>". cast.able failures
-- never reach chat (they're expected on most ticks), so this is the only way to see
-- why a profile line never fires. Keyed by spell name with case, spaces and
-- punctuation stripped, so "maul", "Maul" and the profile key "demoralizingRoar"
-- all find their spell.
local refusals = {}

local function refusalKey(name)
	if type(name) ~= "string" then return nil end
	return (name:lower():gsub("[^%w]", ""))
end

local keyOf = {} -- spell ID -> its refusal key: refusals are recorded on most cast attempts, every tick
local function refusalEntry(spellID)
	local name = br.functions.spell:getName(spellID)
	local key = spellID and keyOf[spellID]
	if key == nil then
		key = refusalKey(name)
		if spellID and key then keyOf[spellID] = key end
	end
	if not key then return nil end
	local entry = refusals[key]
	if not entry then
		entry = {}
		refusals[key] = entry
	end
	entry.name, entry.spellID = name, spellID
	return entry
end

-- Refusals that only mean "not yet" (a cooldown, the GCD, a cast just sent or still going, an
-- opener step first): left out of the Rotation Log, or every spell would get a row every GCD
local WAITING_REASONS = {
	ON_COOLDOWN = true, GCD_BLOCKED = true, CAST_TIMER = true, PET_CAST_TIMER = true, PET_ON_COOLDOWN = true,
	CURRENT_SPELL = true, DOUBLE_CAST = true, EMPOWER_LOCKED = true, ALREADY_CASTING = true,
	INTENT_LOCK = true, OPENER = true, OWN_CAST = true,
}

-- Refusals of a spell the character doesn't have (not learned yet, talent not taken): left out of
-- the Rotation Log too. Profiles that play at every level cast what they'll learn later, so these
-- were rows for every spell above the character's level; /br why and Gate.log still have them
local NOT_THIS_CHARACTER = { NOT_KNOWN = true, NO_TALENT = true }

-- Refusals that last until the profile is fixed (a cone/rect cast without its shape): shown once a
-- session in the Rotation Log, not again every fight
local LASTING_REASONS = { NO_SHAPE = true }

function E.recordRefusal(spellID, reason, detail)
	local entry = refusalEntry(spellID)
	if not entry then return end
	entry.reason, entry.detail, entry.refusedAt = reason, detail, br.game.GetTime()
	-- The Rotation Log shows a refusal of a cast the profile asked for, always, so Rotation.log has it
	-- when a user reports a problem they can't reproduce. cast.able only asks (profiles often ask
	-- before their own conditions, every tick): those count toward the fight's summary instead.
	if not WAITING_REASONS[reason] and not NOT_THIS_CHARACTER[reason] and br.log.rotation then
		if E.asking then
			br.log.rotation:checked(entry.name, reason)
		else
			br.log.rotation:refused(spellID, entry.name, reason, detail, LASTING_REASONS[reason])
		end
	end
end

function E.recordPass(spellID)
	local entry = refusalEntry(spellID)
	if entry then entry.passedAt = br.game.GetTime() end
end

--- Calls fn(name, reason, detail) for every spell the engine refused since `since` (GetTime), and
--- fn(name, nil) for every one it passed (diagnostics, e.g. br.debug.melee).
function cast:eachDecisionSince(since, fn)
	for _, entry in pairs(refusals) do
		if entry.refusedAt and entry.refusedAt >= since then fn(entry.name, entry.reason, entry.detail) end
		if entry.passedAt and entry.passedAt >= since then fn(entry.name, nil) end
	end
end

-- Last refusal/pass record for a spell name (any case/spacing), or nil.
function cast:getRefusal(spellName)
	local key = refusalKey(spellName)
	return key and refusals[key]
end

-- A number for a debug detail: flagged values print as <SECRET> and hide the whole line
local function plain(value) return br.functions.misc:plainNumber(value) end

-- Gate refusals (on cooldown, GCD, not enough power, ...) are routine waits, so at Debug Level trace they
-- go to Logs\Gate.log, not chat (chat shows outcomes and problems)
local gateWrite = br.log:file("Gate.log", 300)

--- Writes a routine refusal line to Gate.log (Debug Level trace), at most once per spell and reason per
-- throttle window. Also used for the expected refusals after the gates (printReport: out of range,
-- no unit, ...), which the cast system handles itself.
function E.writeGateLine(spellID, reason, msg)
	if not E.traceOn() then return end
	local now = br.game.GetTime()
	local key = spellID .. reason
	if gateDebugThrottle[key] and now < gateDebugThrottle[key] then return end
	gateDebugThrottle[key] = now + GATE_DEBUG_THROTTLE_SECS
	gateWrite(msg)
end

local function emitGateDebug(spellID, spellName, reason, detail)
	if not E.traceOn() then return end
	local msg = "[GATE: " .. reason .. "] " .. tostring(br.functions.misc:plainText(spellName)) .. " (" .. tostring(spellID) .. ")"
	-- Detail numbers are made printable where they're built (plain); anything still flagged would
	-- hide the whole line, so only the detail is left out
	if detail then msg = msg .. " — " .. (br.functions.misc:isFlagged(detail) and "(detail holds a secret value)" or detail) end
	E.writeGateLine(spellID, reason, msg)
end

-- Facts about a spell that only change when the character's spells or talents do. Kept until
-- cast:clearSpellFacts(), which the spell/talent/level events call (Readers/common.lua).
-- Whether a spell is known isn't kept: some spells only exist while a form or buff is up, and
-- the spellbook event isn't guaranteed then.
local spellFacts = {}       -- spellID -> { spellType, baseCooldown (the GCD it triggers, ms), ownCooldown (ms) }
local talentKeyBySpell = {} -- spellID -> talent key, built from talentKeySource
local talentKeySource = nil

function cast:clearSpellFacts()
	br.game.wipe(spellFacts)
	talentKeySource = nil
end

local function getSpellFacts(spellID, baseSpellName)
	local facts = spellFacts[spellID]
	if facts == nil then
		facts = {
			spellType    = br.functions.spell:getSpellType(baseSpellName),
			baseCooldown = select(2, br.game.GetSpellBaseCooldown(spellID)) or 0,
			-- the spell's own cooldown (War Stomp's 2 min), apart from the GCD
			ownCooldown  = plain(br.game.GetSpellBaseCooldown(spellID)) or 0,
		}
		-- "Unknown" / "Invalid" can mean the spell isn't available right now; ask again next time
		if facts.spellType ~= "Unknown" and facts.spellType ~= "Invalid" then spellFacts[spellID] = facts end
	end
	return facts
end

-- The talent list key whose spell ID this is, or nil when the spell isn't a talent.
local function getTalentKey(spellID, allTalents)
	if talentKeySource ~= allTalents then
		talentKeySource = allTalents
		br.game.wipe(talentKeyBySpell)
		for key, id in pairs(allTalents) do
			if talentKeyBySpell[id] == nil then talentKeyBySpell[id] = key end
		end
	end
	return talentKeyBySpell[spellID]
end

-- buildSpellContext: the spell info and computed values the gates and the dispatch need.
-- Built lazily: each group of values is read from the game the first time a gate or the
-- dispatch asks for one of its fields, then kept on the context for the rest of this attempt.
-- A refusal only pays for what the refusing gate looked at. (A group's fields can be nil, so
-- "already read" is tracked per group, not by the field being present.)
local contextGroups = {} -- field name -> loader(ctx) that rawsets every field of its group

local function defineGroup(fields, loader)
	for _, field in ipairs(fields) do contextGroups[field] = loader end
end

defineGroup({ "spellName", "icon", "rawCastTime", "castTime", "minRange", "maxRange", "hasNoRange" }, function(ctx)
	local info = br.game.C_Spell.GetSpellInfo(ctx.spellID)
	local spellName, icon, rawCastTime = info and info.name, info and info.iconID, info and info.castTime
	local minRange, maxRange = info and info.minRange, info and info.maxRange
	-- Some spells return 0 for maxRange on the override; fall back to the base spell.
	if (not maxRange or maxRange == 0) and ctx.baseSpellID and ctx.baseSpellID ~= ctx.spellID then
		local baseInfo = br.game.C_Spell.GetSpellInfo(ctx.baseSpellID)
		minRange, maxRange = baseInfo and baseInfo.minRange, baseInfo and baseInfo.maxRange
	end
	-- Cast time in seconds, only when prediction was asked for, plus any padding.
	local castTime = ctx.predict and (rawCastTime or 0) / 1000 or 0
	if ctx.predictPad then castTime = castTime + ctx.predictPad end
	-- maxRange 0 from the API: for castType "pet" that's the literal melee range (checkRange
	-- uses distance <= 5); for every other cast type it means "unspecified", so effectRng.
	rawset(ctx, "hasNoRange", not maxRange or maxRange == 0)
	if not maxRange or maxRange == 0 then
		maxRange = (ctx.castType == "pet") and 0 or tonumber(ctx.requestedRng)
	else
		maxRange = tonumber(maxRange)
	end
	rawset(ctx, "spellName", spellName)
	rawset(ctx, "icon", icon)
	rawset(ctx, "rawCastTime", rawCastTime or 0)
	rawset(ctx, "castTime", castTime)
	rawset(ctx, "minRange", minRange or 0)
	rawset(ctx, "maxRange", maxRange)
end)

defineGroup({ "baseSpellID", "overrideSpellID" }, function(ctx)
	rawset(ctx, "baseSpellID", br.game.C_Spell.GetBaseSpell(ctx.spellID))
	rawset(ctx, "overrideSpellID", br.game.C_Spell.GetOverrideSpell(ctx.spellID))
end)

defineGroup({ "baseSpellName" }, function(ctx)
	local baseSpellID = ctx.baseSpellID
	rawset(ctx, "baseSpellName", baseSpellID == ctx.spellID and ctx.spellName or br.functions.spell:getName(baseSpellID))
end)

defineGroup({ "spellType", "baseCooldown", "ownCooldown" }, function(ctx)
	local facts = getSpellFacts(ctx.spellID, ctx.baseSpellName)
	rawset(ctx, "spellType", facts.spellType)
	rawset(ctx, "baseCooldown", facts.baseCooldown)
	rawset(ctx, "ownCooldown", facts.ownCooldown)
end)

defineGroup({ "spellCD" }, function(ctx)
	rawset(ctx, "spellCD", br.functions.spell:getSpellCD(ctx.spellID) or 0)
end)

defineGroup({ "globalCD" }, function(ctx)
	rawset(ctx, "globalCD", br.functions.spell:getGlobalCD())
end)

-- IsSpellUsable returns (isUsable, insufficientPower); both are kept so gateUsable can tell a
-- pure power shortfall apart from a wrong-form/other failure (clearcasting fix).
defineGroup({ "isUsable", "insufficientPower" }, function(ctx)
	local isUsable, insufficientPower = br.game.C_Spell.IsSpellUsable(ctx.spellID)
	rawset(ctx, "isUsable", isUsable)
	rawset(ctx, "insufficientPower", insufficientPower)
	if br.debug.form then br.debug.form:noteUsable(ctx.spellID, isUsable, insufficientPower) end
end)

defineGroup({ "gcdMax", "updateRate", "latency" }, function(ctx)
	local frame = E.getFrameValues()
	rawset(ctx, "gcdMax", frame.gcdMax)
	rawset(ctx, "updateRate", frame.updateRate)
	rawset(ctx, "latency", frame.latency)
end)

-- When this spell last went off (UNIT_SPELLCAST events), 0 if it hasn't. Read only: writing a
-- placeholder here made cast.timeSinceLast report a spell that was never cast as just cast.
defineGroup({ "lastCastTime" }, function(ctx)
	rawset(ctx, "lastCastTime", cast:getLastCastTime(ctx.spellID))
end)

local contextMeta = {
	__index = function(ctx, field)
		local loader = contextGroups[field]
		if loader == nil then return nil end
		local loaded = rawget(ctx, "loadedGroups")
		if loaded[loader] then return nil end -- read already; the value is nil
		loaded[loader] = true
		loader(ctx)
		return rawget(ctx, field)
	end,
}

-- spellCD: the cooldown the precheck already read, if it did.
function E.buildSpellContext(spellID, predict, predictPad, castType, effectRng, spellCD)
	-- For cone and rect casts the slot after the reach is their shape (createCastFunction), not
	-- ground prediction
	if castType == "cone" or castType == "rect" then predict = nil end
	return setmetatable({
		spellID      = spellID,
		predict      = predict,
		predictPad   = predictPad,
		castType     = castType,
		requestedRng = effectRng,
		spellCD      = spellCD,
		loadedGroups = {},
	}, contextMeta)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Gate functions
--
-- Each returns (true) on pass, or (false, "REASON_CODE", "human detail") on
-- fail.  The gate runner calls emitGateDebug on any failure when debug output
-- is enabled.
-- ─────────────────────────────────────────────────────────────────────────────

local function gateSpellID(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	if ctx.baseSpellID == ctx.spellID or ctx.overrideSpellID == ctx.spellID then
		if br.empowerID ~= nil and br.empowerID ~= 0 then
			-- Empowered spell in progress; only allow that specific spell.
			if ctx.spellID ~= br.empowerID then
				return false, "EMPOWER_LOCKED",
					"empowerID=" .. tostring(br.empowerID) .. " != spellID=" .. tostring(ctx.spellID)
			end
		end
		return true
	end
	return false, "SPELL_ID_MISMATCH",
		"base=" .. tostring(ctx.baseSpellID) ..
		" override=" .. tostring(ctx.overrideSpellID) ..
		" spellID=" .. tostring(ctx.spellID)
end

local function gateOwnCooldownBehindItself(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Inside the queue window a spell may be pre-cast behind its own cast (Wrath -> Wrath). One with a cooldown of
	-- its own can't follow itself: the cooldown starts when this cast ends, so the game refuses the second one
	-- (2026-11-13 fight 8: War Stomp pre-cast behind War Stomp, "Ability is not ready yet")
	if ctx.ownCooldown <= 0 then return true end
	local remain = E.getSameSpellCastRemain(ctx.spellID)
	if remain <= 0 then return true end
	return false, "ALREADY_CASTING",
		string.format("casting it (%.2fs left), its %.0fs cooldown starts when it ends", plain(remain), ctx.ownCooldown / 1000)
end

local function gateDoubleCast(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Guards instants against a lagged second press. Spells with a cast time are
	-- covered by the casting checks instead; measuring from when the last one landed
	-- would block pre-casting the same spell behind itself.
	if ctx.rawCastTime > 0 then return true end
	-- From BR's own send when that is the cast that went off: the success event comes a round trip after the
	-- send, and adding latency to that held a repeated instant (Claw after Claw) 0.1-0.2 s past the global
	-- cooldown, while any other spell went out at its end. A key press or a failed send has no such send
	-- before the success: measured from the success, with the latency, as before.
	local from, window = ctx.lastCastTime, ctx.gcdMax + ctx.latency
	local sentAt = E.sentAt and E.sentAt[ctx.spellID]
	if sentAt ~= nil and sentAt <= from and from - sentAt <= 1 then from, window = sentAt, ctx.gcdMax end
	local elapsed = br.game.GetTime() - from
	if elapsed > window then return true end
	return false, "DOUBLE_CAST",
		string.format("cast %.2fs ago, window=%.2fs (GCD %.2fs + lat %.0fms)",
			plain(elapsed), plain(window), plain(ctx.gcdMax), plain(ctx.latency * 1000))
end

local function gateDiesSoon(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Self or friendly targets never fail this check.
	if thisUnit == nil
		or br.game.UnitIsUnit(thisUnit, "player")
		or br.game.UnitIsFriend(thisUnit, "player")
	then
		return true
	end
	-- castType "dead" is handled separately below; skip dies-soon for it.
	if castType == "dead" then return true end
	local castSeconds = ctx.rawCastTime / 1000
	if castSeconds <= ctx.gcdMax then return true end
	-- Pre-cast behind the player's current cast, it starts when that one ends
	local wait = math.max(0, br.engines.cast:getCastTimeRemain("player"))
	local ttd = br.engines.ttdTable:getSoonestTTD(thisUnit)
	if wait + castSeconds < ttd then return true end
	return false, "DIES_SOON", string.format("castTime=%.2fs wait=%.2fs TTD=%.2fs", plain(castSeconds), plain(wait), plain(ttd))
end

-- IsSpellUsable answers for your target's combo points: a finisher at another enemy that holds them reads
-- unusable (2026-11-27 logs: Claw at 5/5 on a Voidwalker while Bite and Rip read NOT_USABLE). The game decides there.
local function holdsComboPointsOffTarget(thisUnit)
	if thisUnit == nil or br.game.UnitIsUnit(thisUnit, "target") or br.game.UnitIsFriend(thisUnit, "player") then return false end
	local points = br.functions.power:getPower(thisUnit, 4)
	return br.functions.misc:canUseValue(points) and points > 0
end

local function gateUsable(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Pet abilities live in the pet spellbook; C_Spell.IsSpellUsable on the player
	-- returns false regardless of the actual pet cooldown/focus state — check focus directly.
	if castType == "pet" then
		-- getSpellCost uses C_Spell.GetSpellPowerCost which returns the spell's resource cost
		-- and power type from the spell definition, even for pet ability IDs.
		-- If the API returns 0 (e.g. not exposed for this spell), the check is skipped safely.
		local minCost, _, powerType = br.functions.power:getSpellCost(ctx.spellID)
		if minCost and minCost > 0 then
			local petPower = powerType
				and (br.game.UnitPower("pet", powerType) or 0)
				or  (br.game.UnitPower("pet") or 0)
			if petPower < minCost then
				return false, "NOT_USABLE",
					string.format("pet focus %d < cost %d", plain(petPower), plain(minCost))
			end
		end
		return true
	end
	-- A discount (Clearcasting, Omen of Clarity) is in the cost the game reports: on Forever Ravage, Rake, Claw and
	-- Ferocious Bite read Energy 0 under Clearcasting (2026-11-22 Cast.log); a shortcut that treated every spell as
	-- free sent Cat Form 9 times in 2 s on too little mana (2026-11-21 16:55), and TBC Shaman's takes only 40% off.
	-- IsSpellUsable returns false when the player lacks resources, wrong form, etc.
	-- nil means "usable but no resource requirement" — treat as pass.
	if ctx.isUsable ~= false or (not ctx.insufficientPower and holdsComboPointsOffTarget(thisUnit)) then
		-- Power earlier casts have taken but the client hasn't charged yet isn't available
		local affordable, detail = E.affordableAfterPromised(ctx.spellID)
		if not affordable then return false, "NOT_USABLE", detail end
		-- Nor is the mana kept to shift back into a form left in combat
		affordable, detail = E.affordableWithReshift(ctx.spellID, ctx.spellName)
		if affordable then return true end
		return false, "NOT_USABLE", detail
	end
	-- TBC's IsSpellUsable says short of power on the base cost while Clearcasting is up (a low-energy Shred
	-- would be skipped): then, and only for power, the cost the game reports decides
	if ctx.insufficientPower and br.functions.aura:isBuffUp("clearcasting") then
		local affordable, detail = E.affordableAfterPromised(ctx.spellID)
		if affordable then return true end
		return false, "NOT_USABLE", detail
	end
	return false, "NOT_USABLE",
		"IsSpellUsable=false (wrong form / insufficient power)"
end

-- The GCD ends with the player's cast, and that cast ends inside the spell queue window: the game
-- queues whatever is sent now, instant or not, so the GCD isn't a reason to hold it. Not for channels
-- (a send would cut them). 2026-10-26: at each Lightning Bolt's end, Earth Shock (instant, own
-- cooldown) was held for the GCD left and the next bolt (cast time) went first, three times running,
-- though the profile asked for the shock first.
local GCD_WITH_CAST_SLACK = 0.05
local function gcdEndsWithQueuedCast(gcd)
	local castName, _, _, _, endTime = br.game.UnitCastingInfo("player")
	if castName == nil or endTime == nil then return false end
	local castRemain = endTime / 1000 - br.game.GetTime()
	return castRemain > 0 and castRemain <= br.engines.cast:getQueueWindow() and gcd <= castRemain + GCD_WITH_CAST_SLACK
end

local function gateCooldownTimer(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Pet abilities: GetSpellCooldown does not reflect pet bar state from the player
	-- side.  Use GetPetActionCooldown on the actual bar slot — the only TBC-compatible
	-- source of truth for per-ability cooldown state.
	if castType == "pet" then
		local slot = br.functions.pet:getBarSlot(ctx.spellName)
		if slot and br.game.GetPetActionCooldown then
			local cdStart, cdDuration = br.game.GetPetActionCooldown(slot)
			if cdStart and cdDuration and cdDuration > 0
					and (cdStart + cdDuration) > br.game.GetTime() then
				return false, "PET_ON_COOLDOWN",
					string.format("petCD=%.2fs remaining", plain((cdStart + cdDuration) - br.game.GetTime()))
			end
		end
		-- castTimers fallback: covers CastPetAction attempts where the game did not apply a
		-- bar cooldown (e.g. pet was out of range so the ability queued but never executed).
		-- The dispatch always writes castTimers, so this prevents rapid-fire retries even
		-- when GetPetActionCooldown still reports 0 on the same or next tick.
		if E.castTimers then
			local t = E.castTimers[ctx.spellID]
			if t and t > br.game.GetTime() then
				return false, "PET_CAST_TIMER",
					string.format("pet cast timer expires in %.2fs", t - br.game.GetTime())
			end
		end
		return true
	end
	if E.castTimers == nil then return true end -- not yet initialised; pass
	local t = E.castTimers[ctx.spellID]
	if t == nil or t < br.game.GetTime() then
		if ctx.spellCD <= ctx.updateRate then return true end
		-- The game reports the GCD as the cooldown of every spell on it: no longer than the GCD left
		-- is the GCD, not the spell's own cooldown
		local gcd = plain(br.functions.spell:getGlobalCD() or 0)
		if plain(ctx.spellCD) <= gcd + 0.01 then
			if gcdEndsWithQueuedCast(gcd) then return true end
			return false, "GCD_BLOCKED", string.format("GCD %.2fs", gcd)
		end
		return false, "ON_COOLDOWN",
			string.format("spellCD=%.2fs updateRate=%.3fs", plain(ctx.spellCD), plain(ctx.updateRate))
	end
	return false, "CAST_TIMER",
		string.format("castTimer expires in %.2fs", t - br.game.GetTime())
end

-- Cheap refusal before the full spell context. The rotation runs every tick, also during the
-- GCD, and most spells it asks about then are simply on cooldown; the cooldown gate needs only
-- the spell's cooldown, BR's cast timer and the update rate, so it runs on those alone first and
-- the context (about eight more game calls) is only built for spells that might pass. Same gate,
-- same refusal record and debug line as the full gate run.
local precheckCtx = {}
local knownAt, knownOf = nil, {}
local function knownThisFrame(spellID)
	local now = br.game.GetTime()
	if now ~= knownAt then knownAt = now; br.game.wipe(knownOf) end
	local known = knownOf[spellID]
	if known == nil then
		known = br.functions.spell:isKnown(spellID) and true or false
		knownOf[spellID] = known
	end
	return known
end
-- Returns true (and the cooldown it read, for the context) when the spell might pass.
function E.cooldownPrecheck(spellID, castType, isAbleCheck)
	if castType == "pet" or E.castTimers == nil then return true end
	precheckCtx.spellID = spellID
	precheckCtx.spellCD = br.functions.spell:getSpellCD(spellID) or 0
	precheckCtx.updateRate = E.getFrameValues().updateRate
	local pass, reason, detail = gateCooldownTimer(precheckCtx, nil, castType)
	if pass then return true, precheckCtx.spellCD end
	-- The game gives a spell the character doesn't have the GCD as its cooldown, so during the GCD it
	-- would be refused as GCD_BLOCKED here, before the known gate: say it isn't known (2026-10-26:
	-- Earth Shock at level 3 went NOT_KNOWN / GCD_BLOCKED by turns in Gate.log)
	-- (a cooldown refusal only, asked once a frame per spell: during the GCD ~40 spells a tick land here)
	if (reason == "GCD_BLOCKED" or reason == "ON_COOLDOWN") and castType ~= "known" and not knownThisFrame(spellID) then
		reason, detail = "NOT_KNOWN", "isKnown=false castType=" .. tostring(castType)
	end
	E.recordRefusal(spellID, reason, detail)
	if not isAbleCheck then
		emitGateDebug(spellID, br.functions.spell:getName(spellID), reason, detail)
	end
	return false
end

local function gateGCD(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Pass if: GCD is clear, OR spell has its own CD ready, OR spell has no base CD (instant),
	-- OR a cast is already in progress and will complete within the update window.
	if ctx.globalCD <= 0 then return true end
	if ctx.spellCD <= 0 then return true end
	if ctx.baseCooldown <= 0 then return true end
	if ctx.rawCastTime > 0 then
		local castTimeRemain = br.engines.cast:getCastTimeRemain("player")
		if castTimeRemain <= ctx.updateRate then return true end
	end
	-- Only the GCD holds it, and that ends with a cast inside the queue window: instants queue too
	if plain(ctx.spellCD) <= plain(ctx.globalCD) + 0.01 and gcdEndsWithQueuedCast(plain(ctx.globalCD)) then return true end
	return false, "GCD_BLOCKED",
		string.format("globalCD=%.2fs spellCD=%.2fs baseCooldown=%d",
			plain(ctx.globalCD), plain(ctx.spellCD), plain(ctx.baseCooldown))
end

local function gateKnownTalent(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- Known check.
	-- For pet castType, scan the pet action bar by name — the only TBC-compatible
	-- way to verify the pet actually has this ability (spell-knowledge APIs that
	-- accept isPetSpell do not exist on TBC Classic 2.5.x).
	if castType == "pet" then
		if not br.functions.pet:getBarSlot(ctx.spellName) then
			return false, "NOT_KNOWN",
				"Pet ability '" .. tostring(ctx.spellName) .. "' not found on pet action bar"
		end
		-- Talent table not applicable for pet spells.
		return true
	end
	local isCondemn = allSpells and (ctx.spellID == allSpells.condemn or ctx.spellID == allSpells.condemnMassacre)
	local isKnown = br.functions.spell:isKnown(ctx.spellID)
	if not isKnown and castType ~= "known" and not isCondemn then
		return false, "NOT_KNOWN",
			"isKnown=false castType=" .. tostring(castType)
	end
	-- Talent check.
	if allTalents then
		local talentKey = getTalentKey(ctx.spellID, allTalents)
		if talentKey ~= nil and not (br.functions.spell:hasTalent(talentKey) or isKnown) then
			return false, "NO_TALENT",
				"talent '" .. tostring(talentKey) .. "' not active"
		end
	end
	return true
end

local function gateHardCC(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	-- The detail names the loss-of-control type (2026-10-19, Forever: HARD_CC refusals in Bear fights
	-- with no visible crowd control; which effect was it?)
	if br.functions.combat
		and br.functions.combat.cannotCast
		and br.functions.combat:cannotCast(ctx.spellID)
	then
		local event = br.functions.combat.hasHardControl and select(2, br.functions.combat:hasHardControl())
		return false, "HARD_CC", "cannotCast=true, " .. tostring(event and event.locType)
	end
	return true
end

-- Returns true if spellID maps to a shapeshift/stance toggle button.
-- These report IsCurrentSpell=true while the form is *active*, but the player
-- can legitimately force-recast them (e.g. powershift via "/cast !Cat Form") —
-- blocking them here would silently break that pattern.
-- Cache is rebuilt whenever the form count changes (talent respec / level-up).
local shapeshiftFormCache = nil
local function isShapeshiftFormSpell(spellID)
	if not br.game.GetNumShapeshiftForms or not br.game.GetShapeshiftFormInfo then
		return false
	end
	local count = br.game.GetNumShapeshiftForms()
	if not shapeshiftFormCache or shapeshiftFormCache.count ~= count then
		shapeshiftFormCache = { count = count }
		for i = 1, count do
			local _, _, _, formSpellID = br.game.GetShapeshiftFormInfo(i)
			if formSpellID then
				shapeshiftFormCache[formSpellID] = true
			end
		end
	end
	return shapeshiftFormCache[spellID] == true
end

local function gateAutoRepeat(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	local spellName = ctx.spellName
	if br.game.C_Spell.IsAutoRepeatSpell(spellName) then
		return false, "AUTO_REPEAT", "IsAutoRepeatSpell=true"
	end
	-- Block any non-pet spell that IsCurrentSpell reports as already active/queued
	-- (e.g. Heroic Strike / Maul / Raptor Strike sitting in the melee queue).
	-- Exception: shapeshift/stance toggle spells report IsCurrentSpell=true while
	-- the form is active, but they are safe to force-recast with the ! prefix —
	-- do not block those here.
	-- Skipped for pet castType: pet abilities are not current player spells, and
	-- auto-cast enabled pet abilities could spuriously match on some clients.
	-- Also not blocked: the spell we're casting right now, once it's inside the
	-- queue window (pre-casting the next Wrath behind the current one).
	if castType ~= "pet" and br.game.C_Spell.IsCurrentSpell(ctx.spellID) then
		local castingInWindow = E.getSameSpellCastRemain(ctx.spellID) > 0
			and not E.isCastingOutsideQueueWindow(ctx.spellID)
		if not isShapeshiftFormSpell(ctx.spellID) and not castingInWindow then
			return false, "CURRENT_SPELL", "IsCurrentSpell=true (already queued)"
		end
	end
	return true
end

local function gateDeadCheck(ctx, thisUnit, castType, allTalents, allSpells) -- luacheck: ignore 212
	if castType ~= "dead" then return true end
	if thisUnit == nil then return true end
	if br.game.UnitIsDeadOrGhost(thisUnit) then return true end
	return false, "NOT_DEAD_TARGET", "castType=dead but unit is alive"
end

-- Ordered list of gates executed by runGates. All gate functions share the
-- uniform signature (ctx, thisUnit, castType, allTalents, allSpells) so the
-- runner can call every entry identically without branching.
-- Every gate has to pass, so the order only decides how much work a refusal costs and which
-- reason "/br why" shows. Known comes first so an unlearned spell is reported as that rather
-- than as unusable; then the cheap checks that refuse most often (cooldown, power, GCD), and
-- the ones that ask the game or other engines last.
local GATE_FUNCTIONS = {
	gateSpellID,
	gateKnownTalent,
	gateCooldownTimer,
	gateOwnCooldownBehindItself,
	gateUsable,
	gateGCD,
	gateDoubleCast,
	gateDeadCheck,
	gateAutoRepeat,
	gateDiesSoon,
	gateHardCC,
}

-- runGates: execute all gate functions in order.
-- Returns true on full pass, or false with the failing reason code.
-- isAbleCheck: when true (cast.able calls), gate failures are expected and not printed.
function E.runGates(ctx, thisUnit, castType, isAbleCheck)
	local allTalents = br.runner and br.runner.spells and br.runner.spells.talents
	local allSpells  = br.runner and br.runner.spells
	for _, gateFn in ipairs(GATE_FUNCTIONS) do
		local pass, reason, detail = gateFn(ctx, thisUnit, castType, allTalents, allSpells)
		if not pass then
			E.recordRefusal(ctx.spellID, reason, detail)
			-- cast.able asks aren't written, except HARD_CC: rare, and its detail names the effect
			if not isAbleCheck or reason == "HARD_CC" then
				emitGateDebug(ctx.spellID, ctx.spellName, reason, detail)
			end
			return false, reason
		end
	end
	return true
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Per-tick gate result cache
--
-- When cast.able.X() (debug=true) passes all gates we cache the context keyed
-- by (spellID | castType | rawUnit).  If cast.X() is called in the same Lua
-- frame with the same arguments, we skip re-running buildSpellContext and the
-- gate runner entirely and reuse the cached ctx.
--
-- WoW Lua is single-threaded and synchronous: no C-side game state changes
-- between two calls in the same frame, so reusing the gate result is correct
-- until BR itself acts. An entry holds for its own frame (GetTime is the
-- frame's time) and until the next send, item use or cast stop (cast.actions):
-- a send promises power, which the gates of a later cast in the same tick
-- must see (20 Rage: Maul passed, Demoralizing Roar went out, Maul was sent on
-- the Rage already promised).
-- ─────────────────────────────────────────────────────────────────────────────

local gateCache = {}
local nextSweep = 0 -- keys hold a unit (per-mob picks): entries of killed mobs are never asked for again

function E.gateCacheKey(spellID, castType, thisUnitArg)
	return tostring(spellID) .. "|" .. tostring(castType or "norm") .. "|" .. tostring(thisUnitArg or "nil")
end

function E.gateCacheStore(key, ctx)
	local now = br.game.GetTime()
	if now >= nextSweep then
		nextSweep = now + 1
		for k, entry in pairs(gateCache) do
			if entry.at ~= now then gateCache[k] = nil end
		end
	end
	gateCache[key] = { ctx = ctx, at = now, actions = br.engines.cast.actions }
end

-- Returns the cached ctx if valid, nil otherwise.
function E.gateCacheGet(key)
	local entry = gateCache[key]
	if entry and entry.at == br.game.GetTime() and entry.actions == br.engines.cast.actions then
		return entry.ctx
	end
	gateCache[key] = nil -- another frame, or BR acted since: clear slot
	return nil
end
