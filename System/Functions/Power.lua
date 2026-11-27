local _, br = ...
---@class br.functions.power
br.functions.power = br.functions.power or {}
local power = br.functions.power

-- Mana cost of a spell reference (id, name, or BR spell table); 0 if free, not mana, or treatAsFree.
-- local cost = br.functions.power:getManaCostFromRef(br.runner.spells.regrowth)
function power:getManaCostFromRef(spellRef, treatAsFree)
	if treatAsFree then return 0 end
	local id = br.functions.spell:getSpellIdFromRef(spellRef)
	if id == nil then return 0 end
	local cost, _, costType = br.functions.power:getSpellCost(id)
	if not cost or cost <= 0 then return 0 end
	-- Mana is power type 0.
	if costType ~= 0 then return 0 end
	return cost
end

-- Return the maximum rune cooldown percent among all runes (0..1)
--- Whether the player can pay cost of a power type and still have keep left, counting what earlier casts
--- are promised and the game hasn't charged yet (cast:getPromisedPower). A value BR may not use: false.
-- if br.functions.power:isAffordable(0, cost, healCost) then
-- unit: whose power is read (combo points: the unit they are on); "player" when left out
function power:isAffordable(powerType, cost, keep, unit)
	local current = power:getPower(unit or "player", powerType)
	if type(current) ~= "number" or not br.functions.misc:canUseValue(current) then return false end
	return current - br.engines.cast:getPromisedPower(powerType) - (cost or 0) >= (keep or 0)
end

function power:getMaxRuneCDPercent()
	local maxPct = 0
	for i = 1, 6 do
		local pct = power:runeCDPercent(i)
		if pct > maxPct then maxPct = pct end
	end
	return maxPct
end

-- Combo points on Classic-era clients sit on one enemy (a builder on another starts over there), and
-- GetComboPoints reads them on your target only: 0 on a non-target holding 5 (2026-11-26 logs). The holder is
-- the unit of your last cast when your combo points changed; the two events come in either order. A builder that moves
-- the points to another enemy at the same count fires no change at all (2026-11-27 12:19:22, 1 -> 1): a spell seen
-- raising your points is learned as a builder, and one of those landing on another enemy moves the holder there.
local COMBO_PAIR_WINDOW = 0.5
local comboHolder              -- GUID of the unit holding your combo points
local lastCastGUID, lastCastAt -- your last spell at another unit (the combat log)
local lastCastID               -- and its spell ID
local comboRiseAt, comboRiseUp -- your combo points changed with no cast to pair with yet; whether they went up
local builders = {}            -- spell ID -> true: seen raising your combo points (learned, never listed)

-- Diagnostic (2026-11-27: the points read on a cleave pick contradicted the count): each change in your combo points,
-- the cast it was paired with and the holder, to Melee.log
local comboLine = br.log and br.log:file("Melee.log")
local names = {}                  -- GUID -> name, for the lines
local lastCastName, lastCombo = nil, 0
local function guidName(guid) return guid and (names[guid] or "?") or "none" end
local function logCombo(text)
	if not comboLine then return end
	local tg = br.game.UnitGUID("target")
	local onTarget = br.game.GetComboPoints("player", "target")
	comboLine(("COMBO %s | holder %s | your target %s, the game reads %s on it"):format(text, guidName(comboHolder),
		br.functions.misc:canUseValue(tg) and tg and (br.game.UnitName("target") or "?") or "none",
		br.functions.misc:canUseValue(onTarget) and tostring(onTarget) or "<SECRET>"))
end

-- The combat log: your spell (spellID, spellName) went out at destGUID (destName; not yourself)
function power:noteCastAt(destGUID, destName, spellName, spellID)
	local now = br.game.GetTime()
	lastCastGUID, lastCastAt, lastCastName, lastCastID = destGUID, now, spellName, spellID
	if destName then names[destGUID] = destName end
	if comboRiseAt and now - comboRiseAt <= COMBO_PAIR_WINDOW then
		local gap = now - comboRiseAt
		if comboRiseUp and spellID then builders[spellID] = true end
		comboHolder, comboRiseAt = destGUID, nil
		logCombo(("paired late: %s at %s %.2fs after the change"):format(tostring(spellName), guidName(destGUID), gap))
	end
end

-- The combat log: your spell (spellID) hit destGUID. A learned builder landing on another enemy moved your points there,
-- even when the count stayed the same and the game said nothing.
function power:noteHitAt(destGUID, destName, spellName, spellID)
	if not (spellID and builders[spellID]) or destGUID == comboHolder then return end
	if destName then names[destGUID] = destName end
	comboHolder = destGUID
	logCombo(("holder moved: builder %s landed at %s"):format(tostring(spellName), guidName(destGUID)))
end

-- The combat log: your spell at destGUID was avoided (missType: DODGE, PARRY, ...), so it gave no points
function power:noteMissAt(destGUID, destName, spellName, missType)
	if destName then names[destGUID] = destName end
	logCombo(("%s at %s missed (%s), no points from it"):format(tostring(spellName), guidName(destGUID), tostring(missType)))
end

local comboEvents = br.game.CreateFrame("Frame")
comboEvents:RegisterUnitEvent("UNIT_POWER_FREQUENT", "player")
comboEvents:SetScript("OnEvent", function(_, _, _, powerToken)
	if powerToken ~= "COMBO_POINTS" then return end
	local combo = br.game.UnitPower("player", 4)
	if not br.functions.misc:canUseValue(combo) then return end
	-- any update with points, not only a rise: a builder at another enemy at 1 point leaves the count at 1 (2026-11-26)
	local was = lastCombo
	lastCombo = combo
	if combo > 0 then
		local now = br.game.GetTime()
		if lastCastAt and now - lastCastAt <= COMBO_PAIR_WINDOW then
			if combo > was and lastCastID then builders[lastCastID] = true end
			comboHolder, comboRiseAt = lastCastGUID, nil
			logCombo(("%d -> %d, paired with %s at %s %.2fs before"):format(was, combo, tostring(lastCastName), guidName(lastCastGUID), now - lastCastAt))
		else
			comboRiseAt, comboRiseUp = now, combo > was
			logCombo(("%d -> %d, no cast in the last %.1fs yet (waiting to pair)"):format(was, combo, COMBO_PAIR_WINDOW))
		end
	else
		logCombo(("%d -> 0"):format(was))
	end
end)

-- if br.functions.power:getPower("target", 4) > 0 then
-- The unit's power of that type (index 4: the player's combo points on the unit; on a non-target, from the
-- holder above), as the game reports it.
-- Clearcasting and similar free casts are the cast engine's concern, not a different power value.
function power:getPower(Unit, index)
	if index == 4 then
		local combo = br.game.GetComboPoints("player", Unit)
		if Unit == "target" or not br.functions.misc:canUseValue(combo) or combo ~= 0 then return combo end
		local guid = br.game.UnitGUID(Unit)
		if not br.functions.misc:canUseValue(guid) or guid == nil then return combo end
		-- Your target passed as an object reads 0 there; the game counts it only as "target" (2026-11-27 12:17: a pick
		-- that was your target read 0 while holding 3, and the cleave switch threw them away)
		if guid == br.game.UnitGUID("target") then return br.game.GetComboPoints("player", "target") end
		if guid ~= comboHolder then return combo end
		local onTarget = br.game.GetComboPoints("player", "target") -- the game's word: they're on your target
		if not br.functions.misc:canUseValue(onTarget) or onTarget ~= 0 then return combo end
		local all = br.game.UnitPower("player", 4)
		return br.functions.misc:canUseValue(all) and all or combo
	end
	return br.game.UnitPower(Unit, index)
end

function power:getPowerMax(Unit, index)
	return br.game.UnitPowerMax(Unit, index)
end

-- The unit's power type as a lowercase name ("energy", "rage", "mana", ...), matching the profile API's power keys
function power:getPowerTypeName(Unit)
	local _, token = br.game.UnitPowerType(Unit or "player")
	return token and token:lower()
end

-- The player's regeneration per second of a power type (Enum.PowerType), or of the power shown when
-- powerType is nil; the in-combat (casting) rate.
-- if br.functions.power:getRegen(3) > 15 then
function power:getRegen(powerType)
	if powerType == nil then return select(2, br.game.GetPowerRegen()) end
	return select(2, br.game.GetPowerRegenForPowerType(powerType))
end

-- Get Count of Specific Rune Time
function power:getRuneCount(Type)
	-- Use SimC-style counting: include death runes for base types
	Type = string.lower(Type or "")
	if Type == "" then return 0 end
	-- for death queries, return strict death count
	if Type == "death" then
		return power:runesCount("death", false)
	end
	-- for base types include death runes as usable
	if Type == "blood" or Type == "frost" or Type == "unholy" then
		return power:runesCount(Type, true)
	end
end

-- Fractional rune value used by DKs: ready runes + highest CD percent
function power:getRuneFrac()
	return power:getTotalReadyRunes() + power:getMaxRuneCDPercent()
end

-- Return array of 6 rune objects suitable for SimC-style logic
-- rune object: { base = "blood"|"frost"|"unholy", is_death = bool, ready = bool }
function power:getRuneObjects()
	local runes = {}
	for i = 1, 6 do
		local rt = br.game.GetRuneType(i)
		local is_death = (rt == 4)
		local base
		-- if i <= 2 then
		-- 	base = "blood"
		-- elseif i <= 4 then
		-- 	base = "frost"
		-- else
		-- 	base = "unholy"
		-- end
		if rt == 1 then
			base = "blood"
		elseif rt == 2 then
			base = "frost"
		elseif rt == 3 then
			base = "unholy"
		end
		local start, duration, ready = br.game.GetRuneCooldown(i)
		runes[i] = { base = base, is_death = is_death, ready = ready }
	end
	return runes
end

-- Get Colldown Percent Remaining of Specific Runes
function power:getRunePercent(Type)
	-- Compute percent using per-rune cooldowns; include death runes for base types
	Type = string.lower(Type or "")
	if Type == "" then return 0 end

	local include_death = (Type == "blood" or Type == "frost" or Type == "unholy")
	local readyCount = 0
	local maxCooldownPercent = 0
	local timeNow = br.game.GetTime()

	for i = 1, 6 do
		local start, duration, ready = br.game.GetRuneCooldown(i)
		local rt = br.game.GetRuneType(i)
		local base = (rt == 1) and "blood" or (rt == 2) and "frost" or (rt == 3) and "unholy"
		local is_match = false
		if Type == "death" then
			is_match = (rt == 4)
		else
			is_match = (base == Type) or (include_death and rt == 4)
		end
		if is_match then
			if ready then
				readyCount = readyCount + 1
			else
				if duration and duration > 0 and start then
					local CDrune = duration - (timeNow - start)
					local CDpercent
					if CDrune > duration then
						CDpercent = 1 - (CDrune / (duration * 2))
					else
						CDpercent = 1 - CDrune / duration
					end
					if CDpercent > maxCooldownPercent then maxCooldownPercent = CDpercent end
				end
			end
		end
	end

	if readyCount >= 2 then return 2 end
	if readyCount == 1 then return 1 + maxCooldownPercent end
	return maxCooldownPercent
end

-- Destruction Warlock soul shards with their fragments, as one number (3.4 = 3 shards, 4 fragments)
-- Soul shards with fragments (Destruction's 3.5); whole shards where the client has no fragments.
function power:getSoulShardFrac()
	local soulShards = br.game.Enum.PowerType.SoulShards
	local displayMod = br.game.UnitPowerDisplayMod and br.game.UnitPowerDisplayMod(soulShards) or 0
	if displayMod <= 0 then return br.game.UnitPower("player", soulShards) end
	return br.game.UnitPower("player", soulShards, true) / displayMod
end

-- What a GetSpellPowerCost entry costs: minCost is always there and can be 0 with the cost in cost; read 0, the
-- spell looked free and the gate let Cat Form through on 21 mana 132 times (2026-11-15, Forever; which field
-- Forever fills is unconfirmed, Cast.log's NOT ENOUGH POWER lines show both)
local function amountOf(entry)
	local minCost = entry.minCost
	return (type(minCost) == "number" and minCost > 0) and minCost or entry.cost or 0
end

function power:getSpellCost(spell)
	if spell == nil then
		return 0
	end

	local spellKey = spell
	if type(spell) == "table" then
		if type(spell.id) == "function" then
			local ok, value = pcall(spell.id)
			if ok and value ~= nil then
				spellKey = value
			end
		elseif type(spell.id) == "number" then
			spellKey = spell.id
		end
	end

	local t = br.game.C_Spell.GetSpellPowerCost(spellKey)
	if (not t or not t[1]) and type(spellKey) == "number" then
		-- Fallback for older clients/APIs that may prefer spellName.
		local spellName = br.functions.spell:getName(spellKey)
		if spellName then
			t = br.game.C_Spell.GetSpellPowerCost(spellName)
		end
	end
	if not t then
		return 0
	elseif not t[1] then
		return 0
	elseif not t[1]["minCost"] then
		return 0
	elseif not t[2] or not t[2]["minCost"] then
		return amountOf(t[1]), t[1]["cost"], t[1]["type"]
	else
		return amountOf(t[1]), t[1]["cost"], t[1]["type"], amountOf(t[2]), t[2]["cost"]
	end
end

-- Every resource a spell costs right now, as a list of { type = power type, amount = cost }
-- (a spell can cost two, such as energy and combo points); costs of 0 are left out, and so are costs
-- that apply only under an aura the player doesn't have: one spell can cost Rage in Bear Form and
-- Energy in Cat Form (Forever's Feral Charge, 2026-11-08: refused in Cat Form on "power 0, cost 5",
-- the Bear Form Rage, with 100 Energy).
-- Kept for the frame (costs change with form and buffs, not within a frame): the cast gate asks for every spell the
-- profile tries, every tick (57b931f08). The list is shared: read it, don't change it.
local costsFrame, costsOf = nil, {}
function power:getSpellCosts(spellID)
	local now = br.game.GetTime()
	if now ~= costsFrame then costsFrame, costsOf = now, {} end
	local costs = spellID ~= nil and costsOf[spellID]
	if costs then return costs end
	costs = {}
	if spellID ~= nil then costsOf[spellID] = costs end
	local list = br.game.C_Spell.GetSpellPowerCost(spellID)
	if type(list) ~= "table" then return costs end
	for _, entry in ipairs(list) do
		local amount = amountOf(entry)
		local otherAura = (entry.requiredAuraID or 0) ~= 0 and entry.hasRequiredAura == false
		if entry.type ~= nil and amount > 0 and not otherAura then
			costs[#costs + 1] = { type = entry.type, amount = amount }
		end
	end
	return costs
end

-- Seconds until the player's power of a type (Enum.PowerType) regenerates to limit (default: its
-- maximum); 0 when already there, 999 when it doesn't regenerate.
-- if br.functions.power:getTimeToMax(3) < 1 then
function power:getTimeToMax(powerType, limit)
	local max = limit or br.game.UnitPowerMax("player", powerType)
	local missing = max - br.game.UnitPower("player", powerType)
	if missing <= 0 then return 0 end
	local regen = power:getRegen(powerType)
	if regen == nil or regen <= 0 then return 999 end
	return missing / regen
end

-- Count total ready runes (simple helper)
function power:getTotalReadyRunes()
	local total = 0
	for i = 1, 6 do
		local _, _, ready = br.game.GetRuneCooldown(i)
		if ready then total = total + 1 end
	end
	return total
end

function power:runeCDPercent(runeIndex)
	local start, duration, ready = br.game.GetRuneCooldown(runeIndex)
	if start == nil or duration == 0 then
		return 0
	end
	if not ready then
		return (br.game.GetTime() - start) / duration
	else
		return 0
	end
end

function power:runeRecharge(runeIndex)
	local start, duration, ready = br.game.GetRuneCooldown(runeIndex)
	if not ready and duration and duration > 0 and start then
		return duration - (br.game.GetTime() - start)
	else
		return 0
	end
end

-- SimC-style rune counting
-- rt: "blood"|"frost"|"unholy"|"death"
-- include_death: bool - if true, death runes count toward base types
-- position: optional numeric positional query (1 or 2) for base types, or Nth death rune when rt=="death"
function power:runesCount(rt, include_death, position)
	rt = rt and string.lower(rt) or nil
	local runes = power:getRuneObjects()

	-- positional base-type query (e.g., second blood slot)
	if position and position > 0 and (rt == "blood" or rt == "frost" or rt == "unholy") then
		local ti = (rt == "blood") and 1 or (rt == "frost") and 2 or (rt == "unholy") and 3
		if not ti then return 0 end
		local idx = (ti - 1) * 2 + position -- Lua 1-based index
		local r = runes[idx]
		return (r and r.ready) and 1 or 0
	end

	local result = 0
	local rpc = 0
	for i = 1, 6 do
		local r = runes[i]
		-- positional death-query (nth death rune)
		if position and position ~= 0 and rt == "death" and r.is_death then
			rpc = rpc + 1
			if rpc == position then
				return r.ready and 1 or 0
			end

		else
			if ((include_death or rt == "death") and r.is_death) or (r.base == rt) then
				if r.ready then result = result + 1 end
			end
		end
	end

	return result
end

-- Seconds until runeIndex runes are ready: the (runeIndex - ready)-th soonest of those recharging (each rune's own
-- time, so it holds however many recharge at once). Was the sum of every recharging rune's time (2026-11-16 audit:
-- 2 ready, 9/8/7/6 s left, ttm(3) read 30, not 6). 0 when enough are ready; the last one's time asked for more.
function power:runeTimeTill(runeIndex)
	local recharging = {}
	local ready = 0
	for i = 1, 6 do
		local _, _, isReady = br.game.GetRuneCooldown(i)
		if isReady then
			ready = ready + 1
		else
			recharging[#recharging + 1] = br.functions.power:runeRecharge(i)
		end
	end
	local needed = (runeIndex or 1) - ready
	if needed <= 0 or #recharging == 0 then return 0 end
	table.sort(recharging)
	return recharging[math.min(needed, #recharging)]
end
