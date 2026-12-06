local _, br = ...
---@class br.functions.unit
br.functions.unit = br.functions.unit or {}
local unit = br.functions.unit
-- When each mob (GUID) gave the flee emote, and how long a flee counts for (TrinityCore's default
-- flee delay is 7 s; a fleeing mob runs until it finds help or the timer ends)
local fleeEmoteAt = {}
local FLEE_TIME = 10

-- Creature types, by the ID UnitCreatureType returns as its second value. Clients that return only the
-- (localized) name are matched by these names instead.
local creatureTypes = {
	beast        = { id = 1,  names = { "Beast", "Wildtier", "Bestia", "Bête", "Fera", "Животное", "야수", "野兽", "野獸" } },
	dragonkin    = { id = 2,  names = { "Dragonkin" } },
	demon        = { id = 3,  names = { "Demon", "Dämon", "Demonio", "Démon", "Demone", "Demônio", "Демон", "악마", "恶魔", "惡魔" } },
	elemental    = { id = 4,  names = { "Elemental", "Elementar", "Élémentaire", "Elementare", "Элементаль", "정령", "元素生物" } },
	undead       = { id = 6,  names = { "Undead", "Untoter", "Mort-vivant", "언데드", "No-muerto", "Morto-vivo", "Non Morto", "Нежить", "亡灵", "不死族" } },
	humanoid     = { id = 7,  names = { "Humanoid", "Humanoide", "Humanoïde", "Umanoide", "Гуманоид", "인간형", "人型生物" } },
	critter      = { id = 8,  names = { "Critter", "Kleintier", "Alma", "Bestiole", "Animale", "Bicho", "Существо", "동물", "小动物", "小動物" } },
	totem        = { id = 11, names = { "Totem", "Tótem", "Totém", "Тотем", "토템", "图腾", "圖騰" } },
	nonCombatPet = { id = 12, names = { "Non-combat Pet" } },
	wildPet      = { id = 14, names = { "Wild Pet", "Ungezähmtes Tier", "Mascotte sauvage" } },
	aberration   = { id = 15, names = { "Aberration" } },
}

local creatureTypeByName = {}

for _, creatureType in pairs(creatureTypes) do
	for _, name in ipairs(creatureType.names) do creatureTypeByName[name] = creatureType.id end
end

local noManaClasses = { WARRIOR = true, ROGUE = true, DEATHKNIGHT = true, DEMONHUNTER = true }

local lossOfControlTypes = {
	fearCharm = { FEAR = true, FEAR_MECHANIC = true, CHARM = true, POSSESS = true, CONFUSE = true },
	anyCC = { STUN = true, STUN_MECHANIC = true, FEAR = true, FEAR_MECHANIC = true, CHARM = true, POSSESS = true, CONFUSE = true },
	rooted = { ROOT = true },
}

-- When BR last cancelled the player's shapeshift form. The form's buff only goes once the server
-- replies, so for a round trip the form still looks active and a rotation would cancel it again.
-- Whether the player is auto-attacking, from the game's PLAYER_ENTER_COMBAT / PLAYER_LEAVE_COMBAT
-- (Readers/common.lua). IsCurrentSpell on the Attack spell reads false while an on-next-swing
-- attack (Maul, Heroic Strike) is queued, so it can't answer this on its own.
local autoAttacking = false

-- When BR last started auto attack, and on whom. PLAYER_ENTER_COMBAT comes a round trip later, so
-- until then auto attack counts as on its way and isn't started again (2026-10-26: four
-- StartAttacks in 0.3 s at 88 ms latency). Sent while the player casts, the swing waits for the
-- cast's end, and so does the game's answer: the wait counts from there (2026-10-26 21:30: every
-- start sent behind a Lightning Bolt went out twice, 0.3 s apart).
local attackSentAt, attackSentGUID, attackSentUnit = -math.huge, nil, nil

-- When the player's target last changed (PLAYER_TARGET_CHANGED, Readers/common.lua)
local targetChangedAt = 0

-- Kept apart from the cast throttles (castTimers / intent locks): a cancel isn't a cast, and locking
-- the form's spell would also block casting that form and be cleared by unrelated cast errors.
local formCancelSentAt = -math.huge

-- Drink and food buffs by name, in every client language (unit:isDrinking, unit:isEating)
local drinkingBuffNames = {
	["Drinking"]           = true, -- enUS
	["Drink"]              = true, -- enUS (drink buff)
	["Trinken"]            = true, -- deDE
	["Getränk"]            = true, -- deDE (drink buff)
	["Boire"]              = true, -- frFR
	["Boisson"]            = true, -- frFR (drink buff)
	["Bebiendo"]           = true, -- esES / esMX
	["Bebida"]             = true, -- esES / esMX / ptBR (drink buff)
	["Bebendo"]            = true, -- ptBR
	["Bevendo"]            = true, -- itIT
	["Bevanda"]            = true, -- itIT (drink buff)
	["Употребление напитка"] = true, -- ruRU
	["Напиток"]             = true, -- ruRU (drink buff)
	["음료 마시는 중"]        = true, -- koKR
	["음료"]                = true, -- koKR (drink buff)
	["喝水中"]              = true, -- zhCN / zhTW
	["饮料"]               = true, -- zhCN (drink buff)
	["飲料"]               = true, -- zhTW (drink buff)
}
local eatingBuffNames = {
	["Eating"]             = true, -- enUS
	["Food"]               = true, -- enUS (food buff)
	["Essen"]              = true, -- deDE
	["Speise"]             = true, -- deDE (food buff)
	["Nahrung"]            = true, -- deDE (alt)
	["Manger"]             = true, -- frFR
	["Nourriture"]         = true, -- frFR (food buff)
	["Comiendo"]           = true, -- esES / esMX
	["Comida"]             = true, -- esES / esMX / ptBR (food buff)
	["Comendo"]            = true, -- ptBR
	["Alimento"]           = true, -- ptBR (food buff)
	["Mangiando"]          = true, -- itIT
	["Cibo"]               = true, -- itIT (food buff)
	["Поглощение пищи"]    = true, -- ruRU
	["Еда"]                = true, -- ruRU (food buff)
	["Пища"]               = true, -- ruRU (alt)
	["음식 먹는 중"]         = true, -- koKR
	["음식"]                = true, -- koKR (food buff)
	["进食中"]              = true, -- zhCN
	["食物"]               = true, -- zhCN / zhTW (food buff)
	["進食中"]              = true, -- zhTW
}

-- True when the unit has a buff whose name is in names
local function hasBuffNamed(Unit, names)
	for i = 1, 40 do
		local auraInfo = br.game.C_UnitAuras.GetBuffDataByIndex(Unit, i)
		if not auraInfo then return false end
		if names[auraInfo.name] then return true end
	end
	return false
end

-- The player's eating and drinking, from one scan of their buffs, made again only when their auras change
-- (UNIT_AURA, a loading screen) or the last scan is FED_MAX_AGE old (in case an event is ever missed: a stale
-- "eating" would keep BR paused). The pause check asks both every tick; two scans through the unlocker each time
-- cost 167 + 120 us (2026-11-06 /br cpu all, Forever on Veil).
local FED_MAX_AGE = 2
local playerFed = { stale = true, at = 0, eating = false, drinking = false }
local function playerFedState()
	local now = br.game.GetTime()
	if playerFed.stale or now - playerFed.at > FED_MAX_AGE then
		local eating, drinking = false, false
		for i = 1, 40 do
			local auraInfo = br.game.C_UnitAuras.GetBuffDataByIndex("player", i)
			if not auraInfo then break end
			local name = auraInfo.name
			if eatingBuffNames[name] then eating = true end
			if drinkingBuffNames[name] then drinking = true end
		end
		playerFed.eating, playerFed.drinking, playerFed.stale, playerFed.at = eating, drinking, false, now
	end
	return playerFed
end
local fedWatch = br.game.CreateFrame and br.game.CreateFrame("Frame")
if fedWatch then
	fedWatch:RegisterEvent("UNIT_AURA")
	fedWatch:RegisterEvent("PLAYER_ENTERING_WORLD")
	fedWatch:SetScript("OnEvent", function(_, event, unitID)
		if event ~= "UNIT_AURA" or unitID == "player" then playerFed.stale = true end
	end)
end

-- True if any enemy (in combat or not) within radius yards would aggro on the player. accept(unit), when
-- given, picks which enemies count; it is asked about every enemy in radius, before the aggro check.
-- Without accept, the answer is kept for the frame (Druid-Forever asks up to 4 times a tick out of combat: Travel,
-- Aquatic and Cat Form rules; each walks every enemy in 40 yd, with a line-of-sight trace).
-- if br.functions.unit:anyInAggroRange(5) then
local aggroFrame, aggroAnswers = nil, {}
function unit:anyInAggroRange(offset, radius, hostileOnly, accept)
	local key
	if accept == nil then
		local now = br.game.GetTime()
		if now ~= aggroFrame then aggroFrame, aggroAnswers = now, {} end
		key = tostring(offset or 0) .. ":" .. tostring(radius or 40) .. ":" .. tostring(hostileOnly == true)
		local known = aggroAnswers[key]
		if known ~= nil then return known end
	end
	local found = false
	local nearby = br.engines.enemiesEngineFunctions:getEnemies("player", radius or 40, true)
	for i = 1, #nearby do
		if (accept == nil or accept(nearby[i])) and unit:isInAggroRange(nearby[i], offset, hostileOnly) then
			found = true
			break
		end
	end
	if key then aggroAnswers[key] = found end
	return found
end

--- Cancels the player's shapeshift form, unless the player isn't in one or a cancel is already on
-- its way, or the player's own cast holds BR (misc:ownCastHold: leaving a form interrupts a Hearthstone
-- the same as a send would). Returns true when a cancel was sent now.
function unit:cancelShapeshiftForm()
	if (br.game.GetShapeshiftForm() or 0) == 0 or unit:isFormCancelPending() then return false end
	if not br.engines.cast.allowWhileCasting and br.functions.misc:ownCastHold() ~= nil then return false end
	br.game.CancelShapeshiftForm()
	formCancelSentAt = br.game.GetTime()
	return true
end

-- Clears the player's target
function unit:clearTarget()
	return br.game.ClearTarget()
end

-- Aggro radius of a unit against the player, centre to centre: AGGRO_BASE yards, 1 more per level it is above
-- you and 1 less per level below, at most AGGRO_LEVEL_CAP levels' worth of growth, never under 5. The server
-- rule as Classic emulators have it (vmangos Creature::GetAttackDistance, 2026-11-08): each mob has its own
-- base (18 for most by 1.12, 20 earlier); Logs/Aggro.log records the distances Forever's mobs really aggro at.
-- if br.functions.unit:getAggroRange("target") > 15 then
local AGGRO_BASE, AGGRO_LEVEL_CAP, AGGRO_MIN, AGGRO_HEIGHT = 18, 25, 5, 8
function unit:getAggroRange(thisUnit)
	if thisUnit == nil then thisUnit = "target" end
	local thisLevel = br.game.UnitLevel(thisUnit) or 0
	local playerLevel = br.game.UnitLevel("player") or 0
	-- UnitLevel returns -1 for skull-level units; treat them as far above the player
	if thisLevel < 0 then thisLevel = playerLevel + 10 end
	return math.max(AGGRO_BASE + math.min(thisLevel - playerLevel, AGGRO_LEVEL_CAP), AGGRO_MIN)
end

-- The unit's attack power, buffs and debuffs included
function unit:getAttackPower(Unit)
	local base, posBuff, negBuff = br.game.UnitAttackPower(Unit)
	return base + posBuff + negBuff
end

-- Picks the unit to buff from a "cast on" option value (see getCastOnUnit): you first, then the choice's
-- unit or group members, each one you can help (canHelp), within range yards and in sight, that
-- needsBuff(unit) wants. Falls back to the player when none does, so callers still check the buff on it.
-- local thisUnit = br.functions.unit:getBuffUnit(2, function(u) return true end, 30)
function unit:getBuffUnit(choice, needsBuff, range)
	range = range or 40
	local function reaches(thisUnit)
		return unit:GetUnitIsUnit(thisUnit, "player")
			or ((br.functions.range:getDistance("player", thisUnit) or 99) < range and br.functions.misc:canSee(thisUnit))
	end
	return unit:getCastOnUnit(choice, needsBuff, reaches) or "player"
end

-- The unit a "cast on" choice adds after you (br.ui.dropOptions.CastOn: 1 You, 2 You + Target, 3 You + Mouseover,
-- 4 You + Focus, 5 You + Group). The order is the old Player/Target/Mouseover/Focus/Group one, so saved settings keep
-- their meaning.
local castOnTokens = { [2] = "target", [3] = "mouseover", [4] = "focus" }
local CAST_ON_GROUP = 5

-- The first unit a "cast on" choice allows for a helpful spell: you first, then the choice's unit, or for the group
-- its members in the healing engine's order (lowest health first; members whose role is in opts.roles before the
-- rest, in that order). Each must pass canHelp, needs(unit) (does it want the spell) and able(unit) (can it take
-- the spell now: cast.able.<spell>, which judges range and sight), and never a PvP-flagged player while you aren't
-- flagged (helpFlagsPvP). A unit that fails is passed over for the next,
-- so one dead or out-of-sight member doesn't hold up the rest. nil when none qualifies.
-- opts (optional): self = false leaves you out, others = false keeps it to you (say, a key option not held),
-- roles = { "TANK", ... }, dead = true picks dead players to resurrect instead of living ones (canRes).
-- local thisUnit = br.functions.unit:getCastOnUnit(5, needsThorns, canThorns, { roles = { "TANK" } })
function unit:getCastOnUnit(choice, needs, able, opts)
	local canCast = (opts ~= nil and opts.dead) and unit.canRes or unit.canHelp
	local function fits(thisUnit)
		return canCast(unit, thisUnit) and not unit:helpFlagsPvP(thisUnit)
			and (needs == nil or needs(thisUnit)) and (able == nil or able(thisUnit))
	end
	if (opts == nil or opts.self ~= false) and fits("player") then return "player" end
	if opts ~= nil and opts.others == false then return nil end
	local token = castOnTokens[choice]
	if token ~= nil then
		if not unit:GetUnitIsUnit(token, "player") and fits(token) then return token end
		return nil
	end
	if choice ~= CAST_ON_GROUP then return nil end
	local friends = br.engines.healingEngine and br.engines.healingEngine.friend or {}
	local roles = opts ~= nil and opts.roles or {}
	-- each role's pass in order, then a last pass (pass #roles + 1, role nil) for members with none of them
	local rank = {}
	for r = 1, #roles do rank[roles[r]] = rank[roles[r]] or r end
	for pass = 1, #roles + 1 do
		for i = 1, #friends do
			local thisUnit = friends[i].unit
			if thisUnit ~= nil and not unit:GetUnitIsUnit(thisUnit, "player")
				and (rank[unit:getRole(thisUnit)] or #roles + 1) == pass and fits(thisUnit)
			then
				return thisUnit
			end
		end
	end
	return nil
end

-- A unit BR may put a helpful spell on: you while alive, or a friendly player there, alive, online, one you can
-- assist (never an enemy player) and not under another's control. NPCs and pets don't count. Range and line of
-- sight are the spell's to judge (cast.able).
-- if br.functions.unit:canHelp("target") then
function unit:canHelp(thisUnit)
	if thisUnit == nil or not unit:GetUnitExists(thisUnit) or unit:GetUnitIsDeadOrGhost(thisUnit) then return false end
	if unit:GetUnitIsUnit(thisUnit, "player") then return true end
	return unit:isPlayer(thisUnit) and br.game.UnitCanAssist("player", thisUnit) and br.game.UnitIsConnected(thisUnit)
		and not br.game.UnitIsCharmed(thisUnit) and true or false
end

-- A dead player BR may resurrect: not you, a friendly player (never an enemy one), online. Range and line of sight
-- are the spell's to judge (cast.able). (UnitIsFriend rather than UnitCanAssist: the friendship is by faction, so
-- death can't change it.)
-- if br.functions.unit:canRes("party1") then
function unit:canRes(thisUnit)
	if thisUnit == nil or not unit:GetUnitExists(thisUnit) or not unit:GetUnitIsDeadOrGhost(thisUnit) then return false end
	if unit:GetUnitIsUnit(thisUnit, "player") then return false end
	return unit:isPlayer(thisUnit) and unit:GetUnitIsFriend("player", thisUnit) and br.game.UnitIsConnected(thisUnit)
		and true or false
end

-- The unit's class token ("DRUID", "DEATHKNIGHT", ...)
function unit:getClass(Unit)
	return select(2, br.game.UnitClass(Unit))
end

-- False for critters, totems and pets (battle pets included); true for everything else.
-- if br.functions.unit:getCreatureType(Unit) == true then
function unit:getCreatureType(Unit)
	local id = unit:getCreatureTypeID(Unit)
	if id == creatureTypes.critter.id or id == creatureTypes.totem.id or id == creatureTypes.nonCombatPet.id
		or id == creatureTypes.wildPet.id
	then
		return false
	end
	return not br.game.UnitIsBattlePet(Unit) and not br.game.UnitIsWildBattlePet(Unit)
end

-- The unit's creature type ID, or nil when it has none the game reports.
-- if br.functions.unit:getCreatureTypeID("target") == 1 then
function unit:getCreatureTypeID(Unit)
	local name, id = br.game.UnitCreatureType(Unit)
	if id ~= nil then return id end
	return name and creatureTypeByName[name]
end

-- A dead player in the group within range, for a resurrection; nil when there's none. Give roles
-- ("TANK", "HEALER", "DAMAGER") to only pick those; without any, anyone.
-- local thisUnit = br.functions.unit:getDeadGroupMember(30, "TANK", "HEALER")
function unit:getDeadGroupMember(range, ...)
	local roles = select("#", ...) > 0 and { ... } or nil
	local friends = br.engines.healingEngine.friend
	for i = 1, #friends do
		local friend = friends[i]
		local thisUnit = friend.unit
		if br.game.UnitIsPlayer(thisUnit) and br.game.UnitIsDeadOrGhost(thisUnit)
			and (br.functions.range:getDistance("player", thisUnit) or 99) < range
		then
			if roles == nil then return thisUnit end
			for j = 1, #roles do
				if friend.role == roles[j] then return thisUnit end
			end
		end
	end
	return nil
end

-- if br.functions.unit:getFacing("target","player") == false then
function unit:getFacing(Unit1, Unit2, Degrees)
	if Degrees == nil then Degrees = 90 end
	if Unit2 == nil then Unit2 = "player" end
	-- A unit faces itself: the angle between two identical positions means nothing, and it refused self-cast
	-- spells with no range (War Stomp "NOT_FACING, unit player, 157° off", Fights 2026-11-05).
	if Unit1 == Unit2 or br.game.UnitIsUnit(Unit1, Unit2) then return true end

	-- We can only do accurate facing math when the unlocker APIs are available.
	if not br.unlocked then
		return nil
	end
	if not (br.functions.unit:GetObjectExists(Unit1) and br.functions.unit:GetUnitIsVisible(Unit1)
			and br.functions.unit:GetObjectExists(Unit2) and br.functions.unit:GetUnitIsVisible(Unit2)) then
		return nil
	end

	-- Degrees is a HALF-angle (90 == the front 180 degrees); the facing is the server's (getServerFacing)
	local angle = br.functions.unit:getFacingAngle(Unit1, Unit2)
	if angle == nil then return nil end
	return angle < Degrees
end

function unit:getHealth(Unit)
	return br.game.UnitHealth(Unit)
end

-- Levels below the player at which a mob counts as a short fight while its time to die is unknown
local SHORT_FIGHT_LEVELS = 4

--- Seconds the fight against thisUnit should last: its time to die when BR has measured it, else a guess
--- (a mob 4+ levels below you: 0, a short fight; any other: 999, a long one). For a commitment a guess is
--- good enough for (a totem); for one that needs the time (damage over time), unit:livesFor.
function unit:getFightLength(thisUnit)
	local ttd = br.engines.ttdTable:getTTD(thisUnit)
	if ttd < 999 then return ttd end
	local level, mine = unit:getLevel(thisUnit), unit:getLevel("player")
	if type(level) == "number" and level > 0 and type(mine) == "number" and level <= mine - SHORT_FIGHT_LEVELS then return 0 end
	return 999
end

function unit:getHealthMax(Unit)
	return br.game.UnitHealthMax(Unit)
end

--- The unit's health once BR's heals on their way to it land (cast:getHealsOnTheirWay), at most its maximum.
--- What to decide another heal or a potion on: health alone still misses a heal that's about to land.
-- local after = br.functions.unit:getHealthAfterHeals("player")
function unit:getHealthAfterHeals(Unit)
	local health, maxHealth = self:getHealth(Unit), self:getHealthMax(Unit)
	if type(health) ~= "number" or type(maxHealth) ~= "number" then return health end
	return math.min(maxHealth, health + br.engines.cast:getHealsOnTheirWay(Unit))
end

--- unit:getHealthAfterHeals as a percent of the unit's maximum health (0 when it has none)
-- if br.functions.unit:getHPAfterHeals("player") < 40 then
function unit:getHPAfterHeals(Unit)
	local maxHealth = self:getHealthMax(Unit)
	if type(maxHealth) ~= "number" or maxHealth <= 0 then return 0 end
	return 100 * (self:getHealthAfterHeals(Unit) or 0) / maxHealth
end

function unit:getLevel(Unit)
	return br.game.UnitLevel(Unit)
end

function unit:getName(Unit)
	return br.game.UnitName(Unit)
end

-- The unit (object) with this GUID, nil when there is none
function unit:getObjectFromGUID(guid)
	return br.game.GetObjectWithGUID(guid)
end

-- The unit's race token ("NightElf", "Orc", ...)
function unit:getRace(Unit)
	return select(2, br.game.UnitRace(Unit))
end

-- The role assigned in the group ("TANK", "HEALER", "DAMAGER", "NONE")
function unit:getRole(Unit)
	return br.game.UnitGroupRolesAssigned(Unit)
end

--- Which way Unit faces as the server has it, in radians, and whether that came from its target.
-- The server turns a unit to face the unit it attacks or casts at without telling the client
-- (CMaNGOS Unit::SelectHostileTarget -> SetInFront), so the client's facing for it can be far off
-- (2026-10-19: read 125 degrees away while the server refused Shred as "not behind"). For any unit
-- but the player that has a target, that's the direction to its target. A stun or fear clears its
-- target and sends the real facing (Unit::SetStunned), so without a target the client's is right.
function unit:getServerFacing(Unit)
	if Unit ~= "player" and br.game.UnitTarget and not br.functions.unit:GetUnitIsUnit(Unit, "player") then
		local victim = br.game.UnitTarget(Unit)
		if victim ~= nil and not br.game.UnitIsUnit(victim, Unit) then
			if br.game.UnitIsUnit(victim, "player") then victim = "player" end
			local x1, y1 = br.functions.unit:GetObjectPosition(Unit)
			local x2, y2 = br.functions.unit:GetObjectPosition(victim)
			if x1 and y1 and x2 and y2 and (x1 ~= x2 or y1 ~= y2) then
				return math.atan2(y2 - y1, x2 - x1) % (math.pi * 2), true
			end
		end
	end
	return br.functions.unit:GetObjectFacing(Unit), false
end

--- How far Unit2 is off Unit1's facing (as the server has it, see getServerFacing; with asClient, the
-- facing the client reports), in degrees (0 = straight ahead, 180 = right behind), and the distance
-- between their centres (the angle means little when the centres nearly meet). nil when the positions
-- or the facing can't be read.
function unit:getFacingAngle(Unit1, Unit2, asClient)
	local facing
	if asClient then facing = br.functions.unit:GetObjectFacing(Unit1) else facing = br.functions.unit:getServerFacing(Unit1) end
	local x1, y1 = br.functions.unit:GetObjectPosition(Unit1)
	local x2, y2 = br.functions.unit:GetObjectPosition(Unit2)
	if facing == nil or x1 == nil or y1 == nil or x2 == nil or y2 == nil then
		return nil
	end
	local angleTo = math.atan2(y2 - y1, x2 - x1) % (math.pi * 2)
	local diff = math.abs(facing - angleTo)
	if diff > math.pi then
		diff = (math.pi * 2) - diff
	end
	return math.deg(diff), math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
end

--- The spell ID of the player's current shapeshift form, or nil when not in one.
function unit:getFormSpellID()
	if not br.game.GetShapeshiftForm or not br.game.GetShapeshiftFormInfo then return nil end
	local formIndex = br.game.GetShapeshiftForm() or 0
	if formIndex == 0 then return nil end
	local _, _, _, formSpellID = br.game.GetShapeshiftFormInfo(formIndex)
	return formSpellID
end

function unit:getGUID(thisUnit)
	local nShortHand, targetGUID = "", ""
	if br.functions.unit:GetObjectExists(thisUnit) then
		local guid = br.game.UnitGUID(thisUnit)
		if guid ~= nil then
			if br.game.UnitIsPlayer(thisUnit) then
				targetGUID = guid
				nShortHand = string.sub(guid, -5)
			else
				targetGUID = string.match(guid, "-(%d+)-%x+$")
				nShortHand = string.sub(guid, -5)
			end
		end
	end
	return targetGUID, nShortHand
end

-- Health in percent; a friend's counts your heals on their way with Incoming Heals. Not the healing engine's
-- friend[i].hp: that is its sort order (tank priority, absorbs, 250 for "don't heal"), so a bear tanking solo
-- at 64% read 59 and a member not to be healed 250% (2026-11-16 audit).
-- if br.functions.unit:getHP("player") then
function unit:getHP(Unit)
	if br.functions.unit:GetObjectExists(Unit) then
		if br.game.UnitIsEnemy("player", Unit) then
			return 100 * (br.game.UnitHealth(Unit) / br.game.UnitHealthMax(Unit))
		else
			if not br.functions.unit:GetUnitIsDeadOrGhost(Unit) and br.functions.unit:GetUnitIsVisible(Unit) then
				if br.functions.misc:getOptionCheck("Incoming Heals") == true and br.game.UnitGetIncomingHeals(Unit, "player") ~= nil then
					return 100 * (br.game.UnitHealth(Unit) + br.game.UnitGetIncomingHeals(Unit, "player")) /
					br.game.UnitHealthMax(Unit)
				else
					return 100 * br.game.UnitHealth(Unit) / br.game.UnitHealthMax(Unit)
				end
			end
		end
	end
	return 0
end

-- The member the healing engine ranks lowest (its sort order, friend[i].hp) within range yards; you without one
function unit:getLowestUnit(range)
	local lowestUnit = "player"
	local lowestHP = math.huge
	if range == nil then range = 40 end
	if br ~= nil and br.engines.healingEngine.friend ~= nil then
		for i = 1, #br.engines.healingEngine.friend do
			local member = br.engines.healingEngine.friend[i]
			local thisUnit = member.unit
			local thisDist = br.functions.range:getDistance(thisUnit)
			local thisHp = member.hp or 0
			if thisDist < range and thisHp < lowestHP and thisHp > 0 then
				lowestUnit = thisUnit
				lowestHP = thisHp
			end
		end
	end
	return lowestUnit
end

function unit:GetObjectExists(Unit)
	if Unit == nil then return false end
	return br.functions.unit:GetUnitIsVisible(Unit)
end

function unit:GetObjectFacing(Unit)
	if br.unlocked and br.functions.unit:GetObjectExists(Unit) then
		return br.game.ObjectFacing(Unit)
	else
		return 0
	end
end

-- function GetObjectCountBR()
-- 	if EWT then
--     	return GetObjectCountBR()
--     else
--     	return 0
--     end
-- end
function unit:GetObjectID(Unit)
	if br.unlocked and br.functions.unit:GetObjectExists(Unit) then
		-- units the enemies engine tracks already have their NPC ID on record
		local record = br.engines.enemiesEngine and br.engines.enemiesEngine.records and br.engines.enemiesEngine.records[Unit]
		if record and record.id then return record.id end
		return br.game.ObjectID(Unit)
	else
		return 0
	end
end

function unit:GetObjectPosition(Unit)
	local x, y, z = 0, 0, 0
	if br.unlocked then --EWT then
		if Unit == nil then return br.game.ObjectPosition("player") end
		if br.functions.unit:GetObjectExists(Unit) then
			x, y, z = br.game.ObjectPosition(Unit)
		end
	end
	return x, y, z
end

-- The player's highest primary stat: "Strength", "Agility" or "Intellect".
-- Stats are secret in combat on some clients, so call this out of combat (e.g. when building options).
-- local stat = br.functions.unit:getPrimaryStat()
function unit:getPrimaryStat()
	local stats = {
		Strength = select(2, br.game.UnitStat("player", 1)),
		Agility = select(2, br.game.UnitStat("player", 2)),
		Intellect = select(2, br.game.UnitStat("player", 4)),
	}
	local highestStat, highestValue = "", 0
	for statName, statValue in pairs(stats) do
		if statValue > highestValue then
			highestValue = statValue
			highestStat = statName
		end
	end
	return highestStat
end

function unit:getSpellUnit(spellCast, aoe, minRange, maxRange, spellType)
	local spellName = br.functions.spell:getName(spellCast)
	if aoe == nil then aoe = false end
	local hasRange = br.game.C_Spell.SpellHasRange(spellName) and true or false
	local facing = not aoe
	local thisUnit = maxRange > 0 and br.engines.enemiesEngineFunctions:dynamicTarget(maxRange, facing) or nil
	local distance = thisUnit and br.functions.range:getDistance(thisUnit) or 0
	if not distance then return "None" end

	if (distance >= minRange and distance < maxRange) or (minRange > maxRange) then
		if spellType == "Helpful" then return "player" end
		if hasRange then return thisUnit else return "player" end
	end
	return "None"
end

-- Seconds since the player's last swing landed, or since auto attack started its timer; nil before
-- either. hand: "mh" (melee, the default), "oh" (off hand) or "ranged" (Auto Shot)
function unit:getSinceSwing(hand)
	local swing = br.readers.combatLog.swing[hand or "mh"]
	if swing == nil or swing.next == 0 then return nil end
	return br.game.GetTime() - swing.last
end

-- The player's swing timer: seconds until the next swing (nil before the first), the weapon speed and
-- when the last swing landed. hand: "mh" (melee, the default), "oh" (off hand) or "ranged" (Auto Shot)
function unit:getSwing(hand)
	local swing = br.readers.combatLog.swing[hand or "mh"]
	local speed = swing and swing.speed or 0
	-- before a swing has been seen, the weapon's speed from the game (a profile weighing a cast against the
	-- swings it costs needs it from the first second of a fight)
	if speed == 0 and hand ~= "ranged" then
		local mainSpeed, offSpeed = br.game.UnitAttackSpeed("player")
		speed = (hand == "oh" and offSpeed or mainSpeed) or 0
	end
	if swing == nil or swing.next == 0 then return nil, speed, 0 end
	return math.max(0, swing.next - br.game.GetTime()), speed, swing.last
end

-- Seconds the player has kept their current target (since the last target change)
function unit:getTargetHeldTime()
	return br.game.GetTime() - targetChangedAt
end

-- The unit's target (as the unlocker gives it)
function unit:getTarget(Unit)
	return br.game.UnitTarget(Unit)
end

function unit:GetUnit(Unit)
	if Unit ~= nil and br.functions.unit:GetObjectExists(Unit) then
		return Unit
	end
	return nil
end

function unit:GetUnitExists(Unit)
	if Unit == nil then return false end
	return br.game.UnitExists(Unit)
end

-- The unit's full GUID (unit:getGUID gives the short ID parts)
function unit:getUnitGUID(Unit)
	return br.game.UnitGUID(Unit)
end

function unit:getUnitID(Unit)
	if br.functions.unit:GetObjectExists(Unit) and br.functions.unit:GetUnitIsVisible(Unit) then
		local id = select(6, br.game.strsplit("-", br.game.UnitGUID(Unit) or ""))
		return tonumber(id)
	end
	return 0
end

function unit:GetUnitIsDeadOrGhost(Unit)
	if Unit == nil then return false end
	return br.game.UnitIsDeadOrGhost(Unit)
end

function unit:GetUnitIsFriend(Unit, otherUnit)
	if not br.functions.unit:GetUnitIsVisible(Unit) or not br.functions.unit:GetUnitIsVisible(otherUnit) then return false end
	return br.game.UnitIsFriend(Unit, otherUnit)
end

function unit:GetUnitIsUnit(Unit, otherUnit)
	if not br.functions.unit:GetUnitIsVisible(Unit) or not br.functions.unit:GetUnitIsVisible(otherUnit) then return false end
	return br.game.UnitIsUnit(Unit, otherUnit)
end

function unit:GetUnitIsVisible(Unit)
	if Unit == nil then return false end
	return br.game.UnitIsVisible(Unit)
end

function unit:GetUnitReaction(Unit, otherUnit)
	if not br.functions.unit:GetUnitIsVisible(Unit) or not br.functions.unit:GetUnitIsVisible(otherUnit) then return 10 end
	return br.game.UnitReaction(Unit, otherUnit)
end

-- The unit's average weapon hit: halfway between its minimum and maximum damage
function unit:getWeaponDamage(Unit)
	local minDamage, maxDamage = br.game.UnitDamage(Unit)
	return (minDamage + maxDamage) / 2
end

-- True while the player has an active loss of control effect in the given category:
-- "fearCharm" (fear, charm, possess, confuse), "anyCC" (fearCharm plus stuns) or "rooted".
-- Returns false where C_LossOfControl is unavailable.
-- if br.functions.unit:hasLossOfControl("rooted") then
function unit:hasLossOfControl(category)
	local types = lossOfControlTypes[category]
	local LoC = br.game.C_LossOfControl
	if types == nil or LoC == nil or LoC.GetActiveLossOfControlDataCount == nil then return false end
	for i = 1, LoC.GetActiveLossOfControlDataCount() do
		local data = LoC.GetActiveLossOfControlData(i)
		if data and types[data.locType] then return true end
	end
	return false
end

-- True while the player rides a vehicle (its own action bar, or one they can leave)
function unit:inVehicle()
	return br.game.UnitHasVehicleUI("player") == true or br.game.CanExitVehicle() == true
end

function unit:isAberration(Unit)
	return unit:isCreatureType(Unit, "aberration")
end

-- True when an enemy is attacking a friendly unit other than the player (to taunt it off them).
-- if br.functions.unit:isAttackingOthers(thisUnit) then
function unit:isAttackingOthers(thisUnit)
	if not br.game.UnitAffectingCombat(thisUnit) or br.functions.combat:isTanking(thisUnit) then return false end
	local victim = br.game.UnitTarget(thisUnit)
	return victim ~= nil and br.game.UnitIsFriend(victim, "player") and not br.game.UnitIsUnit(victim, "player")
end

function unit:isAutoAttacking() return autoAttacking end

-- True while auto attack is on and the unit it swings at is in melee: the unit BR started it on (the melee pick,
-- your target or not), else your target (2026-11-21: 17 s of swings at the pick scored idle, the target had fled)
function unit:isSwinging()
	if not autoAttacking then return false end
	local at = attackSentGUID ~= nil and br.game.UnitGUID(attackSentUnit) == attackSentGUID and attackSentUnit or "target"
	return br.game.UnitExists(at) and br.functions.range:getDistance(at) < 5
end

-- When BR last sent a start of auto attack, and at whom (GUID): kept as sent, unlike attackSentAt, which the
-- game's answer clears; so an auto attack that comes on can be told BR's from the player's own
local lastStartAt, lastStartGUID = -math.huge, nil
function unit:lastAttackSent() return lastStartAt, lastStartGUID end

-- True while an auto attack BR started is on its way (no PLAYER_ENTER_COMBAT yet, within a round
-- trip). thisUnit (default "target") must be the unit it was started on.
function unit:isAttackPending(thisUnit)
	if autoAttacking or br.game.GetTime() - attackSentAt >= br.functions.misc:getRoundTripHold() then return false end
	local guid = br.game.UnitGUID(thisUnit or "target")
	return guid ~= nil and guid == attackSentGUID
end

function unit:isBeast(Unit)
	return unit:isCreatureType(Unit, "beast")
end

-- br.functions.unit:isBoss()
function unit:isBoss(thisUnit)
	thisUnit = thisUnit or "target"
	if not br.functions.unit:GetObjectExists(thisUnit) or br.engines.enemiesEngineFunctions:isTotem(thisUnit) then return false end

	-- Quick exact-match check using static boss ID list
	if br.lists and br.lists.bossIds then
		local id = br.functions.unit:getUnitID(thisUnit)
		if id and id > 0 and br.lists.bossIds[id] then
			return true
		end
	end

	local class = br.game.UnitClassification(thisUnit)
	local healthMax = br.game.UnitHealthMax(thisUnit) or 0
	local pHealthMax = br.game.UnitHealthMax("player") or 1
	local instance = select(2, br.game.IsInInstance())

	return br.functions.unit:isInstanceBoss(thisUnit) or br.functions.unit:isDummy(thisUnit)
		or (not br.functions.misc:isChecked("Boss Detection Only In Instance") and not br.game.UnitIsTrivial(thisUnit) and instance ~= "party"
			and ((class == "rare" and healthMax > 4 * pHealthMax) or class == "rareelite" or class == "worldboss"
				or (class == "elite" and ((healthMax > 4 * pHealthMax and instance ~= "raid") or instance == "scenario")) or (br.game.UnitLevel(thisUnit) and br.game.UnitLevel(thisUnit) < 0)))
end

-- True while the unit casts a spell in the tank buster list (br.lists.tankBuster)
function unit:isCastingTankBuster(thisUnit)
	local spellID = select(9, br.game.UnitCastingInfo(thisUnit))
	return spellID ~= nil and br.lists.tankBuster[spellID] ~= nil
end

function unit:isCharmed(Unit)
	return br.game.UnitIsCharmed(Unit)
end

-- True while the player is running away from an enemy within radius that is chasing it (escapes).
-- if br.functions.unit:isChased(10) then
function unit:isChased(radius)
	local nearby = br.engines.enemiesEngineFunctions:getEnemies("player", radius or 10)
	for i = 1, #nearby do
		if unit:isFleeingFrom("player", nearby[i]) then return true end
	end
	return false
end

-- True while the gap from the player to thisUnit shrinks from one ask to the next (you closing in, or it coming at
-- you); asks within the same frame get the first answer. Keeps the last gap per GUID (forgets all past 200).
-- if br.functions.unit:isClosing("target") then
local closingGaps = { n = 0 }
function unit:isClosing(thisUnit)
	local guid = unit:getUnitGUID(thisUnit)
	if guid == nil then return false end
	if closingGaps.n > 200 then closingGaps = { n = 0 } end
	local now, dist = br.game.GetTime(), br.functions.range:getDistance("player", thisUnit) or 99
	local last = closingGaps[guid]
	if last ~= nil and last.at == now then return last.closing end
	if last == nil then closingGaps.n = closingGaps.n + 1 end
	local closing = last ~= nil and now - last.at < 1 and dist < last.dist - 0.05
	closingGaps[guid] = { dist = dist, at = now, closing = closing }
	return closing
end

-- True when the unit is of that creature type: "beast", "dragonkin", "demon", "elemental", "undead",
-- "humanoid", "critter", "totem", "nonCombatPet", "wildPet" or "aberration".
-- if br.functions.unit:isCreatureType("target", "beast") then
function unit:isCreatureType(Unit, typeName)
	return unit:getCreatureTypeID(Unit or "target") == creatureTypes[typeName].id
end

-- Critters and wild pets
function unit:isCritter(Unit)
	return unit:isCreatureType(Unit, "critter") or unit:isCreatureType(Unit, "wildPet")
end

function unit:isDemon(Unit)
	return unit:isCreatureType(Unit, "demon")
end

function unit:isDragonkin(Unit)
	return unit:isCreatureType(Unit, "dragonkin")
end

-- if br.functions.unit:isDrinking([Unit]) == true then
function unit:isDrinking(Unit)
	if Unit == nil or Unit == "player" then return playerFedState().drinking end
	return hasBuffNamed(Unit, drinkingBuffNames)
end

function unit:isDummy(Unit)
	if Unit == nil then
		Unit = "target"
	end
	-- GetObjectID is 0 for a unit that doesn't exist, and 0 is never a dummy
	return br.lists.dummies[br.functions.unit:GetObjectID(Unit)] ~= nil
end

-- if br.functions.unit:isEating([Unit]) == true then
function unit:isEating(Unit)
	if Unit == nil or Unit == "player" then return playerFedState().eating end
	return hasBuffNamed(Unit, eatingBuffNames)
end

function unit:isElemental(Unit)
	return unit:isCreatureType(Unit, "elemental")
end

function unit:isEnemy(Unit, otherUnit)
	return br.game.UnitIsEnemy(Unit, otherUnit)
end

-- True when an enemy is close enough to start a fight: one already fighting within radius, or an idle
-- one whose aggro range you're in. For stealthing before a pull (Prowl, Stealth).
-- if br.functions.unit:isEnemyNear(20) then
function unit:isEnemyNear(radius)
	if #br.engines.enemiesEngineFunctions:getEnemies("player", radius) > 0 then return true end
	return unit:anyInAggroRange(0, radius)
end

-- Evading mobs (an evade bug, or a mob leashing home): marked by the combat log reader when an attack of
-- yours comes back "EVADE", lifted when one lands, when it hits you, after EVADE_MARK seconds, or once you
-- have moved EVADE_MOVED yards from where you stood (a mob stuck in a tree evades until you find a spot it
-- can reach you from, 2026-10-31): the next attack then tries again. GUID -> { until_, x, y }.
local EVADE_MARK, EVADE_MOVED = 10, 2
local evading = {}

--- True while thisUnit evades your attacks (an attack of yours came back "EVADE" in the last 10 s, none
-- has landed since and you haven't moved 2 yd from where you stood): BR doesn't pick it, and its damage
-- spells aren't sent at it.
function unit:isEvading(thisUnit)
	if next(evading) == nil or thisUnit == nil then return false end
	local guid = br.game.UnitGUID(thisUnit)
	local mark = guid and evading[guid]
	if mark == nil then return false end
	local lifted
	if br.game.GetTime() >= mark.until_ then
		lifted = "mark ran out (10 s)"
	elseif mark.x then
		local x, y = br.game.ObjectPosition("player")
		if x and math.sqrt((x - mark.x) ^ 2 + (y - mark.y) ^ 2) >= EVADE_MOVED then lifted = "you moved 2 yd: trying from here" end
	end
	if lifted then
		evading[guid] = nil
		if br.debug.target and br.debug.target.noteEvade then br.debug.target:noteEvade(guid, nil, lifted) end
		return false
	end
	return true
end

-- Bleed immunity, learned per NPC ID (2026-11-09: on Forever, under Veil, BR has no combat log, so an
-- "Immune" Rake never reaches it; the profile recast Rake on a Rogue Flame Spirit every other GCD).
-- A bleed BR sent (br.lists.bleeds[class]: ability key -> the debuff key it puts on) that the game
-- confirms (UNIT_SPELLCAST_SUCCEEDED) and whose debuff of yours isn't on the unit BLEED_CHECK_AFTER
-- seconds later counts a miss for that NPC ID; a bleed that shows resets the count (and lifts a mark).
-- BLEED_IMMUNE_AFTER misses in a row mark the NPC ID. A dodged, parried or missed bleed looks the same (no
-- debuff): on Forever ~16% of Rakes were avoided (2026-11-09, mobs 1-2 levels up, mostly from the front), and
-- three in a row marked a harpy, so it takes five (~1 in 10000 by avoidance alone). An Energy bleed tells the two
-- apart by your combo points: one that hits builds or spends them (an immune Rake still hits for its damage and
-- gives its point, an immune Rip spends them), one avoided leaves them as they were at the send, and doesn't count
-- (2026-11-14: five avoided against Giant Plains Creepers a few levels up, all with combo points unchanged, marked
-- a mob Rake and Rip landed on in between). At full combo points a builder can't show its point, so unchanged points
-- say nothing there and the cast counts (2026-11-16, Stone Fury, an elemental: twelve bleeds in one fight, never
-- marked; Rakes at 5 points and every Rip read as avoided. An immune Rip did NOT spend its points on Forever, so below
-- full points it still reads as avoided: the Energy at the send is in the BLEED line to settle that by the refund).
-- Rage bleeds (Lacerate) have no such sign and count as before. Where BR reads the combat log, its word on the
-- bleed comes first (unit:noteBleedLog). The log names every dodge, parry and miss (SPELL_MISSED), so a bleed it
-- shows going out (SPELL_CAST_SUCCESS) with no miss, and no debuff at the look, was refused by the mob: the NPC ID is
-- marked at once, as on a miss it calls IMMUNE. (2026-11-18, Elemental Slave: a Rake there logs its cast and its
-- damage and nothing about the bleed.) Any other miss is avoided, not counted.
-- A mob's passing immunity to everything (a shield, a phase) would mark it too: such a unit belongs in
-- br.lists.noTouchUnits, which keeps it out of targeting while that lasts.
-- Marks are kept across
-- sessions in Settings/<Flavour>/BleedImmune.lua (a fact about the mob, not your character); delete the file
-- to start over.
local BLEED_CHECK_AFTER, BLEED_SEND_WINDOW, BLEED_IMMUNE_AFTER, BLEED_DEATH_WAIT = 0.6, 1.0, 5, 0.5
local BLEED_FILE = "BleedImmune"
local bleedNames, bleedNamesFor -- [ability name] = its debuff's name; the spell table it was built from
local bleedPending = {}         -- { debuffName, spellName, guid, npcID, name, at, energy, combo, comboSent, byEnergy }
local bleedSent                 -- { spellID, at, combo, energy }: your combo points and Energy when the game took your last spell
local bleedMisses = {}          -- [npcID] = misses in a row
local bleedLog = {}             -- [unit GUID] = { spellName, at, miss }: the combat log on your last bleed at it (miss: its type, nil none)
local bleedImmune               -- [npcID] = true; read from the file on first use

-- The marks, read from this flavour's file the first time they're needed
local function bleedMarks()
	if bleedImmune then return bleedImmune end
	bleedImmune = {}
	local sm = br.ui and br.ui.settingsManagement
	local ok, saved = pcall(function() return sm and sm.readFlavourTable and sm:readFlavourTable(BLEED_FILE) end)
	if ok and type(saved) == "table" and type(saved.immune) == "table" then
		for npcID, marked in pairs(saved.immune) do
			if marked == true and tonumber(npcID) then bleedImmune[tonumber(npcID)] = true end
		end
	end
	return bleedImmune
end

local function saveBleedMarks()
	local sm = br.ui and br.ui.settingsManagement
	if not (sm and sm.writeFlavourTable) then return end
	local immune = {}
	for npcID in pairs(bleedMarks()) do immune[npcID] = true end
	pcall(sm.writeFlavourTable, sm, BLEED_FILE, { immune = immune })
end

-- Your Energy and combo points now, as plain numbers (nil where the client hides them): for the BLEED
-- lines, to tell an immune bleed from an avoided one (an avoided one gives back 80% of its Energy)
local function bleedPower()
	local misc = br.functions.misc
	local energy = br.game.UnitPower("player", 3)
	local combo = br.game.UnitPower("player", 4)
	return misc:canUseValue(energy) and misc:plainNumber(energy) or nil, misc:canUseValue(combo) and misc:plainNumber(combo) or nil
end

local function bleedSpellName(ref)
	if type(ref) == "table" then ref = ref[1] end
	return ref and br.functions.spell:getName(ref) or nil
end

-- The class's bleeds by name, rebuilt when the profile's spell table changes
local function currentBleedNames()
	local spells = br.runner and br.runner.spells
	if spells == bleedNamesFor and bleedNames then return bleedNames end
	bleedNames, bleedNamesFor = {}, spells
	local _, class = br.game.UnitClass("player")
	local list = br.lists.bleeds and br.lists.bleeds[class]
	if not (spells and list) then return bleedNames end
	for abilityKey, debuffKey in pairs(list) do
		local ability = bleedSpellName((spells.abilities and spells.abilities[abilityKey]) or spells[abilityKey])
		local debuff = bleedSpellName(spells.debuffs and spells.debuffs[debuffKey])
		if ability and debuff then bleedNames[ability] = debuff end
	end
	return bleedNames
end

-- Settles the bleeds due a look: each one landed or not, on the unit it was sent at
local function settleBleeds(now)
	local i = 1
	while bleedPending[i] do
		local entry = bleedPending[i]
		if now + 0.05 < entry.at then -- (the timer may fire a hair early on the clock)
			i = i + 1
		else
			table.remove(bleedPending, i)
			local logged = entry.logged
			if not entry.rechecked then
				logged = bleedLog[entry.guid]
				bleedLog[entry.guid] = nil
				if logged and (logged.spellName ~= entry.spellName or now - logged.at > BLEED_CHECK_AFTER + BLEED_SEND_WINDOW) then logged = nil end
			end
			local logMiss = logged and logged.miss or nil
			local obj = unit:getObjectFromGUID(entry.guid)
			-- a unit gone or dead by now tells nothing (the debuff falls off with death)
			local alive = obj and unit:GetObjectExists(obj) and not unit:GetUnitIsDeadOrGhost(obj)
			local landed = alive and br.functions.aura:findByName(entry.debuffName, obj, "HARMFUL|PLAYER") ~= nil
			if alive and not landed and not entry.rechecked then
				-- no debuff: look again a moment later, so a mob dying right after (debuff gone, death not seen yet) isn't counted
				entry.rechecked, entry.logged, entry.at = true, logged, now + BLEED_DEATH_WAIT
				bleedPending[#bleedPending + 1] = entry
				br.game.C_Timer.After(BLEED_DEATH_WAIT, function() settleBleeds(br.game.GetTime()) end)
			elseif alive then
				local npcID, marks = entry.npcID, bleedMarks()
				local note = br.debug.cast and br.debug.cast.noteBleed
				local energy, combo = bleedPower()
				local power = (" | Energy %s -> %s, combo points %s -> %s (Energy at the send %s)"):format(tostring(entry.energy),
					tostring(energy), tostring(entry.comboSent or entry.combo), tostring(combo), tostring(entry.energySent))
					.. (logged and (", combat log: " .. (logMiss or "went out, no miss")) or "")
				-- unchanged combo points mean "avoided" only where a hit would have changed them
				local comboMax = br.game.UnitPowerMax("player", 4)
				comboMax = br.functions.misc:canUseValue(comboMax) and br.functions.misc:plainNumber(comboMax) or 5
				if comboMax == nil or comboMax <= 0 then comboMax = 5 end
				if landed then
					if marks[npcID] then
						marks[npcID] = nil
						saveBleedMarks()
						if note then br.debug.cast:noteBleed(entry.name, npcID, entry.spellName, "landed: no longer counted bleed-immune" .. power) end
					end
					bleedMisses[npcID] = 0
				elseif logged and (logMiss == nil or logMiss == "IMMUNE") then
					bleedMisses[npcID] = BLEED_IMMUNE_AFTER
					if not marks[npcID] then
						marks[npcID] = true
						saveBleedMarks()
					end
					if note then br.debug.cast:noteBleed(entry.name, npcID, entry.spellName, ("no %s after it and the combat log has %s: counted bleed-immune (kept in Settings)")
						:format(entry.debuffName, logMiss and "it immune" or "no miss") .. power) end
				elseif logMiss then
					if note then
						br.debug.cast:noteBleed(entry.name, npcID, entry.spellName, ("the combat log says %s: avoided, not counted (%d in a row)")
							:format(logMiss, bleedMisses[npcID] or 0) .. power)
					end
				elseif entry.byEnergy and entry.comboSent ~= nil and combo ~= nil and combo == entry.comboSent
					and entry.comboSent < comboMax
				then
					-- it didn't hit (dodged, parried or missed): says nothing about the mob, so the count stays
					if note then
						br.debug.cast:noteBleed(entry.name, npcID, entry.spellName, ("no %s after it, combo points unchanged since the send: avoided, not counted (%d in a row)")
							:format(entry.debuffName, bleedMisses[npcID] or 0) .. power)
					end
				else
					local misses = (bleedMisses[npcID] or 0) + 1
					bleedMisses[npcID] = misses
					local nowImmune = misses >= BLEED_IMMUNE_AFTER and not marks[npcID]
					if nowImmune then
						marks[npcID] = true
						saveBleedMarks()
					end
					if note then
						br.debug.cast:noteBleed(entry.name, npcID, entry.spellName, (nowImmune
							and ("no %s after it, %d in a row: counted bleed-immune (kept in Settings)"):format(entry.debuffName, misses)
							or ("no %s after it (%d in a row)"):format(entry.debuffName, misses)) .. power)
					end
				end
			end
		end
	end
end

-- BR's own bleed confirmed by the game: look for its debuff shortly
local function noteBleedSucceeded(spellID)
	local misc = br.functions.misc
	local sentID, sentGUID, sentAt = br.engines.cast:getLastSend()
	if spellID == nil or sentID == nil or sentGUID == nil then return end
	local spellName = br.functions.spell:getName(spellID)
	local debuffName = spellName and currentBleedNames()[spellName]
	if debuffName == nil then return end
	local now = br.game.GetTime()
	if now - (sentAt or -math.huge) > BLEED_SEND_WINDOW or br.functions.spell:getName(sentID) ~= spellName then return end
	if not misc:canUseValue(sentGUID) then return end
	local obj = unit:getObjectFromGUID(sentGUID)
	local npcID = obj and unit:GetObjectID(obj)
	if not npcID or npcID == 0 then return end
	local energy, combo = bleedPower()
	-- your combo points when the game took it (UNIT_SPELLCAST_SENT), and whether it costs Energy (combo points tell)
	local sentNow = bleedSent and bleedSent.spellID == spellID and now - bleedSent.at <= BLEED_SEND_WINDOW
	local comboSent = sentNow and bleedSent.combo or nil
	local energySent = sentNow and bleedSent.energy or nil
	local byEnergy = false
	local costs = br.game.C_Spell.GetSpellPowerCost and br.game.C_Spell.GetSpellPowerCost(spellID)
	for _, c in ipairs(type(costs) == "table" and costs or {}) do
		if c.type == 3 then byEnergy = true end
	end
	bleedPending[#bleedPending + 1] = { debuffName = debuffName, spellName = spellName, guid = sentGUID,
		npcID = npcID, name = br.game.UnitName(obj), at = now + BLEED_CHECK_AFTER, energy = energy, combo = combo,
		comboSent = comboSent, energySent = energySent, byEnergy = byEnergy }
	-- looked at on time, not when next asked: a bleed that landed may have run out by then
	br.game.C_Timer.After(BLEED_CHECK_AFTER, function() settleBleeds(br.game.GetTime()) end)
end

br.engines.cast:onPlayerCast({ "UNIT_SPELLCAST_SUCCEEDED" }, function(_, _, _, spellID) noteBleedSucceeded(spellID) end)
-- SENT is (unit, target, castGUID, spellID): your combo points before the spell, for the bleed look
br.engines.cast:onPlayerCast({ "UNIT_SPELLCAST_SENT" }, function(_, _, _, _, spellID)
	if spellID == nil or not br.functions.misc:canUseValue(spellID) then return end
	local energy, combo = bleedPower()
	bleedSent = { spellID = spellID, at = br.game.GetTime(), combo = combo, energy = energy }
end)

--- The combat log on a spell of yours at destGUID (Readers/combatlog), kept for the bleed look when the spell is one
--- of your bleeds: it went out (missType nil, SPELL_CAST_SUCCESS) or missed (SPELL_MISSED's type; it follows the cast).
function unit:noteBleedLog(destGUID, spellName, missType)
	local misc = br.functions.misc
	if destGUID == nil or spellName == nil then return end
	if not (misc:canUseValue(destGUID) and misc:canUseValue(spellName) and misc:canUseValue(missType)) then return end
	if not currentBleedNames()[spellName] then return end
	local now, was = br.game.GetTime(), bleedLog[destGUID]
	if missType == nil and was and was.spellName == spellName and now - was.at < 0.1 then return end -- its miss came first
	bleedLog[destGUID] = { spellName = spellName, at = now, miss = missType }
end

--- True when thisUnit's kind of mob (NPC ID) took BLEED_IMMUNE_AFTER of your bleeds in a row without the
--- bleed showing (learned, and kept across sessions): the profile skips bleeds on it.
-- if not br.functions.unit:isBleedImmune("target") then (Rake)
function unit:isBleedImmune(thisUnit)
	if bleedPending[1] then settleBleeds(br.game.GetTime()) end
	local marks = bleedMarks()
	if next(marks) == nil or thisUnit == nil then return false end
	local npcID = unit:GetObjectID(thisUnit)
	return npcID ~= nil and marks[npcID] == true
end

function unit:isExplosive(Unit)
	return br.lists.unitRules.explosive[br.functions.unit:GetObjectID(Unit)] ~= nil
end

--- Whether thisUnit is running loose: "flee" (it fled at low health: the game's flee emote named it,
--- or the unlocker's fleeing unit flag is set without a fear on it), "fear" (a fear from
--- br.lists.longCC), or false. A unit merely moving away doesn't count.
function unit:isFleeing(thisUnit)
	if thisUnit == nil then thisUnit = "target" end
	if not unit:GetObjectExists(thisUnit) or unit:GetUnitIsDeadOrGhost(thisUnit) then return false end
	if br.functions.misc:isLongTimeCCed(thisUnit) == "fear" then return "fear" end
	local guid = br.game.UnitGUID(thisUnit)
	local fledAt = guid and fleeEmoteAt[guid]
	if fledAt then
		if br.game.GetTime() - fledAt <= FLEE_TIME then return "flee" end
		fleeEmoteAt[guid] = nil
	end
	-- The server's fleeing unit flag, where the unlocker reads unit flags and the expansion has
	-- confirmed the bit (br.client.fleeingUnitFlag)
	local flag = br.client.fleeingUnitFlag
	if flag and br.game.UnitFlags then
		local flags = br.game.UnitFlags(thisUnit)
		if type(flags) == "number" and br.game.bit.band(flags, flag) ~= 0 then return "flee" end
	end
	return false
end

-- True if thisUnit is moving away from fromUnit while fromUnit faces it (being chased).
-- Unknown facing (nil) never counts as fleeing.
-- if br.functions.unit:isFleeingFrom("player", "target") then
function unit:isFleeingFrom(thisUnit, fromUnit)
	if thisUnit == nil then thisUnit = "player" end
	if fromUnit == nil then fromUnit = "target" end
	if (br.game.GetUnitSpeed(thisUnit) or 0) <= 0 then return false end
	return unit:getFacing(thisUnit, fromUnit) == false and unit:getFacing(fromUnit, thisUnit) == true
end

-- A wait not asked about for this long was cut off (the caller had something else to do): it starts over
local WAIT_GAP = 1
-- Farthest a melee player still finishes a fleeing or out-of-reach target from range (Wrath, Moonfire, a bow)
local REACH_MAX = 30

-- A target fleeing at low health runs at your speed, so a melee player can't catch it. True once thisUnit has fled
-- out of melee for FLEE_WAIT seconds within REACH_MAX yards, and from then on until it dies, stops fleeing in melee
-- range, or another unit is asked about; the second result is true while the wait runs. Tracks one unit at a time.
-- local gone, waiting = br.functions.unit:isFleeingAway("target")
local FLEE_WAIT = 2
local fleeWait
function unit:isFleeingAway(thisUnit)
	local guid = br.functions.combat:isInCombat("player") and unit:GetUnitExists(thisUnit)
		and not unit:GetUnitIsDeadOrGhost(thisUnit) and unit:getUnitGUID(thisUnit) or nil
	local f = fleeWait
	if guid == nil then
		fleeWait = nil
		return false, false
	end
	if f ~= nil and f.guid == guid and f.out then return true, false end
	local dist = br.functions.range:getDistance("player", thisUnit)
	if unit:isFleeing(thisUnit) ~= "flee" or dist < 5 or dist > REACH_MAX then
		fleeWait = nil
		return false, false
	end
	local now = br.game.GetTime()
	if f == nil or f.guid ~= guid or now - f.last > WAIT_GAP then
		fleeWait = { guid = guid, since = now, last = now }
		return false, true
	end
	f.last = now
	f.out = now - f.since >= FLEE_WAIT
	return f.out, not f.out
end

-- Start isFleeingAway's wait over (you got into reach some other way, a charge say)
function unit:restartFleeingAway()
	fleeWait = nil
end

-- In front of thisUnit with a behind-only opener (Ravage, Shred, Ambush, Backstab): time to step behind it. True while
-- the wait runs: stealthed, for as long as you keep moving (getting behind can mean walking around a pack); not
-- stealthed, up to BEHIND_WAIT seconds. Over once you have stood still BEHIND_STILL seconds, and never while thisUnit
-- attacks you or the game has refused a behind cast on it (no spot to wait for). Over stays over for that unit; another
-- unit starts a new wait. The second result is true on the call that starts one while you are on the move.
-- local waiting, started = br.functions.unit:isBehindWait("target")
local BEHIND_WAIT, BEHIND_STILL = 4, 1.5
local behindWait
function unit:isBehindWait(thisUnit)
	local victim = br.game.UnitTarget(thisUnit)
	if victim ~= nil and br.game.UnitIsUnit(victim, "player") then return false, false end
	if br.engines.cast:isBehindMistrusted(thisUnit) then return false, false end
	local guid, now = unit:getUnitGUID(thisUnit), br.game.GetTime()
	local w, started = behindWait, false
	if w == nil or w.guid ~= guid then
		w = { guid = guid, since = now }
		behindWait = w
		started = br.functions.misc:getStandingTime() <= BEHIND_STILL
	end
	if not w.over then
		local stealthed = br.game.IsStealthed ~= nil and br.game.IsStealthed() == true
		w.over = (not stealthed and now - w.since > BEHIND_WAIT) or br.functions.misc:getStandingTime() > BEHIND_STILL
	end
	return not w.over, started
end

-- Start isBehindWait's wait over (you left melee range, say: the time to get behind starts again on reaching it)
function unit:restartBehindWait()
	behindWait = nil
end

-- True for a unit not worth an ability: a totem, or anything one average white hit kills (a ward can be Mechanical,
-- so health, not type). The auto attack takes it.
-- if not br.functions.unit:isFodder("target") then
function unit:isFodder(thisUnit)
	if br.engines.enemiesEngineFunctions:isTotem(thisUnit) then return true end
	local maxHealth = unit:getHealthMax(thisUnit)
	return type(maxHealth) == "number" and maxHealth > 0 and maxHealth <= unit:getWeaponDamage("player")
end

-- True while the player is in a party or raid
function unit:isInGroup()
	return br.game.IsInGroup() == true
end

-- True while the player is in a raid group
function unit:isInRaid()
	return br.game.IsInRaid() == true
end

-- True when the unlocker reads thisUnit's flags and the server marks it not selectable (a prop, such as
-- a corpse lying around a camp). Without unit flags it's never known, so false.
function unit:isNotSelectable(thisUnit)
	local flag = br.client.notSelectableUnitFlag
	if not (flag and br.game.UnitFlags) then return false end
	local flags = br.game.UnitFlags(thisUnit)
	return type(flags) == "number" and br.game.bit.band(flags, flag) ~= 0
end

-- A target a melee player can't get to (up on a ledge or pillar): in combat, beyond REACH_BACK yards and REACH_UP
-- yards above or below you, after REACH_WAIT seconds of you moving without the gap closing by a yard while it stands
-- still. Holds until it comes within REACH_BACK, flees, goes beyond REACH_MAX or another unit is asked about. Returns
-- the distance and the height gap while out of reach, else nil. Tracks one unit at a time.
-- local dist, rise = br.functions.unit:isOutOfReach("target")
local REACH_WAIT, REACH_BACK, REACH_UP = 3, 8, 4
local reachWait
function unit:isOutOfReach(thisUnit)
	local guid = br.functions.combat:isInCombat("player") and unit:GetUnitExists(thisUnit) and unit:getUnitGUID(thisUnit) or nil
	local dist = guid and br.functions.range:getDistance("player", thisUnit)
	if dist == nil or dist < REACH_BACK or dist > REACH_MAX or unit:isFleeing(thisUnit) then
		reachWait = nil
		return nil
	end
	local now, r = br.game.GetTime(), reachWait
	if r == nil or r.guid ~= guid then
		reachWait = { guid = guid, best = dist, tried = 0, last = now }
		return nil
	end
	if not r.out then
		if now - r.last > WAIT_GAP then r.best, r.tried, r.last = dist, 0, now end
		local _, _, pz = unit:GetObjectPosition("player")
		local _, _, tz = unit:GetObjectPosition(thisUnit)
		local rise = pz and tz and math.abs(tz - pz) or 0
		if dist < r.best - 1 or rise < REACH_UP or br.functions.misc:isMoving(thisUnit) then
			-- closing in, on level ground, or it's moving (coming round to you): the wait starts over from here
			r.best, r.tried = dist, 0
		elseif br.functions.misc:isMoving("player") then
			r.tried = r.tried + (now - r.last)
		end
		r.last, r.rise = now, rise
		r.out = r.tried >= REACH_WAIT
	end
	return r.out and dist or nil, r.rise
end

function unit:isOnTaxi(Unit)
	return br.game.UnitOnTaxi(Unit)
end

-- True when the unit is a player character (misc:isPlayer also counts Proving Grounds NPCs)
function unit:isPlayer(Unit)
	return br.game.UnitIsPlayer(Unit)
end

--- Whether BR may open a fight on thisUnit: a valid unit you can attack, and never a player (attacking
--- one flags you for PvP)
function unit:isPullable(thisUnit)
	return br.functions.misc:isValidUnit(thisUnit) and br.functions.combat:canAttack(thisUnit, "player")
		and not unit:isPlayer(thisUnit) and not unit:isEvading(thisUnit)
end

--- True while a form cancel BR sent is still on its way (sent within a round trip, form still on).
--- Records a CHAT_MSG_MONSTER_EMOTE: the flee emote (br.lists.fleeEmotes) marks the mob as fleeing.
--- guid: the emote's sender GUID. Forever's client leaves it empty, so
--- the mob is then found by name: an enemy in the enemies engine with that name, the player's target
--- first, otherwise the one lowest on health (mobs flee at low health).
-- The player's target changed (Readers/common.lua): starts unit:getTargetHeldTime again
--- True when BR has measured thisUnit's time to die and it lives at least seconds more. An unknown time
--- (999, while BR measures) is no: "unit.ttd(x) > 12" read it as a long fight on every pull (2026-10-28:
--- Flame Shock went out at each pull and its damage over time rarely finished).
function unit:livesFor(thisUnit, seconds)
	local ttd = br.engines.ttdTable:getTTD(thisUnit)
	return ttd < 999 and ttd >= (seconds or 0)
end

--- True when you'd die before thisUnit does: both times to die are measured and yours is shorter. Its time
--- unknown is no: getFightLength's guess for it (999) made any damage taken "losing" (2026-10-28: "you 53.0s,
--- it 999.0s" let Earthcaller's Conserve spend).
function unit:isLosing(thisUnit)
	local ttdTable = br.engines.ttdTable
	local mine, theirs = ttdTable:getTTD("player"), ttdTable:getTTD(thisUnit)
	return mine < 999 and theirs < 999 and mine < theirs
end

--- True when the fight against thisUnit is going your way: nothing is taking your health down (your time
--- to die isn't measured), or it dies in half the time you would or less.
function unit:isWinning(thisUnit)
	local mine = br.engines.ttdTable:getTTD("player")
	return mine >= 999 or 2 * unit:getFightLength(thisUnit) <= mine
end

-- Enemies within 8 yd of you in this fight (a profile's #enemies.yards8: the same cached list)
local function enemiesOnYou()
	return #br.engines.enemiesEngineFunctions:getEnemies("player", 8, false, false)
end

--- True when nothing in the fight against thisUnit threatens you: 60%+ health, one enemy at most within 8 yd, and
--- you're winning (isWinning). For spending past a reserve (mana kept back for a heal, say) while it's safe.
-- if br.functions.unit:isUnthreatened("target") then
function unit:isUnthreatened(thisUnit)
	return thisUnit ~= nil and unit:getHP("player") >= 60 and enemiesOnYou() <= 1 and unit:isWinning(thisUnit)
end

--- Why the fight against thisUnit is going badly: "2 enemies on you" (within 8 yd), "health 45%" (under half), or
--- "losing: you 8.0s, it 12.5s" (isLosing); nil when it isn't. For a debug line's reason as well as the test.
-- local why = br.functions.unit:getFightPressure("target")
function unit:getFightPressure(thisUnit)
	local near = enemiesOnYou()
	if near >= 2 then return near .. " enemies on you" end
	local hp = unit:getHP("player")
	if hp < 50 then return ("health %d%%"):format(math.floor(hp)) end
	if thisUnit ~= nil and unit:isLosing(thisUnit) then
		return ("losing: you %.1fs, it %.1fs"):format(br.engines.ttdTable:getTTD("player"), unit:getFightLength(thisUnit))
	end
end

-- The game moves a running auto attack to the new target, so the one BR started is no longer on its unit:
-- the next start at that unit goes out again (2026-11-11 11:05:34, Forever: you targeted a mob 61 yd off
-- mid-fight, the swing went with it, and BR, sure it still swung at the Scout it fought, sent nothing for 6 s)
function unit:noteTargetChanged()
	targetChangedAt = br.game.GetTime()
	attackSentGUID = nil
end

--- The combat log reader: an attack of yours on guid came back "EVADE"
function unit:noteEvade(guid, name)
	if guid == nil then return end
	local now = br.game.GetTime()
	-- marks run out when asked about; one never asked about again (killed, left behind) goes here
	for g, mark in pairs(evading) do if g ~= guid and now >= mark.until_ then evading[g] = nil end end
	local first = evading[guid] == nil
	local x, y = br.game.ObjectPosition("player")
	evading[guid] = { until_ = br.game.GetTime() + EVADE_MARK, x = x, y = y }
	if first then
		br.log:systemDebug(tostring(name or "A mob") .. " is evading: BR holds its attacks")
		if br.debug.target and br.debug.target.noteEvade then br.debug.target:noteEvade(guid, name, "evading") end
	end
end

--- The combat log reader: an attack of yours landed on guid, or it hit you (why): it isn't evading now
function unit:noteEvadeEnded(guid, why)
	if guid == nil or evading[guid] == nil then return end
	evading[guid] = nil
	if br.debug.target and br.debug.target.noteEvade then br.debug.target:noteEvade(guid, nil, why) end
end

function unit:noteFleeEmote(text, guid, name)
	if not (text and br.lists.fleeEmotes[text]) then return end
	if guid == nil and name ~= nil then
		local best, bestHP
		for pointer, record in pairs(br.engines.enemiesEngine.units) do
			if record.name == name then
				if br.functions.unit:GetUnitIsUnit(pointer, "target") then
					best = pointer
					break
				end
				local hp = unit:getHP(pointer)
				if bestHP == nil or hp < bestHP then best, bestHP = pointer, hp end
			end
		end
		guid = best and br.game.UnitGUID(best)
	end
	if guid then
		local now = br.game.GetTime()
		-- (isFleeing clears one only while the unit lives: a fled mob killed stayed for the session)
		for g, at in pairs(fleeEmoteAt) do if now - at > FLEE_TIME then fleeEmoteAt[g] = nil end end
		fleeEmoteAt[guid] = now
	end
end

function unit:isFormCancelPending()
	return br.game.GetTime() - formCancelSentAt < br.functions.misc:getRoundTripHold() and (br.game.GetShapeshiftForm() or 0) ~= 0
end

-- Dummy Check
--- True for an NPC that's only attacked while it has a certain buff (br.lists.unitRules.attackOnlyWithBuff)
-- and doesn't have it now, unless it's the player's target.
function unit:isHeldBack(Unit)
	local requiredBuff = br.lists.unitRules.attackOnlyWithBuff[br.functions.unit:GetObjectID(Unit)]
	if requiredBuff == nil then return false end
	return not (br.functions.aura:UnitBuffID(Unit, requiredBuff) or br.functions.unit:GetUnitIsUnit(Unit, "target"))
end

function unit:isHumanoid(Unit)
	return unit:isCreatureType(Unit, "humanoid")
end

-- True if thisUnit would aggro on the player: hostile (or neutral and targeted, unless hostileOnly)
-- and within its aggro radius plus offset yards. A mob tagged by someone else (tap denied) doesn't: it's
-- busy with them, and doesn't notice you walking up (the user's call, 2026-11-09).
-- if br.functions.unit:isInAggroRange("target", 5) then
-- True while you and thisUnit are both PvP flagged, or both free-for-all PvP (a duel aside: either of you can attack
-- the other without flagging). False when the client doesn't say.
-- if br.functions.unit:pvpBothFlagged("target") then
function unit:pvpBothFlagged(thisUnit)
	local isPvP, ffa = br.game.UnitIsPVP, br.game.UnitIsPVPFreeForAll
	if isPvP and isPvP("player") and isPvP(thisUnit) then return true end
	return (ffa and ffa("player") and ffa(thisUnit)) and true or false
end

-- True when a helpful spell on thisUnit would PvP flag you: it is flagged and you aren't (the user's rule,
-- 2026-11-16: never get flagged by buffing someone). False when the client doesn't say.
-- if not br.functions.unit:helpFlagsPvP("target") then
function unit:helpFlagsPvP(thisUnit)
	local isPvP = br.game.UnitIsPVP
	return isPvP ~= nil and not isPvP("player") and isPvP(thisUnit) and true or false
end

function unit:isInAggroRange(thisUnit, offset, hostileOnly)
	if thisUnit == nil then thisUnit = "target" end
	if not unit:GetObjectExists(thisUnit) or unit:GetUnitIsDeadOrGhost(thisUnit)
		or not br.game.UnitCanAttack("player", thisUnit) or unit:isTapDenied(thisUnit)
	then
		return false
	end
	local reaction = unit:GetUnitReaction(thisUnit, "player") or 10
	if not (reaction < 4 or (not hostileOnly and reaction == 4 and unit:GetUnitIsUnit("target", thisUnit))) then
		return false
	end
	-- A player has no aggro radius: an enemy one counts only while you could both fight without either flagging
	-- (unit:pvpBothFlagged); one you could attack only by flagging yourself isn't a threat to sneak past or shift for
	-- (the user's call, 2026-11-14: auto Prowl went up for enemy players)
	if unit:isPlayer(thisUnit) and not unit:pvpBothFlagged(thisUnit) then return false end
	-- centre to centre, as the server measures it (BR's usual distance is edge to edge, 3+ yards less); a mob
	-- more than AGGRO_HEIGHT yards above or below you doesn't proximity-aggro. vmangos BasicAI has 3 yd, but on
	-- Forever mobs aggroed with nothing of yours at 5.6, 6.2 and 7.5 yd of height (Aggro.log 2026-11-09)
	local distance, _, dz = br.functions.range:getCenterDistance("player", thisUnit)
	if distance == nil or math.abs(dz or 0) > AGGRO_HEIGHT then return false end
	if distance >= unit:getAggroRange(thisUnit) + (offset or 0) then return false end
	-- and it has to see you (vmangos BasicAI MoveInLineOfSight: IsWithinLOSInMap): a mob inside a building you walk
	-- past on its doorless side doesn't notice you (2026-11-11, the user: Prowl went up for one). Asked last, as the
	-- line trace costs the most; canSee keeps its answer for a quarter second.
	return br.functions.misc:canSee(thisUnit)
end

function unit:isInstanceBoss(thisUnit)
	thisUnit = thisUnit or "target"
	if not br.functions.unit:GetObjectExists(thisUnit) then return false end

	if br.game.IsInInstance and br.game.IsInInstance() then
		-- Try modern instance API first (may exist on Retail or newer clients)
		if br.game.GetInstanceLockTimeRemaining then
			local ok, _, _, encountersTotal = pcall(br.game.GetInstanceLockTimeRemaining)
			if ok and type(encountersTotal) == "number" and encountersTotal > 0 then
				for i = 1, encountersTotal do
					local ok2, bossName = pcall(br.game.GetInstanceLockTimeRemainingEncounter, i)
					if ok2 and bossName and br.functions.unit:GetObjectExists(thisUnit) then
						local targetName = br.game.UnitName(thisUnit)
						if targetName == bossName then return true end
					end
				end
			end
		end

		-- Always fall back to boss1..boss5 thisUnit frames (works in Classic and Retail)
		for i = 1, 5 do
			local bossNum = "boss" .. i
			if br.functions.unit:GetUnitIsUnit(bossNum, thisUnit) then return true end
		end

		-- Extra heuristics
		local class = br.game.UnitClassification(thisUnit)
		if class == "worldboss" then return true end
		local level = br.game.UnitLevel(thisUnit)
		if level and level < 0 then return true end
	end
	return false
end

-- True when thisUnit is tagged by someone else: its kill (loot, experience) isn't yours
function unit:isTapDenied(thisUnit)
	return br.game.UnitIsTapDenied(thisUnit or "target") == true
end

function unit:isTankInRange(range)
	if range == nil then range = 40 end
	if #br.engines.healingEngine.friend > 1 then
		-- Primary: role-based detection (Cataclysm+)
		for i = 1, #br.engines.healingEngine.friend do
			local friend = br.engines.healingEngine.friend[i]
			if friend.GetRole() == "TANK"
				and not br.functions.unit:GetUnitIsDeadOrGhost(friend.unit)
				and br.functions.range:getDistance(friend.unit) < range
			then
				return true, friend.unit
			end
		end
		-- Fallback: class-based detection for expansions without a role system (TBC, Classic).
		-- Activates when UnitGroupRolesAssigned returns "NONE" for the player, indicating the
		-- role API is unavailable. Warrior, Paladin, and Druid are valid tank classes in both.
		local uigra = br.game.UnitGroupRolesAssigned
		if uigra and uigra("player") == "NONE" then
			local tankClass = { WARRIOR = true, PALADIN = true, DRUID = true }
			for i = 1, #br.engines.healingEngine.friend do
				local friend = br.engines.healingEngine.friend[i]
				if not br.game.UnitIsUnit(friend.unit, "player")
					and not br.functions.unit:GetUnitIsDeadOrGhost(friend.unit)
					and br.functions.range:getDistance(friend.unit) < range
				then
					local _, classTag = br.game.UnitClass(friend.unit)
					if classTag and tankClass[classTag] then
						return true, friend.unit
					end
				end
			end
		end
	end
	return false
end

function unit:isUndead(Unit)
	return unit:isCreatureType(Unit, "undead")
end

function unit:setAutoAttacking(on)
	autoAttacking = on and true or false
	if on and br.debug.melee and br.debug.melee.noteAttackOn then br.debug.melee:noteAttackOn() end
	if not on and br.debug.melee and br.debug.melee.noteAttackOff then pcall(br.debug.melee.noteAttackOff, br.debug.melee) end
	-- Either answer ends the wait; after a stop (the target died) a new start goes out at once
	attackSentAt = -math.huge
end

--- Whether leaving the current form to cast a spell is what a player would do now. Returns the answer
-- and, when it's no, why. A player stays in form when stealthed (leaving breaks Prowl), when tanking
-- in a bear form, or without the mana to cast the spell and shift back into the current form; in an
-- emergency (about to die) none of that matters.
-- @param outOfFormSpell     the spell to cast once out of form (spell ID, list of rank IDs, or spell)
-- @param treatOutSpellAsFree true when that spell costs nothing this time (e.g. Clearcasting)
-- @param emergency          true to leave form regardless
function unit:shouldLeaveFormFor(outOfFormSpell, treatOutSpellAsFree, emergency)
	local formSpellID = unit:getFormSpellID()
	if formSpellID == nil then return false, "not in a form" end
	local power = br.functions.power
	local mana = br.game.UnitPower("player", 0) or 0
	-- Mana BR may not read (secret) isn't held against leaving: the cast gate and the game refuse a spell it can't pay
	local manaKnown = type(mana) == "number" and br.functions.misc:canUseValue(mana)
	local spellCost = power:getManaCostFromRef(outOfFormSpell, treatOutSpellAsFree)
	-- An emergency leaves without the mana to shift back, but not without the mana for the spell itself: a
	-- Healing Touch on 35 mana left Cat Form at 1% health, failed, and Cat Form failed after it (2026-11-08 10:36)
	if emergency then
		if manaKnown and spellCost > 0 and mana < spellCost then return false, "not enough mana for the spell" end
		return true
	end
	if br.game.IsStealthed and br.game.IsStealthed() then return false, "stealthed" end
	-- A tank in a group keeps its form while it holds threat (dropping it risks the group); solo there's
	-- no one else to heal it, so it may leave the form like any other
	if br.functions.spell:isTankForm(formSpellID) and br.functions.combat:isTanking()
		and br.game.IsInGroup and br.game.IsInGroup()
	then
		return false, "tanking for the group"
	end
	local needed = spellCost + power:getManaCostFromRef(formSpellID, false)
	if manaKnown and needed > 0 and mana < needed then return false, "not enough mana to shift back" end
	return true
end

-- Starts auto attack on thisUnit (default: the target). Not sent again while it's already on, or on
-- its way, for that same unit; another unit is a switch and always goes out. Auto attack swings at your target, so
-- while it's on (whoever started it: BR, or you) a start at your target has nothing to do. Not sent during the
-- player's cast or channel, nor within a round trip of BR's last spell send: the game took none of the 6
-- starts sent so (TBC, 2026-10-31, Melee.log: answered only after a resend 0.3-1.1 s later, or not in 2 s)
-- and all 11 sent with no spell in flight (0.15-0.21 s), so it goes out on a later tick. True when it was sent.
function unit:startAttack(thisUnit)
	local guid = br.game.UnitGUID(thisUnit or "target")
	if guid ~= nil and guid == attackSentGUID and (autoAttacking or unit:isAttackPending(thisUnit)) then return false end
	if autoAttacking and (thisUnit == nil or thisUnit == "target" or unit:GetUnitIsUnit(thisUnit, "target")) then return false end
	local now = br.game.GetTime()
	if br.engines.cast:getCastTimeRemain("player") > 0 then return false end
	local _, _, sentAt = br.engines.cast:getLastSend()
	if sentAt and now - sentAt < br.functions.misc:getRoundTripHold() then return false end
	attackSentAt, attackSentGUID, attackSentUnit = now, guid, thisUnit or "target"
	lastStartAt, lastStartGUID = now, guid
	br.engines.cast:noteAction()
	br.game.StartAttack(thisUnit)
	if br.debug.melee and br.debug.melee.noteAttackSent then br.debug.melee:noteAttackSent(thisUnit or "target") end
	return true
end

function unit:stopAttack()
	return br.game.StopAttack()
end

-- Damage over time on a unit from anyone: the combat log reader notes each SPELL_PERIODIC_DAMAGE tick
-- (unit:noteDotTick). DOT_WINDOW covers the 3 s between most DoT ticks. GUID -> time of the last tick.
-- shortcut: a DoT that hasn't ticked yet isn't seen; profiles check their own fresh DoTs for that gap.
local DOT_WINDOW = 3.5
local dotTicks = {}

--- True while thisUnit takes damage over time (a tick in the last 3.5 s): sleeps, polymorphs and other
-- crowd control that damage breaks would break at once (2026-11-27: Hibernate on a mob with Rip and Rake)
function unit:takingDotDamage(thisUnit)
	if next(dotTicks) == nil or thisUnit == nil then return false end
	local guid = br.game.UnitGUID(thisUnit)
	local at = guid and dotTicks[guid]
	return at ~= nil and br.game.GetTime() - at <= DOT_WINDOW
end

--- The combat log reader: a damage-over-time tick landed on guid
function unit:noteDotTick(guid)
	if guid == nil or guid == "" then return end
	local now = br.game.GetTime()
	-- a new unit sweeps out the old ticks, so killed or left-behind units don't pile up
	if dotTicks[guid] == nil then
		for g, at in pairs(dotTicks) do if now - at > DOT_WINDOW then dotTicks[g] = nil end end
	end
	dotTicks[guid] = now
end

-- True if the player's class uses mana (decided by class, so no secret power reads are needed).
-- if br.functions.unit:usesMana() then
function unit:usesMana()
	local _, playerClass = br.game.UnitClass("player")
	return not noManaClasses[playerClass]
end
