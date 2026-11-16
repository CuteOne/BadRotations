local _, br = ...
---@class br.functions.combat
br.functions.combat = br.functions.combat or {}
local combat = br.functions.combat
local threatCache = {} -- object pointer -> { value, time } (0.1 s)
local lastThreatSweep = 0

local function threatSituation(friendlyUnit, enemyUnit)
	if not br.game.UnitIsVisible(friendlyUnit) then
		return false
	end
	local status = br.game.UnitThreatSituation(friendlyUnit, enemyUnit)
	-- Also check detailed threat situation as a fallback
	if status == nil then
		local _, _, _, _, threatPercent = br.game.UnitDetailedThreatSituation(friendlyUnit, enemyUnit)
		-- If we have any threat percentage, consider it a valid threat situation
		if threatPercent and threatPercent > 0 then
			if br.functions.misc:isChecked("Threat Debug") then
				br.log:say("Threat", "Detailed: " .. br.game.UnitName(friendlyUnit) .. " has " ..
					br.functions.misc:round2(threatPercent, 1) .. "% threat on " .. br.game.UnitName(enemyUnit))
			end
			return true
		end
	end
	return status ~= nil
end

-- if canAttack("player","target") then
function combat:canAttack(Unit1, Unit2)
	if Unit1 == nil then
		Unit1 = "player"
	end
	if Unit2 == nil then
		Unit2 = "target"
	end
	return br.game.UnitCanAttack(Unit1, Unit2)
end

-- Returns true if the player cannot cast *this* spell due to hard loss of control.
-- Allows "regain control" spells (e.g., freedom/berserker rage) via canRegainControl().
function combat:cannotCast(spellID)
	if not br.game.C_LossOfControl then return false end
	if not combat:hasHardControl() then return false end
	local LoC = br.game.C_LossOfControl
	for i = 0, LoC.GetActiveLossOfControlDataCount() do -- 0 as well, as hasHardControl reads
		local event = LoC.GetActiveLossOfControlData(i)
		if event and event.locType and combat:controlBlocks(event.locType, spellID)
			and not (spellID ~= nil and combat:canRegainControl(spellID, event.locType))
		then
			return true
		end
	end
	return false
end

function combat:canRegainControl(spellID, controlEvent)
	local class = select(3, br.game.UnitClass("player"))
	-- Warrior. What each spell breaks is what it gives immunity to (the server lets a spell through a
	-- control effect its own immunity covers): Berserker Rage Fear and Incapacitate (Sap, Gouge), Death
	-- Wish and Recklessness Fear; none of them a stun (Forever's SpellEffect, 2026-11-14: mechanic
	-- immunity 5 and 14 on Berserker Rage, 5 on the other two). Improved Berserker Rage adds removing
	-- movement impairing effects.
	if class == 1 then
		local fear = controlEvent == "FEAR" or controlEvent == "FEAR_MECHANIC"
		if spellID == (br.functions.spell:getHighestSpellID("berserkerRage")) then
			if fear or controlEvent == "INCAPACITATE" or controlEvent == "INCAPACITATE_MECHANIC" then return true end
			if (controlEvent == "ROOT" or controlEvent == "SNARE")
				and br.functions.spell:isKnown(br.functions.spell:getHighestSpellID("improvedBerserkerRage"))
			then
				return true
			end
		end
		if fear and (spellID == (br.functions.spell:getHighestSpellID("deathWish"))
				or spellID == (br.functions.spell:getHighestSpellID("recklessness")))
		then
			return true
		end
	end
	-- Paladin
	if class == 2 then
		if spellID == (br.functions.spell:getHighestSpellID("blessingOfFreedom")) and (controlEvent == "ROOT" or controlEvent == "SNARE") then
			return true
		end
	end
	-- Hunter
	if class == 3 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- Rogue
	if class == 4 then
	end
	-- Priest
	if class == 5 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- Death Knight
	if class == 6 then
		if spellID == (br.functions.spell:getHighestSpellID("lichborne")) and --Lichborne
			(controlEvent == "CHARM" or controlEvent == "FEAR" or controlEvent == "FEAR_MECHANIC" or controlEvent == "SLEEP")
		then
			return true
		end
		if spellID == (br.functions.spell:getHighestSpellID("desecratedGround")) and --Desecrated Ground
			(controlEvent == "ROOT" or controlEvent == "SNARE")
		then
			return true
		end
	end
	-- Shaman
	if class == 7 then
		if spellID == (br.functions.spell:getHighestSpellID("spiritWalk")) and -- Spirit Walk
			(controlEvent == "ROOT" or controlEvent == "SNARE")
		then
			return true
		end
		if spellID == (br.functions.spell:getHighestSpellID("windwalkTotem")) and --Windwalk Totem
			(controlEvent == "ROOT" or controlEvent == "SNARE")
		then
			return true
		end
	end
	-- Mage
	if class == 8 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- Warlock
	if class == 9 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- Monk
	if class == 10 then
		if spellID ==(br.functions.spell:getHighestSpellID("tigersLust")) and -- Tiger's Lust
			(controlEvent == "ROOT" or controlEvent == "SNARE")
		then
			return true
		end
		if spellID == (br.functions.spell:getHighestSpellID("nimbleBrew")) and -- Nimble Brew
			(controlEvent == "ROOT" or controlEvent == "SNARE" or controlEvent == "STUN" or controlEvent == "STUN_MECHANIC"
			or controlEvent == "FEAR" or controlEvent == "FEAR_MECHANIC")
		then
			return true
		end
	end
	-- Druid
	if class == 11 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- DemonHunter
	if class == 12 then
		if controlEvent == "ROOT" or controlEvent == "SNARE" then
			return true
		end
	end
	-- Evoker
	if class == 13 then
	end
	return false
end

-- When the player entered and last left combat (GetTime). Runtime state, set from the combat events
-- (Readers/common.lua); it used to live in the saved settings, which aren't there before a spec loads.
local combatStartedAt, combatEndedAt = nil, nil

-- Seconds in combat (to the millisecond), 0 out of combat.
-- if br.functions.combat:getCombatTime() <= 5 then
function combat:getCombatTime()
	if not br.game.UnitAffectingCombat("player") then return 0 end
	-- In combat without the event (a reload mid-fight): count from now
	if combatStartedAt == nil then combatStartedAt = br.game.GetTime() end
	return math.floor((br.game.GetTime() - combatStartedAt) * 1000) / 1000
end

-- if getLowAlliesInTable(60, nNove) > 3 then
function combat:getLowAlliesInTable(Value, unitTable)
	local lowAllies = 0
	for i = 1, #unitTable do
		if unitTable[i].hp <= Value then
			lowAllies = lowAllies + 1
		end
	end
	return lowAllies
end

-- Seconds since leaving combat (to the millisecond), 0 in combat; with no combat yet this session,
-- the game's uptime (GetTime), i.e. "a long time".
function combat:getOoCTime()
	if br.game.UnitAffectingCombat("player") then return 0 end
	if combatEndedAt == nil then return br.game.GetTime() end
	return math.floor((br.game.GetTime() - combatEndedAt) * 1000) / 1000
end

-- Loss-of-control types that count as "hard" (typically prevent casting/attacking)
local HARD_CONTROL_TYPES = {
	STUN = true,
	STUN_MECHANIC = true,
	FEAR = true,
	FEAR_MECHANIC = true,
	CHARM = true,
	SLEEP = true,
	SILENCE = true,
	PACIFY = true,
	PACIFYSILENCE = true,
	INCAPACITATE = true,
	INCAPACITATE_MECHANIC = true,
	DISORIENT = true,
	HORROR = true,
}

-- What a silence or a pacify leaves usable (2026-11-09, Forever: silenced by satyrs, Claw, Rake and
-- Ferocious Bite were refused until it ended, though the game lets them through). Silence stops spells,
-- pacify stops melee and shot abilities, so these two block only one kind; every other hard type blocks
-- everything. A spell paid for with Rage, Focus or Energy counts as an ability: what the client tells
-- addons of a spell, and right for Cat and Bear, Rogues and Warriors (Hunter shots cost mana, so they
-- stay blocked under a silence, as before).
local PARTIAL_CONTROL = { SILENCE = "spells", PACIFY = "abilities" }
local ABILITY_POWER = { [1] = true, [2] = true, [3] = true } -- Enum.PowerType Rage, Focus, Energy

local function isAbility(spellID)
	for _, cost in ipairs(br.functions.power:getSpellCosts(spellID)) do
		if ABILITY_POWER[cost.type] then return true end
	end
	return false
end

-- Whether a loss-of-control type stops this spell (no spell: whether it stops anything). Roots,
-- snares, disarms and school lockouts stop nothing here: the game refuses what they block.
-- if br.functions.combat:controlBlocks(event.locType, spellID) then
function combat:controlBlocks(locType, spellID)
	if not HARD_CONTROL_TYPES[locType] then return false end
	local partial = PARTIAL_CONTROL[locType]
	if partial == nil or spellID == nil then return true end
	return (partial == "abilities") == isAbility(spellID)
end

-- Returns true if the player is under a "hard" loss-of-control effect (typically prevents casting/attacking).
-- Also returns the matching event table (or nil).
function combat:hasHardControl()
	if not br.game.C_LossOfControl then return false, nil end
	local hardTypes = HARD_CONTROL_TYPES
	local eventIndex = br.game.C_LossOfControl.GetActiveLossOfControlDataCount()
	if eventIndex > 0 then
		for i = 0, eventIndex do
			local event = br.game.C_LossOfControl.GetActiveLossOfControlData(i)
			if event and event.locType and hardTypes[event.locType] then
				return true, event
			end
		end
	end
	return false, nil
end

-- Whether this spell frees you now: it breaks one of your loss-of-control effects and none of the
-- others stops it being cast (feared and stunned, Berserker Rage frees nothing). It used to judge only
-- the first effect.
-- if hasNoControl(12345) == true then
function combat:hasNoControl(spellID)
	if not br.game.C_LossOfControl then return false end
	local frees = false
	local eventIndex = br.game.C_LossOfControl.GetActiveLossOfControlDataCount()
	if eventIndex > 0 then
		for i = 0, eventIndex do -- 0 as well, as hasHardControl reads
			local event = br.game.C_LossOfControl.GetActiveLossOfControlData(i)
			if event and event.locType then
				if combat:canRegainControl(spellID, event.locType) then
					frees = true
				elseif combat:controlBlocks(event.locType, spellID) then
					return false
				end
			end
		end
	end
	return frees
end

-- if br.functions.combat:hasThreat("target") then
-- Whether a friendly unit has any threat on an enemy (caller has checked the enemy is visible)
function combat:hasThreat(unit, playerUnit)
	-- Early Exit
	if unit == nil then return false end
	-- Dummy Validation
	if br.functions.unit:isDummy(unit) and br.functions.range:getDistance("target", unit) < 8 then return true end
	-- Damaged Validation
	if br.engines.enemiesEngine.damaged[br.game.ObjectPointer(unit)] ~= nil then
		if br.functions.misc:isChecked("Threat Debug") then --and not br.functions.unit:GetUnitExists("target") then
			br.log:say("Threat", "Damage: " .. br.game.UnitName(unit) .. " was attacked, it now hates you.")
		end
		return true
	end

	-- Early exit for already validated enemies to avoid expensive checks
	-- Safety check: Still verify unit is attackable to handle evade/reset/faction change scenarios.
	-- Only while the unit is in combat itself: otherwise a mob once counted (the pack rule below) stayed
	-- valid for the player's whole fight, after walking off and after the mob it stood near had died
	-- (2026-11-11, Assist set the target to an unaggroed Cave Yeti at 24 yd and Faerie Fire went on it)
	local unitPointer = br.game.ObjectPointer(unit)
	if br.game.UnitAffectingCombat("player") and br.engines.enemiesEngine.enemy[unitPointer] ~= nil
		and br.game.UnitAffectingCombat(unit)
		and br.game.UnitCanAttack("player", unit) and not br.functions.unit:GetUnitIsDeadOrGhost(unit)
	then
		if br.functions.misc:isChecked("Threat Debug") then
			br.log:say("Threat", "Validated Enemy: " .. br.game.UnitName(unit) .. " is already in enemy table.")
		end
		return true
	end

	-- Per-unit cache for expensive threat computation (0.1s TTL)
	-- keyed by the object: "target" after a retarget is another unit, and the sweep drops units gone a second
	local _tcNow = br.game.GetTime()
	if _tcNow - lastThreatSweep > 1 then
		lastThreatSweep = _tcNow
		for k, v in pairs(threatCache) do if _tcNow - v.time > 0.5 then threatCache[k] = nil end end
	end
	local _tcEntry = unitPointer and threatCache[unitPointer]
	if _tcEntry and (_tcNow - _tcEntry.time) < 0.1 then return _tcEntry.value end

	if playerUnit == nil then
		playerUnit = "player"
	end
	-- Who the unit is targeting, read once (its existence, death and target were each read several times)
	local isDead = br.functions.unit:GetUnitIsDeadOrGhost(unit)
	local targetUnit, targetFriend
	if br.functions.unit:GetUnit(unit) == nil or isDead or br.game.UnitIsTapDenied(unit) then
		targetUnit = "None"
	else
		targetUnit = br.game.UnitTarget(unit) or "None"
	end
	if targetUnit == "None" then
		targetFriend = false
	else
		-- By object, not name: names aren't unique (WoW Forever players share display names; hunter pets share
		-- names everywhere), so a name match would count a mob fighting someone else as fighting you.
		targetFriend = (targetUnit == br.game.ObjectPointer("player")
			or (br.functions.unit:GetUnitExists("pet") and targetUnit == br.game.ObjectPointer("pet"))
			or br.game.UnitInParty(targetUnit) or br.game.UnitInRaid(targetUnit))
	end

	-- Validation Checks
	-- Print("Unit: "..tostring(UnitName(unit)).." | Player: "..tostring(playerUnit))
	local playerInCombat = br.game.UnitAffectingCombat("player")
	local unitInCombat = br.game.UnitAffectingCombat(unit)
	-- local unitObject = br.game.ObjectPointer(unit)
	local instance = select(2, br.game.IsInInstance())

	-- Tapped Unit Targeting Validation
	-- Check if tapped unit is targeting player or group (handles quest mobs that turn hostile)
	if br.game.UnitIsTapDenied(unit) and targetFriend then
		if br.functions.misc:isChecked("Threat Debug") then
			br.log:say("Threat", "Tapped Targeting: " ..
				br.game.UnitName(unit) .. " is tapped but targeting " .. br.game.UnitName(targetUnit))
		end
		return true
	end

	-- Unit is Targeting Player/Pet/Party/Raid Validation
	if targetFriend then
		if br.functions.misc:isChecked("Threat Debug") and not br.game.UnitIsUnit("target", unit) then --and not br.functions.unit:GetObjectExists("target") then
			br.log:say("Threat", "Targeting: " ..
				br.game.UnitName(br.functions.unit:GetUnit(unit)) .. " is targeting " .. br.game.UnitName(targetUnit))
		end
		return true
	end
	-- Boss Adds Validation
	if unitInCombat and (instance == "party" or instance == "raid") and br.functions.unit:isBoss(unit) then -- cheap checks first
		if br.functions.misc:isChecked("Threat Debug") then
			br.log:say("Threat", "Boss: " .. br.game.UnitName(unit) ..
				" has threat with you.")
		end
		return true
	end
	-- Summons of an enemy we're fighting (totems, spirits, idols...) have no threat of their own: they
	-- count when their creator is an enemy in combat with the player or group (no list needed)
	if playerInCombat and br.game.UnitCanAttack("player", unit) then
		local creator = br.game.UnitCreator and br.game.UnitCreator(unit)
		creator = creator ~= nil and br.game.ObjectPointer(creator) or nil
		local enemies = br.engines.enemiesEngine
		if creator ~= nil and creator ~= br.game.ObjectPointer("player")
			and (enemies.enemy[creator] ~= nil or enemies.damaged[creator] ~= nil)
		then
			if br.functions.misc:isChecked("Threat Debug") then
				br.log:say("Threat", "Summon: " .. tostring(br.game.UnitName(unit)) .. " was summoned by an enemy you're fighting.")
			end
			return true
		end
	end
	-- Open World Mob Pack Validation: a pack mate is in combat too (social aggro); one that isn't never
	-- aggroed, and attacking it pulls it
	if instance == "none" and playerInCombat and unitInCombat and not br.functions.unit:isCritter(unit) then
		local unitPointer = br.game.ObjectPointer(unit)
		local targetPointer = br.game.ObjectPointer("target")

		-- If unit is already in the enemy engine, it has threat
		if br.engines.enemiesEngine.enemy[unitPointer] ~= nil then
			if br.functions.misc:isChecked("Threat Debug") then
				br.log:say("Threat", "Open World: " .. br.game.UnitName(unit) .. " is in enemy engine and has threat.")
			end
			return true
		end

		-- If unit is near your current target, it's part of the pack
		if br.engines.enemiesEngine.enemy[targetPointer] ~= nil then
			local distanceToTarget = br.functions.range:getDistance("target", unit)
			if distanceToTarget < 8 then
				if br.functions.misc:isChecked("Threat Debug") then
					br.log:say("Threat", "Open World: " .. br.game.UnitName(unit) .. " is within " ..
						br.functions.misc:round2(distanceToTarget, 1) .. "yrds of your target and is considered a threat.")
				end
				return true
			end
		end
	end
	-- Player Threat Validation. No one has threat on an enemy we can't see, or on one that isn't in
	-- combat (it has no threat table), so those skip the per-player threat reads.
	local enemyVisible = unitInCombat and br.game.UnitIsVisible(unit)
	if enemyVisible and not isDead and threatSituation(playerUnit, unit) then
		if br.functions.misc:isChecked("Threat Debug") then --and not br.functions.unit:GetObjectExists("target") then
			br.log:say("Threat", "Player: " .. br.game.UnitName(playerUnit) .. " has threat with " .. br.game.UnitName(unit))
		end
		if unitPointer then threatCache[unitPointer] = { value = true, time = _tcNow } end
		return true
	end
	-- Party/Raid Threat Validation
	if enemyVisible and not isDead and #br.engines.healingEngine.friend >= 1 then
		for i = 1, #br.engines.healingEngine.friend do
			if br.engines.healingEngine.friend[i] then
				local thisUnit = br.engines.healingEngine.friend[i].unit
				if threatSituation(thisUnit, unit) then
					if br.functions.misc:isChecked("Threat Debug") then --and not br.functions.unit:GetObjectExists("target") then
						br.log:say("Threat", "Party/Raid: " ..
							br.game.UnitName(thisUnit) .. " has threat with " .. br.game.UnitName(unit))
					end
					if unitPointer then threatCache[unitPointer] = { value = true, time = _tcNow } end
					return true
				end
			end
		end
	end
	-- Note: Fallback removed - the above checks should be sufficient to detect valid threats
	-- without risking false positives from mobs fighting NPCs or other groups
	if unitPointer then threatCache[unitPointer] = { value = false, time = _tcNow } end
	return false
end

function combat:isIncapacitated(spellID)
	if not br.game.C_LossOfControl then return false end
	-- Initialize tracking table if it doesn't exist
	if not br.incapacitationTracker then
		br.incapacitationTracker = {}
	end

	local event
	local eventIndex = br.game.C_LossOfControl.GetActiveLossOfControlDataCount()
	if eventIndex > 0 then
		for i = 0, eventIndex do
			event = br.game.C_LossOfControl.GetActiveLossOfControlData(i)
			if event then
				local eventType = event.locType
				-- Only effects that stop this spell count (2026-11-09: any effect did, so a disarm or
				-- a silence refused Claw too)
				local canRegain = not (eventType and combat:controlBlocks(eventType, spellID))
					or combat:canRegainControl(spellID, eventType)

				-- If we cannot regain control (meaning we are incapacitated)
				if not canRegain then
					-- Create a unique key for this event type
					local trackerKey = eventType .. "_" .. spellID

					-- If this is a new incapacitation, record the start time
					if not br.incapacitationTracker[trackerKey] then
						br.incapacitationTracker[trackerKey] = br.game.GetTime()
					end

					-- Calculate time since incapacitation started
					local timeSinceStart = br.game.GetTime() - br.incapacitationTracker[trackerKey]

					-- Human-like delay: 0.15 to 0.45 seconds (base 0.3 +/- 0.15)
					-- You can adjust this value or make it configurable
					local reactionDelay = 0.15 + math.random() * 0.3

					-- Only return true (we are incapacitated) if enough time has passed, with the effect's type
					if timeSinceStart >= reactionDelay then
						return true, eventType
					else
						-- Still within reaction time, pretend we haven't noticed yet
						return false
					end
				else
					-- We can regain control, so clean up the tracker
					local trackerKey = eventType .. "_" .. spellID
					br.incapacitationTracker[trackerKey] = nil
				end
			end
		end
	else
		-- No loss of control events, clear all trackers
		br.incapacitationTracker = {}
	end
	return false
end

-- BR's notion of "in combat". For the player this also honours the "Ignore Combat" and
-- "Tank Aggro = Player Aggro" options, and treats the player as in combat while grouped
-- and the target is in combat. Other units only use UnitAffectingCombat.
-- if br.functions.combat:isInCombat("player") then
function combat:isInCombat(thisUnit)
	if thisUnit == nil then thisUnit = "player" end
	if br.game.UnitAffectingCombat(thisUnit) then return true end
	if not br.functions.unit:GetUnitIsUnit(thisUnit, "player") then return false end
	return br.functions.misc:isChecked("Ignore Combat")
		or (br.functions.misc:isChecked("Tank Aggro = Player Aggro") and combat:isTankInCombat())
		or (br.game.GetNumGroupMembers() > 1 and br.game.UnitAffectingCombat("target"))
end

-- True if a tank in the player's party/raid within 40 yards is in combat.
-- if br.functions.combat:isTankInCombat() then
--- True when the player is the tank: their group role is Tank, or they're in a tanking form or
--- stance (br.functions.spell:isTankForm).
function combat:isPlayerTank()
	if br.game.UnitGroupRolesAssigned and br.game.UnitGroupRolesAssigned("player") == "TANK" then return true end
	return br.functions.spell:isTankForm(br.functions.unit:getFormSpellID())
end

--- True when it's a good moment to start a fight (e.g. break a crowd control): the player isn't
--- low on health or mana, or eating or drinking, and in a group the tanks aren't low on health.
--- Thresholds: the Ready To Fight Health / Mana options (Targeting page; health 60 when unset).
function combat:isReadyToFight()
	local unitFns, misc = br.functions.unit, br.functions.misc
	local readyHealth = misc:getValue("Ready To Fight Health")
	if readyHealth <= 0 then readyHealth = 60 end
	-- 0 means no mana requirement (the option registers 40 at startup)
	local readyMana = misc:getValue("Ready To Fight Mana")
	if unitFns:getHP("player") < readyHealth then return false end
	if readyMana > 0 and unitFns:usesMana() then
		local maxMana = br.game.UnitPowerMax("player", 0)
		if maxMana > 0 and br.game.UnitPower("player", 0) / maxMana * 100 < readyMana then return false end
	end
	if unitFns:isEating("player") or unitFns:isDrinking("player") then return false end
	local healing = br.engines.healingEngineFunctions
	if br.game.GetNumGroupMembers() > 1 and healing and healing.getTanksTable then
		for _, tank in ipairs(healing:getTanksTable()) do
			if unitFns:getHP(tank.unit) < readyHealth then return false end
		end
	end
	return true
end

function combat:isTankInCombat()
	local instance = select(2, br.game.IsInInstance())
	if instance ~= "raid" and instance ~= "party" then return false end
	local tanksTable = br.engines.healingEngineFunctions:getTanksTable()
	if tanksTable == nil then return false end
	for i = 1, #tanksTable do
		if br.game.UnitAffectingCombat(tanksTable[i].unit) and tanksTable[i].distance < 40 then
			return true
		end
	end
	return false
end

function combat:isTanking(unit)
	return br.game.UnitThreatSituation("player", unit) ~= nil and br.game.UnitThreatSituation("player", unit) >= 2
end

-- The combat events call this: true on entering combat, false on leaving it.
function combat:setInCombat(inCombat)
	if inCombat then
		combatStartedAt = br.game.GetTime()
	else
		combatStartedAt, combatEndedAt = nil, br.game.GetTime()
	end
end
