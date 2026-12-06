local _, br = ...
-- Which units count: valid targets, the enemies list check, targeting and tanks.
---@class br.functions.misc
br.functions.misc = br.functions.misc or {}
local misc = br.functions.misc
local isValidUnitCache = {}

local lastIsValidUnitCleanup = 0

-- True when an enemy other than Unit is in combat (with the player or their group)
local function othersFighting(Unit)
	local pointer = br.game.ObjectPointer(Unit)
	for other, record in pairs(br.engines.enemiesEngine.enemy) do
		if other ~= pointer and br.game.UnitAffectingCombat(record.unit or other) then return true end
	end
	return false
end

-- distance: the unit's distance from the player if the caller has just measured it
-- Other players count as enemies while the player, or they, have one of the unitRules debuffs
local function isAttackablePlayer(Unit)
	if not br.game.UnitIsPlayer(Unit) then return false end
	local rules = br.lists.unitRules
	for _, debuff in ipairs(rules.attackPlayersWhilePlayerHas) do
		if br.functions.aura:UnitDebuffID("player", debuff) then return true end
	end
	for _, debuff in ipairs(rules.attackPlayersWithDebuff) do
		if br.functions.aura:UnitDebuffID(Unit, debuff) then return true end
	end
	return false
end

-- Enemy players: BR fights one only once the fight with them is on: you attacked them yourself (a harmful spell
-- you cast with them targeted, or auto attack you started on them), or the combat log saw them hit you. Targeting
-- one isn't enough (a PvP realm: a player clicked to look at mustn't be pulled), and neither is a group member's
-- fight with them. Kept until combat ends. GUID -> why ("you attacked" / "attacked you").
local engagedPlayers = {}
local ENGAGED_WHY = { ["you attacked"] = true, ["attacked you"] = true }

--- Records that the fight with an enemy player is on: why is "you attacked" or "attacked you".
-- Called by the events below and by the combat log reader (Readers/combatlog.lua).
function misc.notePlayerEngaged(guid, why)
	if guid == nil or not ENGAGED_WHY[why] or not misc:canUseValue(guid) then return end
	engagedPlayers[guid] = engagedPlayers[guid] or why
end

--- Why BR may fight the enemy player Unit ("you attacked" / "attacked you"), or nil.
function misc:playerEngagedWhy(Unit)
	local guid = br.game.UnitGUID(Unit)
	if guid == nil or not misc:canUseValue(guid) then return nil end
	return engagedPlayers[guid]
end

-- An enemy player as the target, by its GUID (nil for anything else)
local function enemyPlayerTarget()
	if not (br.game.UnitIsPlayer("target") and br.game.UnitCanAttack("player", "target")) then return nil end
	if br.game.UnitInParty("target") or br.game.UnitInRaid("target") then return nil end -- a mind-controlled friend
	return br.game.UnitGUID("target")
end

local engagedFrame = br.game.CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_ENTER_COMBAT", "PLAYER_REGEN_ENABLED" }) do
	engagedFrame:RegisterEvent(event)
end
--- Feeds the engaged-player events (the frame above and the cast engine's SENT, below; the tests call it directly).
function misc.engagedPlayerEvent(event, unit, _, _, spellID)
	if event == "PLAYER_REGEN_ENABLED" then
		br.game.wipe(engagedPlayers)
		return
	end
	local now = br.game.GetTime()
	if event == "UNIT_SPELLCAST_SENT" then
		if unit ~= "player" or spellID == nil or not misc:canUseValue(spellID) then return end
		if br.engines.cast:isBotSend(spellID) then return end -- BR's
		if not br.game.C_Spell.IsSpellHarmful(spellID) then return end
		misc.notePlayerEngaged(enemyPlayerTarget(), "you attacked")
	elseif event == "PLAYER_ENTER_COMBAT" then
		-- Auto attack came on: yours unless BR started it on this unit just now
		local guid = enemyPlayerTarget()
		local sentAt, sentGUID = br.functions.unit:lastAttackSent()
		if guid ~= nil and not (sentGUID == guid and now - sentAt <= 1) then misc.notePlayerEngaged(guid, "you attacked") end
	end
end
engagedFrame:SetScript("OnEvent", function(_, event, ...) misc.engagedPlayerEvent(event, ...) end)
br.engines.cast:onPlayerCast({ "UNIT_SPELLCAST_SENT" }, misc.engagedPlayerEvent)

-- Healers in the group: whether someone else heals the player, so a profile can keep its self-heals for a group
-- without one. A member with the Healer role counts. Most groups have no roles (only the group finder sets them),
-- so a member also counts once seen healing someone HEAL_SIGHTINGS times: another member's (or your) health rose
-- by HEAL_RISE of its maximum, the maximum unchanged (not a stamina buff), within HEAL_WINDOW sec of a helpful
-- spell they cast. No combat log needed (there's none under Veil). Kept by GUID for the session.
local HEAL_RISE, HEAL_WINDOW, HEAL_SIGHTINGS, HEALER_RANGE = 0.04, 0.6, 2, 40
local healSightings = {} -- caster GUID -> heals seen
local lastHelpfulGUID, lastHelpfulAt = nil, -math.huge -- the latest helpful spell cast in the group (you included)
local memberHealth = {} -- GUID -> { cur, max } at the last health event

-- the group's unit tokens and "player"; other tokens (target, nameplates) repeat the same units
local BYTE_P, BYTE_R = ("p"):byte(), ("r"):byte()
local function isGroupToken(token)
	if token == "player" then return true end
	if type(token) ~= "string" then return false end
	-- most UNIT_HEALTH events in a fight are nameplates and target/focus: one byte tells them apart
	local first = token:byte(1)
	if first ~= BYTE_P and first ~= BYTE_R then return false end
	return (token:match("^party%d+$") or token:match("^raid%d+$")) ~= nil
end

local healerFrame = br.game.CreateFrame("Frame")
for _, event in ipairs({ "UNIT_SPELLCAST_SUCCEEDED", "UNIT_HEALTH" }) do healerFrame:RegisterEvent(event) end
--- Feeds the healer sightings (the frame above; the tests call it directly).
function misc.groupHealerEvent(event, token, _, spellID)
	if not misc:canUseValue(token) or not isGroupToken(token) then return end
	local guid = br.game.UnitGUID(token)
	if guid == nil or not misc:canUseValue(guid) then return end
	local now = br.game.GetTime()
	if event == "UNIT_SPELLCAST_SUCCEEDED" then
		if spellID == nil or not misc:canUseValue(spellID) then return end
		local C = br.game.C_Spell
		if C.IsSpellHelpful(spellID) and not C.IsSpellHarmful(spellID) then lastHelpfulGUID, lastHelpfulAt = guid, now end
		return
	end
	local cur, max = br.game.UnitHealth(token), br.game.UnitHealthMax(token)
	if not (misc:canUseValue(cur) and misc:canUseValue(max)) or type(cur) ~= "number" or type(max) ~= "number" then return end
	local before = memberHealth[guid]
	if before == nil then memberHealth[guid] = { cur = cur, max = max } return end
	local rose = max > 0 and max == before.max and cur - before.cur >= HEAL_RISE * max
	before.cur, before.max = cur, max
	-- the healer is someone other than the healed unit (bandages, potions and drains heal the caster) and not you
	if rose and lastHelpfulGUID ~= nil and lastHelpfulGUID ~= guid and now - lastHelpfulAt <= HEAL_WINDOW
		and lastHelpfulGUID ~= br.game.UnitGUID("player")
	then
		healSightings[lastHelpfulGUID] = (healSightings[lastHelpfulGUID] or 0) + 1
	end
end
healerFrame:SetScript("OnEvent", function(_, event, ...) misc.groupHealerEvent(event, ...) end)

--- The group member who heals: alive, online, within 40 yd, and either in the Healer role or seen healing
--- others (above). nil when solo, when there's none, or while yours is dead or away. Members whose role is set
--- to tank or damage don't count.
-- local healer = br.functions.misc:groupHealer()
function misc:groupHealer()
	if not br.game.IsInGroup() then return nil end
	local prefix, last = "party", 4
	if br.game.IsInRaid() then prefix, last = "raid", 40 end
	local unitFunctions = br.functions.unit
	for i = 1, last do
		local member = prefix .. i
		if br.game.UnitExists(member) and not br.game.UnitIsUnit(member, "player") and br.game.UnitIsConnected(member)
			and not unitFunctions:GetUnitIsDeadOrGhost(member) and (br.functions.range:getDistance(member) or 99) < HEALER_RANGE
		then
			local role = br.game.UnitGroupRolesAssigned and br.game.UnitGroupRolesAssigned(member)
			if role == "HEALER" then return member end
			local guid = br.game.UnitGUID(member)
			if (role == nil or role == "NONE" or role == "") and guid ~= nil and misc:canUseValue(guid)
				and (healSightings[guid] or 0) >= HEAL_SIGHTINGS
			then
				return member
			end
		end
	end
	return nil
end

-- Whether BR may fight the enemy player Unit, with the reason when it may not. Players of the group (attackable
-- only while mind-controlled) and the unitRules debuff cases aren't asked here.
local function enemyPlayerValidity(Unit)
	if not misc:playerEngagedWhy(Unit) then
		return false, "Player: you haven't attacked them and they haven't attacked you"
	end
	local unitFunctions = br.functions.unit
	if unitFunctions:GetUnitIsDeadOrGhost(Unit) then return false, "Dead or Ghost" end
	if not br.game.UnitCanAttack("player", Unit) then return false, "Cannot Attack" end
	if misc:getOptionCheck("Don't break CCs") and misc:isCCProtected(Unit) then return false, "Is CC'd (Don't break CCs)" end
	return true
end

-- True when Unit belongs in the enemies list; false and the reason (shown by the Target Validation
-- Debug tooltip) when it doesn't. distance: the unit's distance from the player if the caller has
-- just measured it.
-- Plain true / false returns: some checks compare secret values (health on Forever), and their results
-- would make the answer secret too (usable by BR, but hidden wherever it's shown)
function misc:enemyListCheck(Unit, distance)
	if isAttackablePlayer(Unit) then return true end
	local unitFunctions = br.functions.unit
	distance = distance or br.functions.range:getDistance(Unit, "player")
	if not unitFunctions:GetObjectExists(Unit) then return false, "Doesn't exist" end
	if unitFunctions:GetUnitIsDeadOrGhost(Unit) then return false, "Dead or Ghost" end
	if not br.game.UnitCanAttack("player", Unit) then return false, "Cannot Attack" end
	if not (br.game.UnitHealth(Unit) > 0) then return false, "No Health" end
	if not (distance < 50) then return false, "Too Far (50 yd or more)" end
	if unitFunctions:isCritter(Unit) then return false, "Is Critter" end
	if unitFunctions:GetUnitIsFriend(Unit, "player")
		and not (misc:isChecked("Attack MC Targets") and br.game.UnitIsCharmed(Unit))
	then
		return false, "Is Friendly (not charmed, or Attack MC Targets is off)"
	end
	if unitFunctions:GetUnitIsUnit(Unit, "pet") then return false, "Is Your Pet" end
	-- Made by the player, except quest NPCs that turn hostile (like Peak of Serenity monks)
	-- UnitReaction: 1=Hated, 2=Hostile, 3=Unfriendly, 4=Neutral, 5+=Friendly
	if br.game.UnitCreator(Unit) == br.game.ObjectPointer("player") and (br.game.UnitReaction(Unit, "player") or 5) >= 4 then
		return false, "Created/Summoned by You"
	end
	local ownPet = br.lists.unitRules.ownPets[unitFunctions:GetObjectID(Unit)]
	if ownPet ~= nil then return false, "Is " .. ownPet end
	-- Line of sight is checked last (expensive), and only for units 15 yd or more away that aren't
	-- in combat: 15-40 yd always (pre-combat prowl/stealth decisions need it), beyond 40 yd only when
	-- the unit was damaged or targets the player; any other unit beyond 40 yd doesn't count
	if distance >= 15 and not br.game.UnitAffectingCombat(Unit) then
		if distance > 40 then
			local damaged = br.engines.enemiesEngine.damaged
			if not ((damaged and damaged[br.game.ObjectPointer(Unit)] ~= nil) or misc:isTargeting(Unit)) then
				return false, "Over 40 yd, not in combat, not damaged or targeting you"
			end
		end
		if not misc:getLineOfSight("player", Unit) then return false, "No Line of Sight" end
	end
	-- (isHeldBack compares NPC IDs; this used to compare the unit itself with them, so never applied)
	if unitFunctions:isHeldBack(Unit) then return false, "Held back (unit rules)" end
	return true
end

function misc:hasTank()
	if #br.engines.healingEngine.friend == 1 then return false end
	for i = 1, #br.engines.healingEngine.friend do
		local thisUnit = br.engines.healingEngine.friend[i].unit
		if br.game.UnitGroupRolesAssigned(thisUnit) == "TANK"
			and br.functions.range:getDistance(thisUnit) < 40 and br.game.UnitIsPlayer(thisUnit)
		then
			return true
		end
	end
	return false
end

--if isLongTimeCCed("target") then
-- CCs with >=20 seconds
--- True when "Don't break CCs" should keep BR off Unit, which has crowd control or roots on it
--- (br.lists.longCC). Players CC or root a mob to heal, eat or drink, gain distance or a better spot,
--- park an add, or escape, so BR breaks it only when:
---   it's the player's target (anything else was parked by them or the group), and either
---   it fled at low health (unit:isFleeing "flee": stop it before it brings help; not while the
---   player eats or drinks), or
---   no other enemy is fighting, the player isn't moving (still repositioning), and
---   combat:isReadyToFight() (health, mana, not eating or drinking, tanks).
function misc:isCCProtected(Unit)
	if not misc:isLongTimeCCed(Unit) then return false end
	local unitFns = br.functions.unit
	if not unitFns:GetUnitIsUnit(Unit, "target") then return true end
	if unitFns:isFleeing(Unit) == "flee" then
		return unitFns:isEating("player") or unitFns:isDrinking("player")
	end
	return othersFighting(Unit) or misc:isMoving("player") or not br.functions.combat:isReadyToFight()
end

--- The crowd control on Unit from br.lists.longCC: "cc" (takes it out of the fight), "fear" (a fear:
--- out of the fight, but running loose), "root" (holds it in place; damage may break it), or false.
function misc:isLongTimeCCed(Unit)
	if Unit == nil then
		return false
	end
	local longTimeCC = br.lists.longCC
	local feared, rooted = false, false
	for i = 1, 40 do
		local auraInfo = br.game.C_UnitAuras.GetDebuffDataByIndex(Unit, i)
		if not auraInfo then break end
		local kind = longTimeCC[tonumber(auraInfo.spellId)]
		if kind == true then return "cc" end
		if kind == "fear" then feared = true end
		if kind == "root" then rooted = true end
	end
	return feared and "fear" or rooted and "root" or false
end

function misc:isPlayer(Unit)
	if br.functions.unit:GetUnitExists(Unit) ~= true then
		return false
	end
	if br.game.UnitIsPlayer(Unit) == true then
		return true
	elseif br.game.UnitIsPlayer(Unit) ~= true then
		if br.lists.unitRules.provingGrounds[tonumber(string.match(br.game.UnitGUID(Unit), "-(%d+)-%x+$"))] ~= nil then
			return true
		end
	else
		return false
	end
end

function misc:isTargeting(Unit, MatchUnit)
	local thisUnit = br.functions.unit:GetUnit(Unit)
	if thisUnit == nil then
		return false
	end
	local unitTarget = br.game.UnitTarget(thisUnit)
	if unitTarget == nil then
		return false
	end
	-- UnitIsUnit: unlockers hand UnitTarget back as a pointer, GUID or token, which doesn't always
	-- equal ObjectPointer
	return br.game.UnitIsUnit(unitTarget, MatchUnit or "player") and true or false
end

-- Caches an isValidUnit answer by GUID and returns it
local function rememberValid(guid, now, value, reason)
	if guid then isValidUnitCache[guid] = { value = value, reason = reason, time = now } end
	return value, reason
end

-- True when BR may attack Unit; false and the reason (shown by the Target Validation Debug tooltip)
-- when it may not.
function misc:isValidUnit(Unit)
	if Unit == nil then
		return false, "No unit"
	end

	local now = br.game.GetTime()
	local guid = br.game.UnitGUID(Unit)
	-- A unit without a GUID doesn't exist: every check below ends in false for it, and with no GUID the answer
	-- couldn't be cached, so it was worked out in full on every call (2026-11-06 /br cpu all, out of combat with no
	-- target: 88 calls a second at 187 us each, most of them getEnemies asking about the empty "target")
	if guid == nil then return false, "Doesn't exist" end

	-- Enemy players: only once the fight with them is on (enemyPlayerValidity), ahead of the damaged table (a group
	-- member's fight doesn't count) and of the "your target" rule
	if br.game.UnitIsPlayer(Unit) and not isAttackablePlayer(Unit)
		and not (br.game.UnitInParty(Unit) or br.game.UnitInRaid(Unit))
	then
		return enemyPlayerValidity(Unit)
	end

	-- PRIORITY: Units in damaged table bypass most validation checks
	-- These are units actively in combat with our group (attacking or being attacked)
	-- The combatlog cleanup already ensures these units are valid (exists, alive, attackable)
	-- damaged table keys are pointers from GetObjectWithGUID()
	-- damaged table values are unitSetup objects where .unit is also the pointer
	if br.engines.enemiesEngine.damaged then
		local unitPointer = br.game.ObjectPointer(Unit)
		-- Direct pointer lookup - ObjectPointer() should match GetObjectWithGUID() for same unit
		if unitPointer and br.engines.enemiesEngine.damaged[unitPointer] ~= nil then
			return true
		end
	end

	-- Short-circuit cache for the expensive validation path (TTL: 0.05s combat, 0.10s out-of-combat)
	if guid then
		if now - lastIsValidUnitCleanup > 1.0 then
			for k, v in pairs(isValidUnitCache) do
				if now - v.time > 0.5 then isValidUnitCache[k] = nil end
			end
			lastIsValidUnitCleanup = now
		end
		local cached = isValidUnitCache[guid]
		if cached then
			local ttl = br.game.UnitAffectingCombat("player") and 0.05 or 0.10
			if now - cached.time < ttl then return cached.value, cached.reason end
		end
	end

	-- Calculate all conditions once
	local unitPointer = br.game.ObjectPointer(Unit)
	local hostileOnly = misc:isChecked("Hostiles Only")
	local playerTarget = br.functions.unit:GetUnitIsUnit(Unit, "target")
	local reaction = br.functions.unit:GetUnitReaction(Unit, "player") or 10
	local targeting = misc:isTargeting(Unit)
	-- Dummies have special handling:
	-- They should only be treated as "valid" when they are your current target OR
	-- when you have a dummy targeted and this unit is within 8 yards of that targeted dummy.
	-- Otherwise, dummies follow the standard validation path (and generally won't be considered valid without threat/targeting).
	local isDummy = br.functions.unit:isDummy(Unit)
	local dummyEligible = false
	if isDummy then
		if playerTarget then
			dummyEligible = true
		else
			-- Nearby-dummy allowance for cleave testing: allow other dummies near the targeted dummy.
			if br.functions.unit:GetObjectExists("target") and br.functions.unit:isDummy("target") then
				local distToTarget = br.functions.range:getDistance(Unit, "target")
				if distToTarget ~= nil and distToTarget <= 8 then
					dummyEligible = true
				end
			end
		end
	end
	local burnUnit = misc:getOptionCheck("Forced Burn") and br.engines.enemiesEngineFunctions:isBurnTarget(Unit) > 0
	local isCC = misc:getOptionCheck("Don't break CCs") and misc:isCCProtected(Unit) or false
	local mcCheck = (misc:isChecked("Attack MC Targets") and (not br.functions.unit:GetUnitIsFriend(Unit, "player") or (br.game.UnitIsCharmed(Unit) and br.game.UnitCanAttack("player", Unit))))
		or not br.functions.unit:GetUnitIsFriend(Unit, "player")

	-- Early exit for PvP debuffs (special case)
	if playerTarget and isAttackablePlayer(Unit) then
		return rememberValid(guid, now, true)
	end

	-- In the units table, or a burn unit, an eligible dummy, the player's target passing enemyListCheck,
	-- or a unit with threat on the group (targeting tank/party) even if not in the units table yet
	-- (the threat check is the costly one: it's only asked where the cheaper conditions haven't decided)
	local listReason
	local passedEnemyCheck = br.engines.enemiesEngine.units[Unit] ~= nil or burnUnit or dummyEligible
	if not passedEnemyCheck and playerTarget then
		passedEnemyCheck, listReason = misc:enemyListCheck(Unit)
	end
	if not passedEnemyCheck then passedEnemyCheck = br.functions.combat:hasThreat(Unit) end
	if not passedEnemyCheck then
		return rememberValid(guid, now, false, listReason or "Not in the enemies list (not your target, burn unit, dummy or threat)")
	end
	if not mcCheck then
		return rememberValid(guid, now, false, "Is Friendly (not charmed, or Attack MC Targets is off)")
	end
	if isCC then return rememberValid(guid, now, false, "Is CC'd (Don't break CCs)") end

	-- Fast path for special units (dummy/burn) - skip the remaining checks
	if dummyEligible or burnUnit then return rememberValid(guid, now, true) end

	-- A tapped unit counts only once the group has damaged it, and then skips the safety and reaction checks
	local isTapped = br.game.UnitIsTapDenied(Unit)
	if not (isTapped and br.engines.enemiesEngine.damaged[unitPointer] ~= nil) then
		if isTapped then return rememberValid(guid, now, false, "Tap Denied (you haven't damaged it)") end
		if not br.engines.enemiesEngineFunctions:isSafeToAttack(Unit) then
			return rememberValid(guid, now, false, "Not Safe to Attack (CC candidate or a unit not to touch)")
		end
		-- Delay Neutral Targets: a neutral unit you target that isn't fighting you or your group counts only
		-- once it has been your target that long, so a click on one by accident can be clicked off first
		if reaction == 4 and playerTarget and not targeting and misc:isChecked("Delay Neutral Targets")
			and br.functions.unit:getTargetHeldTime() < misc:getValue("Delay Neutral Targets")
		then
			return rememberValid(guid, now, false, "Neutral, not your target long enough yet (Delay Neutral Targets)")
		end
		if not ((hostileOnly and reaction < 4) or (not hostileOnly and reaction < 5) or playerTarget or targeting) then
			return rememberValid(guid, now, false, hostileOnly and "Not hostile (Hostiles Only)" or "Friendly reaction")
		end
	end

	-- Valid if any threat condition is met:
	-- Player target, unit targeting us, proving grounds, or has group threat.
	-- Your target is your intent to attack it, except in a dungeon or raid with a group: there the group pulls,
	-- so it also needs group threat, unless you're the tank (2026-12-06, the user: the game selected an idle
	-- Holdout Medic after a kill in Gnomeregan and Faerie Fire pulled it)
	local instance = playerTarget and misc:getInstanceType()
	local targetCounts = playerTarget and not ((instance == "party" or instance == "raid")
		and br.functions.unit:isInGroup() and not br.functions.combat:isPlayerTank())
	if targetCounts or targeting or misc:isInProvingGround() or br.functions.combat:hasThreat(Unit) then
		return rememberValid(guid, now, true)
	end
	if playerTarget then
		return rememberValid(guid, now, false, "Your target, but in a group dungeon it needs group threat (not the tank)")
	end
	return rememberValid(guid, now, false, "No threat (not your target, not targeting you, no group threat)")
end

-- Stores an enemies list on the player as enemies.yards<range><tags> (used by the Enemies API).
-- Tags: t/f/p/m... for the center unit, nc for no-combat check, f for facing, r/c for rect/cone.
-- Returns the stored list.
function misc:setEnemiesVariable(unit, range, checkNoCombat, facing, type, table, count)
	if unit == nil then unit = "player" end
	if range == nil then range = 5 end
	if checkNoCombat == nil then checkNoCombat = false end
	if facing == nil then facing = false end
	if type == nil then type = "" end
	if table == nil then table = {} end
	if count == nil then count = #table end
	-- Build enemies.yards variable
	local insertTable = "yards" ..
		range ..
		type -- Ex: enemies.yards8 (returns all enemies around player in 8yrds), Adds Table Type (r for Rect, c for Cone, blank for Normal)
	if unit ~= "player" then
		-- letter tag on end based on type of unit passed, if target or enemy unit then "t" otherwise first letter of what is passed in: f - "focus", p - "pet", m - "mouseover", etc
		if br.engines.enemiesEngine.units[unit] ~= nil then
			insertTable = insertTable .. "t" -- Ex: enemies.yards8t (returns all enemies around target in 8yrds)
		else
			insertTable = insertTable ..
				unit:sub(1, 1) -- Ex: enemies.yards8f (returns all enemies around "focus" in 8yrds)
		end
	end
	if checkNoCombat then insertTable = insertTable .. "nc" end -- Ex: enemies.yards8tnc (returns all units around target in 8yrds)
	if facing then insertTable = insertTable .. "f" end         -- Ex: enemies.yards8tncf (returns all units the target is facing in 8yrds)
	-- The enemies engine keeps this tick's lists; the profile's enemies table reads them (enemies.yards8, ...)
	local lists = br.engines.enemiesEngine.lists
	if lists[insertTable] == nil then lists[insertTable] = {} else br.game.wipe(lists[insertTable]) end
	if count > 0 then br.functions.custom:insertTableIntoTable(lists[insertTable], table) end
	return lists[insertTable]
end
