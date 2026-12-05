local _, br = ...
br.engines.cast = br.engines.cast or {}
local cast = br.engines.cast
-- The cast engine (br.engines.cast), one file per part, in toc order: Events.lua (the player's cast events, read once,
-- handed to subscribers), this file (BR's send record, rejections, what's promised: power, heals, the mana to shift
-- back), Helpers.lua, Gates.lua (the checks), Dispatch.lua (the send), CastFunction.lua (what cast.<spell>() runs),
-- Opener.lua (opener sequences), History.lua (what the player cast). Outside the engine, only its cast:... methods;
-- cast.internal (E) is shared by these files and nothing else.
-- State and helpers shared by the files in System/Engines/Cast (internal, not for profiles)
cast.internal = cast.internal or {}
local E = cast.internal

-- BR's latest send: the spell, the unit as asked and its GUID, when, and whether it's still going (true from the
-- send until the player's next cast success, or that spell failing: cast:noteSucceeded, from Events.lua). Game errors are pinned on it, and
-- the bleed watcher, auto attack and auto-loot wait a round trip after it. Read with cast:getLastSend().
local lastSend = { spellID = nil, unit = nil, guid = nil, at = nil, going = false, rankID = nil }

--- BR's latest spell send: spellID, its unit's GUID, when (GetTime), the unit as given; nil when none yet.
-- local spellID, guid, sentAt = br.engines.cast:getLastSend()
function cast:getLastSend() return lastSend.spellID, lastSend.guid, lastSend.at, lastSend.unit end

--- True from BR's latest send until the player's next cast success or its failing (what Queue Casting waits on)
function cast:isSendGoing() return lastSend.going end

--- The player's cast went off, or BR's sent spell failed (Events.lua): BR's latest send is no longer going
function cast:noteSucceeded() lastSend.going = false end


-- Shared state and tracking: cast rejection memory, unit visibility, the queue window,
-- intent locks and checking that a cast started.

local castIntentLocks = {} -- Tracks cast intent to prevent multiple cast.able() checks succeeding

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Cast rejection memory
--
-- When the game refuses a BR cast, remember why so the rotation stops retrying
-- it and falls through to something it can actually do. This works from
-- UI_ERROR_MESSAGE, so it needs no combat log and catches whatever the LoS trace
-- and facing math get wrong.
--   aura   - "A more powerful spell is already active": this spell, this unit.
--   los    - "Target not in line of sight": every spell on this unit.
--   facing - "Target needs to be in front of you": harmful spells on this unit.
--   behind - "You must be behind your target": unit.isBehind says no for this unit, only while
--            nothing that decides it has changed (see behindChanged), at most 3 sec.
--   range  - "Out of range": this spell, this unit.
--   cancelled - the player cancelled BR's cast (cast:noteInterrupted): this spell, this unit, until the
--            player changes target (not for a cast on the player), combat starts, or 3 sec.
--   moving - "Can't do that while moving": this spell on any unit, until the player stops moving (at
--            most 10 sec). Learned from the game rather than refusing cast-time spells on the move,
--            since some clients and buffs allow those (2026-10-28: the racial module's Gift of the Naaru
--            sent every 0.2 s while the player ran, 6 refusals in a second).
--   outdoors - "Can only use outside": this spell, 5 sec. The client can say you're outdoors where the server
--            doesn't (2026-11-21: Travel Form sent 16 times through buildings, one refusal a second).
--   lowlevel - "Target is too low level": this spell (your rank of it) on this unit, until the unit's level changes
--            (at most 10 min). Forever drops a spell's old ranks once the next is learned, so there's no lower rank to
--            cast instead (2026-11-14: Mark of the Wild sent 3 times in 3 s at a low-level Warlock, each refused).
--   power  - "Not enough mana" (rage, energy, ...): this spell, until that power is above what the player had at
--            the refusal (at most 30 sec; 2 sec when the power can't be read). Kept apart (powerRefusals below), by
--            power not time. The game knows the cost when BR's read of it is wrong (2026-11-15 17:26, Forever: Cat
--            Form sent 132 times in 50 s on 21-64 mana, 129 refused "Not enough mana").
--   stunned - "Can't do that while stunned": every spell for STUN_HOLD (kept apart, stunRefusedAt below), except one
--            that breaks a stun (combat:canRegainControl). The game's loss-of-control data, which BR's HARD_CC gate
--            reads, doesn't show every stun (2026-12-05, Forever: two stuns in a Deadwood pull, 84 of 105 sends refused,
--            Regrowth, Rejuvenation and Cat Form every 0.2 s), so the refusal stands in for it.
--   immune - (kept apart, immuneTo below: it doesn't run out, and the "nothing refused lately" shortcut must
--            keep holding) the combat log said "IMMUNE" to a spell of yours (cast:noteImmune, from Readers/combatlog; not an
--            error message): this spell on that kind of mob (its NPC ID) until the UI reloads; on a unit without
--            an NPC ID (a player) that unit only, 10 sec. A mob's passing immunity (a shield, a phase) isn't this
--            memory's business: such a unit is kept out of targeting while it lasts (br.lists.noTouchUnits), so
--            add it there. (2026-11-18: Faerie Fire sent at every Elemental Slave, each one immune.)
-- ─────────────────────────────────────────────────────────────────────────────
local REJECT_DURATION = { aura = 30, los = 1.0, facing = 0.5, behind = 3.0, range = 0.5, cancelled = 3.0, moving = 10, outdoors = 5, lowlevel = 600 }
local UNIT_WIDE_REJECT = { los = true, facing = true, behind = true }
-- Only attribute an error to BR's last cast if that cast was this recent; older
-- errors most likely came from the player's own button presses.
local REJECT_ATTRIBUTION_WINDOW = 1.0
local rejections = {}
-- When the game last said the player is stunned; every spell waits STUN_HOLD after it, then is tried again (how long the
-- stun lasts can't be read: the data that would say is what missed it)
local STUN_HOLD = 1.0
local stunRefusedAt = nil
local behindAtRefusal = {} -- unit GUID -> what decided the refusal
local targetAtCancel = {} -- rejection key -> the player's target GUID then, or false for a cast on the player
local levelAtRefusal = {} -- "lowlevel" rejection key -> the unit's level at the refusal

local function rejectionKey(kind, spellID, guid)
	if not guid then return nil end
	if UNIT_WIDE_REJECT[kind] then return kind .. ":" .. guid end
	local name = spellID and br.functions.spell:getName(spellID)
	if not name then return nil end
	return kind .. ":" .. name .. ":" .. guid
end

local immuneTo = {} -- ["<spell name>:npc<ID>" or "<spell name>:<GUID>"] = until when (math.huge for a kind of mob)

-- The immuneTo key for spellID on a unit, and whether it names the unit's kind (an NPC ID) rather than the unit
local function immuneKey(spellID, thisUnit, guid)
	local name = spellID and br.functions.spell:getName(spellID)
	if not (name and thisUnit and guid) then return nil end
	local npcID = br.functions.unit:GetObjectID(thisUnit)
	local byKind = npcID ~= nil and npcID ~= 0
	return name .. ":" .. (byKind and ("npc" .. npcID) or guid), byKind
end

--- The combat log said the unit with this GUID is immune to your spellID (Readers/combatlog).
function cast:noteImmune(spellID, guid)
	local misc = br.functions.misc
	if spellID == nil or guid == nil or not (misc:canUseValue(spellID) and misc:canUseValue(guid)) then return end
	local key, byKind = immuneKey(spellID, br.game.GetObjectWithGUID and br.game.GetObjectWithGUID(guid), guid)
	if not key then return end
	local now = br.game.GetTime()
	local fresh = not (immuneTo[key] and now < immuneTo[key])
	immuneTo[key] = byKind and math.huge or now + 10
	if fresh and br.debug.cast and br.debug.cast.noteImmune then br.debug.cast:noteImmune(spellID, guid, byKind) end
end

--- True when the combat log has said thisUnit (its kind of mob) is immune to spellID.
function cast:isImmune(spellID, thisUnit)
	if next(immuneTo) == nil or thisUnit == nil then return false end
	local key = immuneKey(spellID, thisUnit, br.game.UnitGUID(thisUnit))
	local expires = key and immuneTo[key]
	if not expires then return false end
	if br.game.GetTime() < expires then return true end
	immuneTo[key] = nil
	return false
end

-- Record that the game refused spellID on the unit with this GUID (for duration seconds, or the
-- usual time for this kind of refusal).
function cast:setRejected(kind, spellID, guid, duration)
	local key = rejectionKey(kind, spellID, guid)
	if not key then return end
	local now = br.game.GetTime()
	-- Expired ones go here (refusals are rare): isRejected only clears a unit it's asked about again, so every
	-- unit refused and then killed stayed, and its "nothing refused" shortcut never held again
	for k, expires in pairs(rejections) do
		if expires <= now and k ~= key then -- (the one being set: its side tables may be filled already)
			rejections[k], targetAtCancel[k], levelAtRefusal[k] = nil, nil, nil
			local behindGUID = k:match("^behind:(.+)$")
			if behindGUID then behindAtRefusal[behindGUID] = nil end
		end
	end
	rejections[key] = now + (duration or REJECT_DURATION[kind] or 0.5)
end

-- "A more powerful spell is already active": how long that aura has left on the unit (found by the
-- spell's name, from any caster), so the spell is left alone until it ends rather than retried
-- every 30 s. nil when it can't be found or doesn't expire.
local function strongerAuraRemaining(spellID, guid)
	local unit = br.game.GetObjectWithGUID and br.game.GetObjectWithGUID(guid)
	local name = br.functions.spell:getName(spellID)
	if not unit or not name then return nil end
	local filter = br.functions.spell:getSpellType(name) == "Harmful" and "HARMFUL" or "HELPFUL"
	local aura = br.functions.aura:findByName(name, unit, filter)
	local expires = aura and aura.expirationTime
	if not expires or expires == 0 then return nil end
	local remaining = expires - br.game.GetTime()
	return remaining > 0 and remaining or nil
end

-- "Not behind" holds only while the things that decide it stay as they were at the refusal: where
-- you and the unit stand and face, who it targets, and its unit flags (a stun or a fear). Moving
-- half a yard or turning 10 degrees, on either side, asks the behind check again, so stepping
-- behind the unit right after a refusal doesn't wait out the block. Not within a round trip of the
-- refusal, though: running in at Prowl speed moves half a yard every tick, and Ravage went out three
-- times in 0.3 s onto a walking mob (2026-11-16), each refused.
local BEHIND_MOVE, BEHIND_TURN = 0.5, math.rad(10)
-- Refused while BR's own check still says you are behind: the unit's facing as BR reads it isn't what the server
-- goes by, so nothing BR sees can end the hold early, and it lasts this long. 2026-11-16: Ravage refused on standing
-- mobs with you 107-178 degrees off their facing (a Giant Yeti six times in 3.4 s, each step releasing the hold).
local BEHIND_MISTRUST = 10

local function behindState(thisUnit)
	local unitFns = br.functions.unit
	local px, py = unitFns:GetObjectPosition("player")
	local ux, uy = unitFns:GetObjectPosition(thisUnit)
	local victim = br.game.UnitTarget and br.game.UnitTarget(thisUnit)
	return {
		px = px or 0, py = py or 0, pf = unitFns:GetObjectFacing("player") or 0,
		ux = ux or 0, uy = uy or 0, uf = unitFns:GetObjectFacing(thisUnit) or 0,
		victim = victim and br.game.UnitGUID(victim),
		flags = br.game.UnitFlags and br.game.UnitFlags(thisUnit),
		at = br.game.GetTime(),
	}
end

local function turned(a, b)
	local d = math.abs(a - b) % (2 * math.pi)
	return math.min(d, 2 * math.pi - d) >= BEHIND_TURN
end

local function behindChanged(guid, thisUnit)
	local was = behindAtRefusal[guid]
	if was == nil or was.mistrusted then return false end
	if br.game.GetTime() - was.at < br.functions.misc:getRoundTripHold() then return false end
	local now = behindState(thisUnit)
	return (now.px - was.px) ^ 2 + (now.py - was.py) ^ 2 >= BEHIND_MOVE ^ 2
		or (now.ux - was.ux) ^ 2 + (now.uy - was.uy) ^ 2 >= BEHIND_MOVE ^ 2
		or turned(now.pf, was.pf) or turned(now.uf, was.uf)
		or now.victim ~= was.victim or now.flags ~= was.flags
end

-- A cancel holds only while the player stays out of combat on the target they had when they cancelled. A cast on
-- the player (a heal on yourself) isn't about the target: only combat ends it early (2026-11-11 20:17: looting a
-- corpse targets it, so each loot released the after-fight Healing Touch the loot had just interrupted, and it went
-- out three times for one heal).
local function cancelReleased(key)
	if br.game.UnitAffectingCombat("player") then return true end
	local was = targetAtCancel[key]
	return was ~= false and br.game.UnitGUID("target") ~= was
end

--- True for STUN_HOLD after the game said the player is stunned, unless spellID breaks a stun.
-- if br.engines.cast:isStunRefused(spellID) then return false end
function cast:isStunRefused(spellID)
	if stunRefusedAt == nil or br.game.GetTime() - stunRefusedAt >= STUN_HOLD then return false end
	local combat = br.functions.combat
	return not (spellID ~= nil and combat and combat.canRegainControl and combat:canRegainControl(spellID, "STUN"))
end

-- True while a recent cast of spellID on thisUnit was refused for this reason.
function cast:isRejected(kind, spellID, thisUnit)
	if next(rejections) == nil then return false end -- the usual case: nothing refused lately
	local guid = thisUnit and br.game.UnitGUID(thisUnit)
	local key = rejectionKey(kind, spellID, guid)
	if not key then return false end
	local expires = rejections[key]
	if expires and br.game.GetTime() < expires and not (kind == "behind" and behindChanged(guid, thisUnit))
		and not (kind == "cancelled" and cancelReleased(key))
		and not (kind == "moving" and not br.functions.misc:isMoving("player"))
		and not (kind == "lowlevel" and br.game.UnitLevel(thisUnit) ~= levelAtRefusal[key])
	then
		return true
	end
	rejections[key] = nil
	if kind == "behind" then behindAtRefusal[guid] = nil end
	if kind == "cancelled" then targetAtCancel[key] = nil end
	if kind == "lowlevel" then levelAtRefusal[key] = nil end
	return false
end

-- The player's cast was interrupted (Readers/common.lua). Out of combat nothing in the world
-- interrupts a cast, so when it's the one BR just sent, the player stopped it (moving, jumping, Esc):
-- their "no". BR doesn't send it at that unit again until they change target, combat starts, or 3 s
-- pass (2026-10-26: a pull bolt cancelled twice in a row, BR re-sent it 0.7 s after the first).
function cast:noteInterrupted(spellID)
	if br.game.UnitAffectingCombat("player") then return end
	if not (lastSend.spellID and lastSend.guid and lastSend.at) or br.game.GetTime() - lastSend.at > 10 then return end
	local name = br.functions.spell:getName(spellID)
	if name == nil or name ~= br.functions.spell:getName(lastSend.spellID) then return end
	cast:setRejected("cancelled", spellID, lastSend.guid)
	local key = rejectionKey("cancelled", spellID, lastSend.guid)
	if key then targetAtCancel[key] = lastSend.unit ~= "player" and br.game.UnitGUID("target") end
end

--- True while the game's "You must be behind your target" on thisUnit holds although BR's own check says you are
--- behind it: BR can't tell where behind is for this unit, so waiting to get there is pointless.
-- if br.engines.cast:isBehindMistrusted("target") then -- open from the front
function cast:isBehindMistrusted(thisUnit)
	if next(behindAtRefusal) == nil then return false end
	local guid = br.game.UnitGUID(thisUnit)
	local was = guid and br.functions.misc:canUseValue(guid) and behindAtRefusal[guid]
	return was ~= nil and was ~= false and was.mistrusted == true and cast:isRejected("behind", nil, thisUnit)
end

-- True while a stronger aura on the unit refused this spell (Buff.lua's refresh checks it).
function cast:isAuraBounced(spellID, thisUnit) return cast:isRejected("aura", spellID, thisUnit or "player") end

-- Rank upgrades that didn't take. Buff.lua's refresh upgrades a lower rank of a buff on a unit straight away; when
-- BR's cast of the buff went out and the same lower rank is still there once it has settled, asking again would
-- loop (2026-11-05, Forever: Mark of the Wild recast every 1.7 s after rank 2 was learned, each cast "done").
-- Such an upgrade isn't asked for again on that unit (refresh then goes by the time left), and Cast.log says why.
local UPGRADE_SETTLE = 1.5 -- seconds after the send for the aura to show the new rank
-- Buff.lua asks only while the lower rank is on the unit, every time it checks. Not asked for this long: the lower
-- rank went (the upgrade took, or it ran out), so a lower rank seen later is a new case, asked for again.
local UPGRADE_FORGET = 5
local upgrades = {} -- "<guid or unit>:<aura spell ID>:<wanted rank ID>" -> { askedAt, seenAt, stuck }

--- Buff.lua's refresh: whether upgrading auraID on the unit to rankID (a rank of the list ranks) is worth asking for.
-- local ask = br.engines.cast:rankUpgradeWanted("player", 1126, 5232, { 1126, 5232, 6756 })
function cast:rankUpgradeWanted(thisUnit, auraID, rankID, ranks)
	local guid = br.game.UnitGUID(thisUnit)
	if guid == nil then return true end
	-- A GUID BR may not use (secret, in dungeons) can't be a key or be compared: the unit as asked stands in for it
	local plainGUID = br.functions.misc:canUseValue(guid)
	local who = plainGUID and guid or tostring(thisUnit)
	local key = who .. ":" .. auraID .. ":" .. rankID
	local entry = upgrades[key]
	local now = br.game.GetTime()
	if entry == nil or now - entry.seenAt > UPGRADE_FORGET then
		upgrades[key] = { askedAt = now, seenAt = now }
		return true
	end
	entry.seenAt = now
	if entry.stuck then return false end
	-- BR sent a rank of this buff at the unit since the ask, it has settled, and the lower rank is still there
	for _, id in ipairs(type(ranks) == "table" and ranks or { ranks }) do
		local sentAt = E.sentAt[id]
		local sentHere = plainGUID and E.sentTo[id] == guid or (not plainGUID and E.sentToUnit[id] == who)
		if sentAt and sentAt >= entry.askedAt and now - sentAt >= UPGRADE_SETTLE and sentHere then
			entry.stuck = true
			if br.debug.cast and br.debug.cast.noteUpgradeStuck then
				pcall(br.debug.cast.noteUpgradeStuck, br.debug.cast, thisUnit, auraID, rankID, id, now - sentAt, ranks)
			end
			return false
		end
	end
	return true
end

-- Remember which spell BR last sent and at whom, so UI errors can be pinned on it.
-- spell ID -> when BR last sent it: a refused spell BR didn't send lately is the player's own key press
E.sentAt = {}

E.sentTo = {} -- spell ID -> the GUID BR last sent it at
E.sentToUnit = {} -- spell ID -> the unit BR last sent it at, as asked (for a GUID BR may not use)

-- When BR last sent or used anything (a spell, a form, an item, a macro, auto attack). Every BR send marks it
-- just before the game call, so a UNIT_SPELLCAST_SENT the game fires during the call is known as BR's.
E.lastBotActionAt = nil
-- spell name -> when BR last sent it: a pre-cast's SENT comes at the queue's handover, maybe as another rank's ID
local sentNameAt = {}
local sentNameID = {} -- spell name -> the ID BR last sent it as (the rank that went out)

-- How long after BR sent a spell what the game says about it is still about BR's send (cast:isBotSend), by what
-- the game says: its UNIT_SPELLCAST_SENT (fired during the call, or at a pre-cast's handover), or a refusal (a
-- pre-cast refused at its handover, an on-next-swing attack failing at its swing). Later, it's the player's key press.
E.BOT_WINDOWS = { sent = 0.5, refused = 6 }

--- Marks a BR send or use about to go out (a spell, an item, auto attack); spellID (optional) is the spell it casts.
-- Call it just before the game call, so the game's UNIT_SPELLCAST_SENT during the call is known as BR's.
-- br.engines.cast:noteAction(spellID); br.game.UseItemByName(name, unit); br.engines.cast:noteActionSent()
function cast:noteAction(spellID) return E.noteBotAction(spellID) end

--- After a BR action that changes the player's cast state went out (an item use): the own-cast hold is asked again
function cast:noteActionSent() cast.actions = (cast.actions or 0) + 1 end

function E.noteBotAction(spellID)
	local now = br.game.GetTime()
	E.lastBotActionAt = now
	if spellID ~= nil then
		E.sentAt[spellID] = now
		local name = br.functions.spell:getName(spellID)
		if name ~= nil then sentNameAt[name], sentNameID[name] = now, spellID end
	end
end

--- True when what the game says about spellID now is about BR's own send, not the player's key press: BR sent that
--- spell (any rank) within the window named (E.BOT_WINDOWS: "sent", the default, for its UNIT_SPELLCAST_SENT;
--- "refused" for a refusal naming it). A SENT also counts as BR's when BR acted in this very frame (the game fires
--- SENT inside the call; a key press is handled apart from BR's tick).
-- if not br.engines.cast:isBotSend(spellID) then -- the player's own key press
function cast:isBotSend(spellID, window) return E.isBotSend(spellID, window) end

function E.isBotSend(spellID, window)
	local now = br.game.GetTime()
	window = window or "sent"
	if window == "sent" and E.lastBotActionAt == now then return true end
	if spellID == nil then return false end
	local span = assert(E.BOT_WINDOWS[window], "no such window")
	local sentAt = E.sentAt[spellID]
	if sentAt ~= nil and now - sentAt <= span then return true end
	local name = br.functions.spell:getName(spellID)
	sentAt = name ~= nil and sentNameAt[name] or nil
	return sentAt ~= nil and now - sentAt <= span
end

--- Debuffs that didn't take. Debuff.lua's refresh asks for a debuff of yours whenever it isn't on the unit; on a unit
--- it can't show on (immune, another player's stronger effect, the debuff limit) that is every time there is power
--- for it. BR's own cast of the same name that went off and left no debuff on the unit it was sent at (or, sent at
--- yourself or at no unit, on a unit asked about) counts a miss for that unit; the debuff seen there clears the
--- count. One or two misses are dodges, parries and resists, recast at once. From DEBUFF_MISSES in a row the debuff
--- isn't asked for on that unit until DEBUFF_HOLD after the last such cast; then it is tried once more. Only a
--- debuff named as its spell (Rake, Moonfire, Demoralizing Roar) is followed: no list says which spell puts which
--- debuff on.
local DEBUFF_SETTLE, DEBUFF_MISSES, DEBUFF_HOLD = 0.6, 3, 30
local untaken = {} -- debuff spell ID -> { [unit GUID] = { misses, castAt } }
local untakenSweepAt = 0

--- Debuff.lua's refresh: whether your debuff debuffID is worth asking for on thisUnit; present says it is there now.
-- if not br.engines.cast:debuffTakes(thisUnit, debuffID, remain > 0) then return false end
function cast:debuffTakes(thisUnit, debuffID, present)
	local byUnit = untaken[debuffID]
	if present and byUnit == nil then return true end -- nearly every ask: nothing kept for this debuff
	local misc = br.functions.misc
	local guid = br.game.UnitGUID(thisUnit)
	if guid == nil or not misc:canUseValue(guid) then return true end
	if present then
		byUnit[guid] = nil
		return true
	end
	local name = br.functions.spell:getName(debuffID)
	local sentID = name and sentNameID[name]
	if sentID == nil then return true end
	local now = br.game.GetTime()
	local entry = byUnit and byUnit[guid]
	-- BR's latest send of it that went off (the success follows the send), and has had time to show
	local sentAt, castAt, sentTo = E.sentAt[sentID], cast:getLastCastTime(sentID), E.sentTo[sentID]
	local wentOff = sentAt ~= nil and castAt >= sentAt and castAt - sentAt <= E.BOT_WINDOWS.refused
	local aimedHere = sentTo == nil or (misc:canUseValue(sentTo) and (sentTo == guid or sentTo == br.game.UnitGUID("player")))
	if wentOff and aimedHere and now - castAt >= DEBUFF_SETTLE and (entry == nil or entry.castAt ~= castAt) then
		if byUnit == nil then
			byUnit = {}
			untaken[debuffID] = byUnit
		end
		entry = entry or { misses = 0 }
		byUnit[guid] = entry
		entry.misses, entry.castAt = entry.misses + 1, castAt
		if entry.misses >= DEBUFF_MISSES and br.debug.cast and br.debug.cast.noteUntaken then
			pcall(br.debug.cast.noteUntaken, br.debug.cast, thisUnit, name, entry.misses, DEBUFF_HOLD)
		end
		-- units long gone go here (a miss is rare), so a debuff with nothing kept is back on the short path
		if now >= untakenSweepAt then
			untakenSweepAt = now + DEBUFF_HOLD
			for id, units in pairs(untaken) do
				for unitGUID, kept in pairs(units) do
					if now - kept.castAt > 2 * DEBUFF_HOLD then units[unitGUID] = nil end
				end
				if next(units) == nil then untaken[id] = nil end
			end
		end
	end
	return not (entry ~= nil and entry.misses >= DEBUFF_MISSES and now - entry.castAt < DEBUFF_HOLD)
end

-- BR's last send with a cast time, and when: "Can't do that while moving" is about that one, not the
-- instant BR may have sent after it in the same tick (2026-11-07 Forever: War Stomp's error landed on the
-- Maul and Swipe sent next, so War Stomp went out 10 times while the player moved)
E.lastTimedSend, E.lastTimedSendAt = nil, nil

-- The record before the latest recordBotCast, so a send the game threw on can be taken back (E.undoBotCast)
local beforeSend = {}

-- rankID: the rank actually sent, when lower than spellID (a target too low level for your best rank)
function E.recordBotCast(spellID, thisUnit, rankID)
	local b = beforeSend
	b.spellID, b.sentAt, b.sentTo, b.sentToUnit = spellID, E.sentAt[spellID], E.sentTo[spellID], E.sentToUnit[spellID]
	b.timedSend, b.timedSendAt = E.lastTimedSend, E.lastTimedSendAt
	b.going, b.spell, b.unit, b.guid, b.at = lastSend.going, lastSend.spellID, lastSend.unit, lastSend.guid, lastSend.at
	E.noteBotAction(spellID)
	if br.engines.cast:getCastTime(spellID) > 0 then
		E.lastTimedSend, E.lastTimedSendAt = spellID, br.game.GetTime()
	end
	lastSend.going, lastSend.spellID, lastSend.unit = true, spellID, thisUnit
	lastSend.guid, lastSend.at = br.game.UnitGUID(thisUnit), br.game.GetTime()
	lastSend.rankID = rankID or spellID
	E.sentTo[spellID] = lastSend.guid
	E.sentToUnit[spellID] = tostring(thisUnit)
	-- a weapon imbue: the hands' enchants now, to see where it lands (Functions/Item.lua)
	br.functions.item:noteImbueSent(spellID)
end

--- The send recordBotCast was made for threw (Dispatch's SEND ERROR): nothing went out, so the record goes back to
-- what it was. Otherwise the failed send reads as BR's last cast: proof for the rank-upgrade guard, the spell a
-- "while moving" error is pinned on, the bleed watcher's send and auto attack's round-trip wait.
function E.undoBotCast(spellID)
	local b = beforeSend
	if b.spellID ~= spellID then return end
	E.sentAt[spellID], E.sentTo[spellID], E.sentToUnit[spellID] = b.sentAt, b.sentTo, b.sentToUnit
	E.lastTimedSend, E.lastTimedSendAt = b.timedSend, b.timedSendAt
	lastSend.going, lastSend.spellID, lastSend.unit, lastSend.guid, lastSend.at = b.going, b.spell, b.unit, b.guid, b.at
	b.spellID = nil
end

local function errorText(globalName, fallback)
	local text = br.game[globalName]
	if type(text) == "string" and text ~= "" then return text end
	return fallback
end

-- Errors from the auto-attack swing, not from a spell: "You are facing the wrong way!" fires while
-- auto attack is on and the target is behind you, whatever BR last cast (Demoralizing Roar, a heal).
local function isSwingError(message)
	return message == errorText("ERR_BADATTACKFACING", "You are facing the wrong way!")
end

local function rejectionKindForError(message)
	if message == errorText("SPELL_FAILED_AURA_BOUNCED", "A more powerful spell is already active.") then return "aura" end
	if message == errorText("SPELL_FAILED_LINE_OF_SIGHT", "Target not in line of sight") then return "los" end
	if message == errorText("SPELL_FAILED_UNIT_NOT_INFRONT", "Target needs to be in front of you.")
		or message == errorText("SPELL_FAILED_NOT_INFRONT", "You must be in front of your target.")
	then
		return "facing"
	end
	if message == errorText("SPELL_FAILED_NOT_BEHIND", "You must be behind your target.") then return "behind" end
	if message == errorText("SPELL_FAILED_MOVING", "Can't do that while moving") then return "moving" end
	if message == errorText("SPELL_FAILED_ONLY_OUTDOORS", "Can only use outside") then return "outdoors" end
	if message == errorText("SPELL_FAILED_STUNNED", "Can't do that while stunned") then return "stunned" end
	if message == errorText("SPELL_FAILED_LOWLEVEL", "Target is too low level") then return "lowlevel" end
	if message == errorText("SPELL_FAILED_OUT_OF_RANGE", "Out of range.")
		or message == errorText("ERR_OUT_OF_RANGE", "Out of range.")
	then
		return "range"
	end
	return nil
end

-- "Not enough <power>" errors and the power type each is about (Enum.PowerType)
local POWER_ERRORS = {
	{ "ERR_OUT_OF_MANA", "Not enough mana", 0 },
	{ "ERR_OUT_OF_RAGE", "Not enough rage", 1 },
	{ "ERR_OUT_OF_FOCUS", "Not enough focus", 2 },
	{ "ERR_OUT_OF_ENERGY", "Not enough energy", 3 },
	{ "ERR_OUT_OF_RUNIC_POWER", "Not enough runic power", 6 },
}
local function powerTypeForError(message)
	for i = 1, #POWER_ERRORS do
		local entry = POWER_ERRORS[i]
		if message == errorText(entry[1], entry[2]) then return entry[3] end
	end
	return nil
end

-- The "power" refusals: spell name -> { type = power type, power = the player's power at the refusal (nil when it
-- couldn't be read), at = when }. By name, so every rank of the spell waits.
local POWER_HOLD_MAX, POWER_HOLD_UNREAD = 30, 2
E.powerRefusals = {}

local function readablePower(powerType)
	local power = br.game.UnitPower("player", powerType)
	if type(power) == "number" and br.functions.misc:canUseValue(power) then return power end
	return nil
end

-- The game turned BR's send of a spell away for power (the error arrives a frame before the spell-failed
-- event that names the spell, so this runs a frame later, like the refusal report)
local function notePowerRefusal(powerType, errorAt)
	local spellID, failedAt = cast:getLastFailure()
	if not (spellID and failedAt and math.abs(failedAt - errorAt) <= 0.1) then return end
	if not E.isBotSend(spellID, "refused") then return end -- the player's own key press
	local name = br.functions.spell:getName(spellID)
	if not name then return end
	local power = readablePower(powerType)
	E.powerRefusals[name] = { type = powerType, power = power, at = br.game.GetTime() }
	if br.debug.cast then br.debug.cast:notePowerRefusal(spellID, powerType, power) end
end

-- Why spellID waits on an earlier "Not enough <power>" from the game, or nil once that power has risen above
-- the level it was refused at
function E.powerRefusedDetail(spellID)
	if next(E.powerRefusals) == nil then return nil end
	local name = br.functions.spell:getName(spellID)
	local was = name and E.powerRefusals[name]
	if not was then return nil end
	local age = br.game.GetTime() - was.at
	local power = readablePower(was.type)
	local held
	if was.power == nil or power == nil then
		held = age < POWER_HOLD_UNREAD
	else
		held = age < POWER_HOLD_MAX and power <= was.power
	end
	if not held then
		E.powerRefusals[name] = nil
		return nil
	end
	if was.power == nil or power == nil then
		return string.format("the game said not enough power %.1fs ago (power unreadable)", age)
	end
	return string.format("the game said not enough power at %d, %.1fs ago: power %d", was.power, age, power)
end

E.castTimers = nil -- per-spell cast throttle; created on first createCastFunction call

-- Game refusals that contradict a check BR made before sending (range, sight, facing, behind): BR
-- said yes, the game said no. Expected and handled, but each one points at a gap in BR's own check,
-- so they stay in chat (a Vale Moth bolt at 29.9 yd found the moving-target range gap, 2026-10-26)
local MISMATCH_KINDS = { range = true, los = true, facing = true, behind = true }

-- Why a game refusal is expected (the fight caused it, or BR already handles it), or nil when it
-- points at a problem worth seeing. Unknown messages count as problems, so nothing new is hidden.
-- Second return: true when it contradicts BR's own pre-send check (MISMATCH_KINDS).
function E.expectedRefusal(message, castGUID)
	local kind = rejectionKindForError(message)
	local mismatch = MISMATCH_KINDS[kind] == true
	if kind == "aura" then return "a stronger aura is active; BR leaves the spell until it ends" end
	if kind == "los" then return "out of sight; BR waits until the unit is back in view", mismatch end
	if kind == "facing" then return "not facing; BR turns to other units meanwhile", mismatch end
	if kind == "behind" then return "not behind; BR uses attacks that work from the front meanwhile", mismatch end
	if kind == "range" then return "out of range", mismatch end
	if kind == "moving" then return "cast while moving; BR waits until you stop" end
	if kind == "stunned" then return "stunned; BR holds its casts for a second (Logs\\Cast.log STUNNED has your debuffs)" end
	-- The target died while the spell was on its way (2026-10-31: Earth Shock at a fleeing sprite)
	if message == errorText("SPELL_FAILED_TARGETS_DEAD", "Your target is dead") then return "the target died" end
	if message == errorText("SPELL_FAILED_INTERRUPTED", "Interrupted") then
		-- An on-next-swing attack is dropped when the target dies or changes, or auto attack stops
		local unit = castGUID and br.game.GetObjectWithGUID and br.game.GetObjectWithGUID(castGUID)
		if unit == nil or br.functions.unit:GetUnitIsDeadOrGhost(unit) then return "the target died" end
		-- A spell cast on yourself (War Stomp) never matches your target, so only another unit's cast can say this
		if castGUID ~= br.game.UnitGUID("player") and br.game.UnitGUID("target") ~= castGUID then return "the target changed" end
		return "interrupted by movement or the fight"
	end
	return nil
end

-- Called from the UI_ERROR_MESSAGE reader. Records the refusal against BR's most
-- recent cast and frees that spell's throttles so the rotation can use it on
-- another unit straight away.
function cast:handleCastError(message)
	if type(message) ~= "string" or isSwingError(message) then return end
	if not (lastSend.spellID and lastSend.guid and lastSend.at) then return end
	-- At Debug Level problems and up, show the game error behind a refused cast, so a cast that was sent but refused
	-- by the server (shapeshifted, no mana, ...) shows why instead of only "Casting". The error doesn't
	-- say which spell it's about; a spell-failed event naming one within a frame or two does (an
	-- on-next-swing Maul failing at the swing, after BR has cast something else), so the line waits a
	-- frame for it. Without one the error isn't about a cast at all (auto-loot's "There is no loot.",
	-- a profession, ...) and isn't reported.
	local errorAt = br.game.GetTime()
	local nearSend = (errorAt - lastSend.at) <= REJECT_ATTRIBUTION_WINDOW
	local notReady = message == errorText("SPELL_FAILED_NOT_READY", "Spell is not ready yet.")
		or message == errorText("ERR_SPELL_COOLDOWN", "Spell is not ready yet.")
	local report = nearSend and E.showRefusal("problem")
	if report or (nearSend and notReady and br.debug.cast) then
		local lastCastGUID = lastSend.guid
		br.game.C_Timer.After(0, function()
			local spellID, failedAt = cast:getLastFailure()
			if not (spellID and failedAt and math.abs(failedAt - errorAt) <= 0.1) then return end
			-- BR's, or the player's own key press (2026-11-05: the player's Entangling Roots refused "not ready" as
			-- BR's Wrath took the GCD 0.03 s before; both the chat line and Cast.log blamed BR)
			local mine = E.isBotSend(spellID, "refused")
			if notReady and br.debug.cast then br.debug.cast:noteNotReady(spellID, not mine) end
			if not report then return end
			local spellName = tostring(br.functions.spell:getName(spellID))
			if not mine then
				-- No send for it: neither BR's nor a key press (those have one), the game cast it by itself, as
				-- Track Humanoids after every Cat Form, and nothing comes of it: not reported
				local sentAt = cast:getLastSentTime(spellID)
				if not (sentAt ~= nil and errorAt - sentAt <= 1) then return end
				return br.log:systemDebug("[YOUR CAST] " .. spellName .. " — game said: " .. message
					.. " (BR had just sent " .. tostring(br.functions.spell:getName(lastSend.spellID)) .. ")")
			end
			local expected, mismatch = E.expectedRefusal(message, lastCastGUID)
			local kind = expected == nil and "problem" or mismatch and "mismatch" or "expected"
			if not E.showRefusal(kind) then return end
			local text = "[CAST FAIL][SERVER] " .. spellName .. " — game said: " .. message
			-- Expected and nothing BR could have known (the target died, a stronger aura): Gate.log
			if kind == "expected" then
				return E.writeGateLine(spellID, "SERVER", br.functions.misc:plainText(text .. " (expected: " .. expected .. ")"))
			end
			-- BR's own check allowed it and the game didn't: a gap in BR's check (range and behind have
			-- what BR saw in Cast.log)
			if kind == "mismatch" then
				local kindName = rejectionKindForError(message)
				return br.log:systemDebug("[BR vs GAME] " .. spellName .. ": BR's check allowed it, the game said \"" .. message .. "\""
					.. ((kindName == "range" or kindName == "behind") and " (Logs\\Cast.log has what BR saw)" or ""))
			end
			br.log:systemDebug(text)
		end)
	end
	local powerType = powerTypeForError(message)
	if powerType ~= nil then
		if nearSend then br.game.C_Timer.After(0, function() notePowerRefusal(powerType, errorAt) end) end
		return
	end
	local kind = rejectionKindForError(message)
	if not kind then return end
	-- Stunned is about the player, whoever's key press it was
	if kind == "stunned" then
		local now = br.game.GetTime()
		local fresh = stunRefusedAt == nil or now - stunRefusedAt > 2 * STUN_HOLD
		stunRefusedAt = now
		if fresh and br.debug.cast and br.debug.cast.noteStunned then pcall(br.debug.cast.noteStunned, br.debug.cast) end
		if lastSend.spellID then
			if E.castTimers then E.castTimers[lastSend.spellID] = nil end
			castIntentLocks[lastSend.spellID] = nil
		end
		return
	end
	-- A cast on yourself can't be out of sight, facing the wrong way or out of range: never mark the player (the
	-- error is your own key press: 2026-11-11, your Feral Charge's "Out of range" marked BR's Prowl on you)
	if (UNIT_WIDE_REJECT[kind] or kind == "range") and lastSend.guid == br.game.UnitGUID("player") then return end
	-- An error long after BR's send is about something else: your own key press (a lower-rank buff on a friend a
	-- minute later marked BR's last Rejuvenation as bounced)
	if (br.game.GetTime() - lastSend.at) > REJECT_ATTRIBUTION_WINDOW then return end
	local duration
	if kind == "aura" then
		local remaining = strongerAuraRemaining(lastSend.spellID, lastSend.guid)
		duration = remaining and math.max(REJECT_DURATION.aura, remaining) or nil
	end
	if kind == "range" and br.debug.cast then br.debug.cast:noteOutOfRange(lastSend.spellID, lastSend.guid) end
	if kind == "behind" then
		br.debug.cast:noteNotBehind(lastSend.spellID, lastSend.guid)
		local refusedUnit = br.game.GetObjectWithGUID and br.game.GetObjectWithGUID(lastSend.guid)
		local state = refusedUnit and behindState(refusedUnit) or nil
		if state and br.functions.unit:getFacing(refusedUnit, "player") == false then
			state.mistrusted = true
			duration = BEHIND_MISTRUST
		end
		behindAtRefusal[lastSend.guid] = state
	end
	-- Moving is about the player, not the unit: that spell waits on every unit. It's about BR's last send with a
	-- cast time (an instant can go out on the move), when there was one just now.
	local refused = lastSend.spellID
	if kind == "moving" then
		if E.lastTimedSend ~= nil and (br.game.GetTime() - E.lastTimedSendAt) <= REJECT_ATTRIBUTION_WINDOW then
			refused = E.lastTimedSend
		end
		cast:setRejected(kind, refused, br.game.UnitGUID("player"), duration)
	elseif kind == "outdoors" then
		cast:setRejected(kind, refused, br.game.UnitGUID("player"), duration)
	elseif kind == "lowlevel" then
		-- A lower rank is tried next (spell:rankForUnit); only with none left is the spell left on that unit
		local refusedUnit = br.game.GetObjectWithGUID and br.game.GetObjectWithGUID(lastSend.guid)
		local level = refusedUnit and br.game.UnitLevel(refusedUnit) or nil
		local sentRank = lastSend.rankID or refused
		if br.debug.cast then br.debug.cast:noteTooLowLevel(sentRank, refusedUnit) end
		if not br.functions.spell:noteTooLowLevel(sentRank, lastSend.guid, level) then
			cast:setRejected(kind, refused, lastSend.guid, duration)
			local key = rejectionKey(kind, refused, lastSend.guid)
			if key then levelAtRefusal[key] = level end
		end
	else
		cast:setRejected(kind, refused, lastSend.guid, duration)
	end
	if E.castTimers then E.castTimers[refused] = nil end
	castIntentLocks[refused] = nil
end

-- One visibility rule for every cast path: the player always passes; any other
-- unit, friend or enemy, needs line of sight and must not have just been refused
-- by the game for being out of it.
function E.isUnitVisible(thisUnit)
	if thisUnit == nil then return false end
	if br.functions.unit:GetUnitIsUnit(thisUnit, "player") then return true end
	if cast:isRejected("los", nil, thisUnit) then return false end
	return br.functions.misc:canSee(thisUnit)
end

-- Same rule for callers outside this module (target selection), so a unit the cast
-- gate would refuse is never picked as the target in the first place.
function cast:isUnitVisible(thisUnit)
	return E.isUnitVisible(thisUnit)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Pre-casting (spell queue window)
--
-- Near the end of a cast the client accepts the next spell and fires it the
-- moment the current cast ends. The rotation is paused for most of a cast and
-- re-runs, top to bottom, once the cast is inside the queue window; whatever
-- the profile ranks highest at that moment is pre-cast, which may be the same
-- spell again (Wrath -> Wrath) or something else (Moonfire needing a refresh).
-- One decision per cast: after pre-casting, the rotation waits for the current
-- cast to end, so a later, lower-priority line can't replace the queued spell.
-- ─────────────────────────────────────────────────────────────────────────────

-- Values that can't change within a frame (GetTime is fixed for the whole frame), read once per
-- frame instead of once per cast attempt. The live GCD isn't one: a cast earlier in the frame starts it.
local frameValues = {}
function E.getFrameValues()
	local now = br.game.GetTime()
	if frameValues.at ~= now then
		frameValues.at         = now
		frameValues.updateRate = br.core:getUpdateRate()
		frameValues.latency    = br.functions.misc:getHomeLatency()
		frameValues.gcdMax     = br.functions.spell:getGlobalCD(true)
	end
	return frameValues
end

local spellQueueWindow, spellQueueWindowReadAt = 0.4, nil
local SPELL_QUEUE_WINDOW_REFRESH = 5

-- The client's effective queue window in seconds. C_Spell.GetSpellQueueWindow
-- reports the value in effect (a CVar read may not be, on Forever).
local function getSpellQueueWindow()
	local now = br.game.GetTime()
	if spellQueueWindowReadAt == nil or now - spellQueueWindowReadAt > SPELL_QUEUE_WINDOW_REFRESH then
		spellQueueWindowReadAt = now
		local ms
		if br.game.C_Spell and br.game.C_Spell.GetSpellQueueWindow then
			ms = tonumber(br.game.C_Spell.GetSpellQueueWindow())
		elseif br.game.GetSpellQueueWindow then
			ms = tonumber(br.game.GetSpellQueueWindow())
		elseif br.game.C_CVar and br.game.C_CVar.GetCVar then
			ms = tonumber(br.game.C_CVar.GetCVar("SpellQueueWindow"))
		end
		if ms then spellQueueWindow = ms / 1000 end
	end
	return spellQueueWindow
end

-- How long before the current cast ends the rotation chooses (and pre-casts) the
-- next spell. As late as possible so the choice sees fresh debuff/resource state,
-- but wide enough that at least one rotation tick lands inside it, and never wider
-- than the client will actually queue.
function cast:getQueueWindow()
	local updateRate = E.getFrameValues().updateRate or 0.1
	return math.min(getSpellQueueWindow(), math.max(0.2, updateRate * 2))
end

E.queuedBehindCast = nil -- castID (or end time) of the cast we've pre-cast behind

function E.currentCastKey()
	local name, _, _, _, endTime, _, castID = br.game.UnitCastingInfo("player")
	if name == nil then return nil end
	return castID or endTime
end

-- True once the rotation has pre-cast its next spell behind this cast.
function cast:isQueuedBehind(castID, endTime)
	local key = castID or endTime
	return key ~= nil and key == E.queuedBehindCast
end

-- The player's current cast for E.followCast: its key, live end (ms) and spell ID; nil when not casting
function E.currentCastFacts()
	local name, _, _, _, endTime, _, castID, _, spellID = br.game.UnitCastingInfo("player")
	if name == nil then return nil end
	return castID or endTime, endTime, spellID
end

-- Something that happens at the end of a cast (a cost charged, a heal landing) follows that cast's live end, so
-- pushback moves it. entry: { spellID, untilTime, castKey (the cast it waits on), after (seconds more: a pre-cast's
-- own cast time), hold (the round trip after) }. A pre-cast waits on the cast it was sent behind; once that one is
-- over and its own cast is on, it follows its own (2026-11-05: Wrath pre-cast behind Wrath, pushed back, went
-- uncounted before its end and the Moonfire queued behind it came back "Not enough mana"). A spell sent before its
-- cast showed (on Forever the cast bar comes a round trip after the send) takes up that cast once it shows: its
-- promises otherwise ran out after the round trip, mid-cast (2026-11-11, a Healing Touch pushed back 6 times: a
-- Regrowth pre-cast behind it on its mana, and no mana left for Cat Form).
function E.followCast(entry, key, liveEnd, spellID)
	if key == nil then return end
	if entry.castKey == nil then
		if entry.swing or entry.after > 0 or spellID ~= entry.spellID then return end
		entry.castKey = key
	elseif entry.castKey ~= key and entry.after > 0 and spellID == entry.spellID then
		entry.castKey, entry.after = key, 0
	end
	if entry.castKey == key then
		entry.untilTime = math.max(entry.untilTime, liveEnd / 1000 + entry.after + entry.hold)
	end
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Power already promised to casts the client hasn't charged yet
--
-- A spell's cost leaves the player's power only when the server confirms it (an instant: a round
-- trip later), when its cast ends (cast-time spells, and spells pre-cast behind the current cast),
-- or when the swing lands (Maul, Heroic Strike and other on-next-swing attacks). Until then the
-- client still shows the power as available, so a second spell could be sent with power the first
-- one will take: Demoralizing Roar sent, then Maul queued on the same rage, then Maul failing at the
-- swing with "Not enough rage". Like a player keeping a tally, each send records its costs here
-- and the usability gate requires current power minus what's promised to cover the next spell.
-- ─────────────────────────────────────────────────────────────────────────────

E.promised = {} -- { spellID, type, amount, untilTime, swing, castKey, after, hold, send }
local promiseSends = 0 -- numbers each send's promises, so a failed send drops all of its costs together

-- Drop promises that have been charged (time passed, or the queued swing landed / dropped off). A cost charged
-- at a cast's end follows that cast through pushback (E.followCast).
local function prunePromised(now)
	local promised = E.promised
	local key, liveEnd, spellID = E.currentCastFacts()
	for i = #promised, 1, -1 do
		local entry = promised[i]
		E.followCast(entry, key, liveEnd, spellID)
		local done = now > entry.untilTime
			or (entry.swing and not (br.game.C_Spell.IsCurrentSpell(entry.spellID)))
		if done then table.remove(promised, i) end
	end
end

-- Record a sent spell's costs, charged by untilTime. swing: an on-next-swing attack, held until it lands.
-- castKey: the cast the cost is charged at the end of (after seconds later: a pre-cast's own cast time), hold:
-- the round trip after (see E.followCast).
function E.promiseCosts(spellID, untilTime, swing, castKey, after, hold)
	local costs = br.functions.power:getSpellCosts(spellID)
	if #costs == 0 then return end
	promiseSends = promiseSends + 1
	for i = 1, #costs do
		E.promised[#E.promised + 1] = { spellID = spellID, type = costs[i].type, amount = costs[i].amount,
			untilTime = untilTime, swing = swing, castKey = castKey, after = after or 0, hold = hold or 0,
			send = promiseSends }
	end
end

-- A send of spellID failed, so its costs won't be charged: drop the promises of the oldest send, or the newest
local function dropPromise(spellID, newest)
	local promised = E.promised
	local send
	for i = 1, #promised do
		local entry = promised[i]
		if entry.spellID == spellID and (send == nil or (newest and entry.send > send) or (not newest and entry.send < send)) then
			send = entry.send
		end
	end
	if send == nil then return end
	for i = #promised, 1, -1 do
		if promised[i].send == send then table.remove(promised, i) end
	end
end

-- Power of one type promised to casts other than spellID (all of them when spellID is nil; call after
-- prunePromised)
local function promisedPower(powerType, spellID)
	local promised = 0
	for _, entry in ipairs(E.promised) do
		if entry.type == powerType and entry.spellID ~= spellID then promised = promised + entry.amount end
	end
	return promised
end

-- Can the player pay for spellID after what earlier casts have been promised? Returns true, or
-- false and a description. Checked even with nothing promised: on Forever IsSpellUsable said a
-- Healing Touch was usable, no power flag, on 35 mana, and BR sent 10 spells the server turned away
-- "Not enough mana" in 2 s (2026-11-08 10:36, Druid-Forever on Veil)
function E.affordableAfterPromised(spellID)
	-- The game's own answer comes first: a cost BR reads wrong can't send it again on the same power
	local refused = E.powerRefusedDetail(spellID)
	if refused then return false, refused end
	if #E.promised > 0 then prunePromised(br.game.GetTime()) end
	local costs = br.functions.power:getSpellCosts(spellID)
	if #costs == 0 then return true end
	-- A spell's own promise is left out (it isn't another cast), except while the player is casting it:
	-- then the one asked for now is a second, pre-cast behind the first, and the first's cost is charged
	-- only when it ends (2026-10-26: a Lightning Bolt queued behind a Lightning Bolt on 21 mana came back
	-- "Not enough mana")
	local anyPromised = #E.promised > 0
	local exclude = anyPromised and not br.engines.cast:isCastingSpell(spellID, "player") and spellID or nil
	for i = 1, #costs do
		local cost = costs[i]
		local promised = anyPromised and promisedPower(cost.type, exclude) or 0
		local current = br.game.UnitPower("player", cost.type)
		if type(current) == "number" and br.functions.misc:canUseValue(current) and current - promised < cost.amount then
			if promised == 0 then
				return false, string.format("power %d, cost %d", br.functions.misc:plainNumber(current),
					br.functions.misc:plainNumber(cost.amount))
			end
			return false, string.format("power %d, %d promised to earlier casts, cost %d",
				br.functions.misc:plainNumber(current), br.functions.misc:plainNumber(promised),
				br.functions.misc:plainNumber(cost.amount))
		end
	end
	return true
end

--- Power of a type (Enum.PowerType) promised to casts BR has sent that the game hasn't charged yet: a
--- cast-time spell until it ends, an instant for a round trip, an on-next-swing attack until its swing.
-- local promisedMana = br.engines.cast:getPromisedPower(0)
function cast:getPromisedPower(powerType)
	if #E.promised == 0 then return 0 end
	prunePromised(br.game.GetTime())
	return promisedPower(powerType, nil)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Heals on their way
--
-- Like power, a heal BR sent shows in the unit's health only once it lands: at the end of its cast, or
-- of the cast it was pre-cast behind and then its own. Until then a heal or potion decided on health
-- alone was a second heal for the same gap (2026-11-01, TBC: Healing Wave pushed back to 4.7 s, then a
-- Healing Potion and a second Healing Wave sent 0.16 s before the first landed; 46% overhealed). Each
-- heal BR sends is kept here with the amount its rank heals for (spell:getHealAmount) until it lands,
-- fails, or the time it should have landed by passes.
-- ─────────────────────────────────────────────────────────────────────────────
E.promisedHeals = {} -- { spellID, guid, amount, untilTime, castKey, after, hold }

-- A heal that lands at the end of a cast (its own, or the one it was pre-cast behind and then its own) is on
-- its way until that cast's live end: pushback moves it (E.followCast; 2026-11-01: a Healing Wave pushed back
-- twice outlived its send-time deadline, and a potion and Gift of the Naaru went out 0.18 s before it landed).
local function pruneHeals(now)
	local heals = E.promisedHeals
	local key, liveEnd, spellID = E.currentCastFacts()
	for i = #heals, 1, -1 do
		local entry = heals[i]
		E.followCast(entry, key, liveEnd, spellID)
		if now > entry.untilTime then table.remove(heals, i) end
	end
end

-- Record a heal at a unit, on its way until untilTime. castKey: the cast it lands at the end of (after
-- seconds later: a pre-cast's own cast time), so pushback on that cast moves it; hold: the round trip after.
-- amount: what it heals for when the caller knows (an item); else what the rank heals for, nothing for a
-- spell that isn't a direct heal.
function E.promiseHeal(spellID, thisUnit, untilTime, castKey, after, hold, amount)
	amount = amount or br.functions.spell:getHealAmount(spellID)
	local guid = amount and br.game.UnitGUID(thisUnit)
	if guid == nil then return end
	E.promisedHeals[#E.promisedHeals + 1] = { spellID = spellID, guid = guid, amount = amount, untilTime = untilTime,
		castKey = castKey, after = after or 0, hold = hold or 0 }
end

--- A healing item used on a unit (the Healthstone/Potion module): its heal is on its way for a round trip,
--- or until the combat log shows it (its use spell's SPELL_HEAL). The amount is what that spell was seen to
--- heal for, else its tooltip's "<low> to <high>"; nothing when neither is known.
-- br.engines.cast:noteHealingItemUsed(healPot, "player")
function cast:noteHealingItemUsed(itemID, thisUnit)
	if br.debug.cast then br.debug.cast:noteHealItem(itemID, thisUnit or "player") end
	local _, spellID = br.game.C_Item.GetItemSpell(itemID)
	if spellID == nil then return end
	local amount = br.functions.spell:getRankAmount(spellID)
	if amount == nil then return end
	local hold = br.functions.misc:getRoundTripHold()
	E.promiseHeal(spellID, thisUnit or "player", br.game.GetTime() + hold, nil, 0, hold, amount)
end

-- Drop one promise of spellID: the oldest (at guid, when given), or the newest
local function dropHeal(spellID, guid, newest)
	local heals = E.promisedHeals
	local first, last, step = 1, #heals, 1
	if newest then first, last, step = #heals, 1, -1 end
	for i = first, last, step do
		local entry = heals[i]
		if entry.spellID == spellID and (guid == nil or entry.guid == guid) then
			table.remove(heals, i)
			return
		end
	end
end

--- The player's heal landed on destGUID (combat log SPELL_HEAL): the unit's health has it now.
function cast:noteHealLanded(spellID, destGUID)
	if #E.promisedHeals > 0 then dropHeal(spellID, destGUID) end
end

--- The player's cast of spellID failed or was interrupted (Readers/common.lua): its heal isn't on its way and
--- its cost won't be charged. A quiet failure is a send the game turned away while another cast was on (the
--- newest, pre-cast one); any other, the cast going.
function cast:noteCastFailed(spellID, quiet)
	if #E.promisedHeals > 0 then dropHeal(spellID, nil, quiet) end
	if #E.promised > 0 then dropPromise(spellID, quiet) end
end

--- Health BR's heals on their way to the unit will add (0 when none): sent, not landed yet.
-- local coming = br.engines.cast:getHealsOnTheirWay("player")
function cast:getHealsOnTheirWay(thisUnit)
	if #E.promisedHeals == 0 then return 0 end
	pruneHeals(br.game.GetTime())
	local guid = br.game.UnitGUID(thisUnit)
	local total = 0
	for _, entry in ipairs(E.promisedHeals) do
		if entry.guid == guid then total = total + entry.amount end
	end
	return total
end

-- ─────────────────────────────────────────────────────────────────────────────
-- SECTION: Mana kept to shift back into a form left in combat
--
-- Leaving a form to cast (unit.cancelFormFor) is only worth it with the mana to shift back. That is
-- checked when the form is left, but once out of form further casts (another heal) could spend that
-- mana and strand the player in Caster Form (2026-10-12, Druid-Forever). So while a shift back is
-- owed, every other mana cast leaves the form's cost: the spell the form was left for (already
-- budgeted, or an emergency) and the form spell itself may use it. Owed until a form is up again
-- or combat ends.
-- ─────────────────────────────────────────────────────────────────────────────
E.reshift = nil -- { formSpellID, formName, forName }: the form to shift back into, the spell it was left for

-- unit.cancelFormFor calls this when it leaves a form in combat to cast forSpellID
function cast:setReshiftOwed(formSpellID, forSpellID)
	if formSpellID == nil or not br.game.UnitAffectingCombat("player") then return end
	E.reshift = { formSpellID = formSpellID, formName = br.functions.spell:getName(formSpellID),
		forName = forSpellID and br.functions.spell:getName(forSpellID) }
end

-- The form a shift back is owed into (its spell ID), or nil; ends the debt once a form is up again
-- (not the one still on its way out) or combat is over.
function cast:getReshiftOwed()
	local owed = E.reshift
	if owed == nil then return nil end
	local backInForm = (br.game.GetShapeshiftForm() or 0) ~= 0 and not br.functions.unit:isFormCancelPending()
	if backInForm or not br.game.UnitAffectingCombat("player") then
		E.reshift = nil
		return nil
	end
	return owed.formSpellID
end

-- A sent spell: the one the form was left for has had its turn
function E.noteReshiftSpellSent(spellName)
	if E.reshift and E.reshift.forName ~= nil and spellName == E.reshift.forName then E.reshift.forName = nil end
end

-- Can the player pay for spellID's mana and still shift back into the form left? Returns true, or
-- false and a description. Free when no shift back is owed (the usual case).
function E.affordableWithReshift(spellID, spellName)
	if E.reshift == nil or cast:getReshiftOwed() == nil then return true end
	local owed = E.reshift
	if spellID == owed.formSpellID or spellName == owed.formName or spellName == owed.forName then return true end
	local power = br.functions.power
	local cost = power:getManaCostFromRef(spellID, false)
	local reserve = power:getManaCostFromRef(owed.formSpellID, false)
	if cost <= 0 or reserve <= 0 then return true end
	local current = br.game.UnitPower("player", 0)
	if type(current) ~= "number" or not br.functions.misc:canUseValue(current) then return true end
	prunePromised(br.game.GetTime())
	local promised = promisedPower(0, spellID)
	if current - promised - reserve >= cost then return true end
	local plain = function(v) return br.functions.misc:plainNumber(v) end
	return false, string.format("mana %d, %d kept to shift back into %s, cost %d", plain(current - promised),
		plain(reserve), br.functions.misc:plainText(tostring(owed.formName)), plain(cost))
end

-- What a refusal shows at which Debug Level (Bot Options > Debug Options, misc:debugAt) is below
-- (E.showRefusal). At trace, routine refusals are written to Gate.log.
function E.traceOn()
	return br.functions.misc ~= nil and br.functions.misc:debugAt("trace")
end
-- Whether to show a refusal of this kind at the Debug Level:
--   "problem"   worth fixing (no mana, wrong form, ...): problems and up, in chat
--   "mismatch"  BR's own check allowed what the game refused: developer and up, in chat
--   "expected"  the cast system or the fight handled it (out of range, the target died): trace, Gate.log
local SHOWN_FROM = { problem = "problems", mismatch = "developer", expected = "trace" }
function E.showRefusal(kind)
	return br.functions.misc ~= nil and br.functions.misc:debugAt(SHOWN_FROM[kind])
end

function E.setCastIntentLock(spellID, duration)
	if spellID == nil then return end
	if duration == nil then duration = 0.15 end
	castIntentLocks[spellID] = br.game.GetTime() + duration
end

function E.isCastIntentLocked(spellID)
	if spellID == nil then return false end
	return castIntentLocks[spellID] ~= nil and br.game.GetTime() < castIntentLocks[spellID]
end

-- Time left on the player's cast or channel of spellID (0 when it isn't being cast), and
-- whether that's a channel.
local function sameSpellCastRemain(spellID)
	local _, _, _, _, castEndTime, _, _, _, castingSpellID = br.game.UnitCastingInfo("player")
	if castingSpellID == spellID and castEndTime and castEndTime > 0 then
		return math.max(0, (castEndTime / 1000) - br.game.GetTime()), false
	end
	local _, _, _, _, channelEndTime, _, _, channelingSpellID = br.game.UnitChannelInfo("player")
	if channelingSpellID ~= nil and channelingSpellID == spellID then
		local remain = (channelEndTime and channelEndTime > 0) and math.max(0, (channelEndTime / 1000) - br.game.GetTime()) or 0
		return remain, true
	end
	return 0, false
end

function E.getSameSpellCastRemain(spellID)
	return (sameSpellCastRemain(spellID))
end

-- True while the player is casting spellID with more than the queue window left.
-- Inside the window the same spell may be pre-cast behind itself (Wrath -> Wrath).
-- Channels are excluded: they're never pre-cast behind themselves.
function E.isCastingOutsideQueueWindow(spellID)
	local remain, isChannel = sameSpellCastRemain(spellID)
	if isChannel then return true end
	return remain > cast:getQueueWindow()
end

function E.takeCastStartSnapshot(spellID)
	local spellCdBefore = 0
	if br.functions.spell and br.functions.spell.getSpellCD then
		spellCdBefore = br.functions.spell:getSpellCD(spellID) or 0
	end
	local currentSpellBefore = br.game.C_Spell.IsCurrentSpell(spellID) == true
	local buffBefore = false
	if br.functions.aura and br.functions.aura.UnitBuffID then
		buffBefore = br.functions.aura:UnitBuffID("player", spellID) ~= nil
	end
	return {
		timeNow = br.game.GetTime(),
		gcdBefore = br.functions.spell:getGlobalCD(),
		castingBefore = br.game.UnitCastingInfo("player") ~= nil,
		channelingBefore = br.game.UnitChannelInfo("player") ~= nil,
		prevLastCastTime = cast:getLastCastTime(spellID),
		spellCdBefore = spellCdBefore,
		currentSpellBefore = currentSpellBefore,
		buffBefore = buffBefore,
	}
end

-- verifyCastStarted: two-stage synchronous cast confirmation.
--
-- Stage 1 (immediate, synchronous): Checks snapshot deltas that update in the same
-- frame the cast fires — GCD tick, UnitCastingInfo/UnitChannelInfo starting a new cast,
-- spell cooldown appearing, IsCurrentSpell toggling, or a self-buff appearing.
-- Any of these signals confirms success without waiting for events.
--
-- Stage 2 (deferred event fallback): If no synchronous signal is observed but
-- the spell's last cast time (History.lua, from UNIT_SPELLCAST_SUCCEEDED) moved,
-- that event-driven confirmation is accepted as success on the next check.
--
-- 'inconclusive' is returned when no signal has arrived in either stage yet.
-- The caller should throttle retries but not emit a CAST_FAILED message.
function E.verifyCastStarted(spellID, snapshot, expectedSpellName)
	expectedSpellName = expectedSpellName or br.functions.spell:getName(spellID)
	local gcdAfter = br.functions.spell:getGlobalCD()
	local castNameAfter, _, _, _, _, _, _, _, castSpellIdAfter = br.game.UnitCastingInfo("player")
	local channelNameAfter, _, _, _, _, _, _, channelSpellIdAfter = br.game.UnitChannelInfo("player") -- its 8th value
	local castingAfter = castNameAfter ~= nil
	local channelingAfter = channelNameAfter ~= nil
	local spellCdAfter = (br.functions.spell and br.functions.spell.getSpellCD) and (br.functions.spell:getSpellCD(spellID) or 0) or 0
	local currentSpellAfter = br.game.C_Spell.IsCurrentSpell(spellID) == true
	local buffAfter = (br.functions.aura and br.functions.aura.UnitBuffID) and (br.functions.aura:UnitBuffID("player", spellID) ~= nil) or false
	local failedAt = cast:getLastFailedTime(spellID) or 0
	local recentlyFailed = failedAt ~= 0 and (br.game.GetTime() - failedAt) < 0.20

	local startedNewCast = castingAfter and not snapshot.castingBefore
	local startedNewChannel = channelingAfter and not snapshot.channelingBefore
	local startedAnyNew = startedNewCast or startedNewChannel

	local function matchesExpected(observedName, observedSpellId)
		if observedSpellId ~= nil and observedSpellId ~= 0 then
			return observedSpellId == spellID
		end
		if observedName ~= nil and expectedSpellName ~= nil then
			return observedName == expectedSpellName
		end
		return true -- Can't determine; don't block.
	end

	local observedName = startedNewCast and castNameAfter or (startedNewChannel and channelNameAfter or nil)
	local observedSpellId = startedNewCast and castSpellIdAfter or (startedNewChannel and channelSpellIdAfter or nil)
	local spellMatches = (not startedAnyNew) or matchesExpected(observedName, observedSpellId)

	local cooldownStarted = spellCdAfter > (snapshot.spellCdBefore or 0)
	local buffGained = buffAfter and not (snapshot.buffBefore == true)
	local currentSpellChangedOn = currentSpellAfter and not (snapshot.currentSpellBefore == true)
	local currentSpellAlreadyOn = (spellID == br.functions.spell:getHighestSpellID("autoAttack")) and currentSpellAfter
	local startedOffGcdEffect = cooldownStarted or buffGained or currentSpellChangedOn or currentSpellAlreadyOn

	local castSucceeded = (gcdAfter > snapshot.gcdBefore) or startedAnyNew or startedOffGcdEffect
	if startedAnyNew and not spellMatches then
		castSucceeded = false
	end

	local newLastCastTime = cast:getLastCastTime(spellID)
	if not castSucceeded and newLastCastTime and newLastCastTime ~= 0 and newLastCastTime ~= snapshot.prevLastCastTime and (br.game.GetTime() - newLastCastTime) < 1 then
		castSucceeded = true
	end

	local noObservableSignals = (gcdAfter == snapshot.gcdBefore)
		and (not startedAnyNew)
		and (not startedOffGcdEffect)
		and ((newLastCastTime or 0) == (snapshot.prevLastCastTime or 0))
		and (spellCdAfter == (snapshot.spellCdBefore or 0))
		and (buffAfter == (snapshot.buffBefore == true))
		and (currentSpellAfter == (snapshot.currentSpellBefore == true))

	if not castSucceeded and recentlyFailed then
		castSucceeded = false
	end

	local inconclusive = (not castSucceeded) and (not recentlyFailed) and noObservableSignals

	return castSucceeded, {
		gcdAfter = gcdAfter,
		castingAfter = castingAfter,
		channelingAfter = channelingAfter,
		startedNewCast = startedNewCast,
		startedNewChannel = startedNewChannel,
		spellMatches = spellMatches,
		castNameAfter = castNameAfter,
		castSpellIdAfter = castSpellIdAfter,
		channelNameAfter = channelNameAfter,
		channelSpellIdAfter = channelSpellIdAfter,
		newLastCastTime = newLastCastTime,
		spellCdBefore = snapshot.spellCdBefore,
		spellCdAfter = spellCdAfter,
		currentSpellBefore = snapshot.currentSpellBefore,
		currentSpellAfter = currentSpellAfter,
		buffBefore = snapshot.buffBefore,
		buffAfter = buffAfter,
		cooldownStarted = cooldownStarted,
		buffGained = buffGained,
		currentSpellChangedOn = currentSpellChangedOn,
		currentSpellAlreadyOn = currentSpellAlreadyOn,
		recentlyFailed = recentlyFailed,
		failedAt = failedAt,
		inconclusive = inconclusive,
		noObservableSignals = noObservableSignals,
	}
end

