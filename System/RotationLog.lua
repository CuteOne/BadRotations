local _, br = ...
---------------------------------------------------------------------------------------------------
-- Rotation Log
---------------------------------------------------------------------------------------------------
-- What the rotation cast, from where in the profile, and what the game answered:
--   Announcements  every spell BR sends is a Profile Debug line at the end of the rotation tick,
--                  named by where the profile asked for it ("Casting Faerie Fire (Combat 1059)"),
--                  so two calls of the same spell can be told apart without a ui.debug line. When
--                  the profile says it itself with ui.debug("Casting ...") in the same tick, its
--                  line is the announcement ("Casting Faerie Fire [Filler]").
--   Rows           once the game answers (the cast succeeded, failed, was interrupted, or nothing
--                  came within ANSWER_WAIT), a row goes to Rotation.log and to the Rotation Log
--                  window (Bot Options > Debug Options). Spells the player casts are rows too.
--   Refusals       a spell the cast system refused when the profile cast it is a row (Gates.lua
--                  recordRefusal; "not yet" reasons like cooldowns and the GCD are left out). The
--                  same refusal shows once, until that spell is sent or refused for another reason.
--                  cast.able only asks, so its refusals aren't rows: a fight's summary lists the
--                  spells it turned away that the fight never sent ("checked only").
--   Fights         a divider when combat starts, and when it ends (ANSWER_WAIT later, so the last
--                  casts are answered) one with its length and what came of the fight's casts,
--                  then a line per spell and call site: sent, results, failure and refusal reasons.
br.log.rotation = br.log.rotation or {}
local rotation = br.log.rotation
local log = br.log

local ANSWER_WAIT = 3    -- seconds after a send (or after its cast ends) before a row says "no answer"
local ERROR_WAIT = 0.5   -- a red error this soon before a failed cast is its reason
local WINDOW_ROWS = 300  -- rows the window keeps

local GetTime, wipe, tremove = br.game.GetTime, br.game.wipe, table.remove
local rowLine = log:file("Rotation.log", 6000) -- 2000 filled in an hour of play (2026-11-07)

---------------------------------------------------------------------------------------------------
-- Where in the profile: function ranges per profile file
---------------------------------------------------------------------------------------------------
local sources = {} -- chunk name (the file name the loader gives loadstring) -> { {first, last, name} }

-- A line that starts a function, and the name to show for it
local function functionName(line)
	return line:match("^%s*actionList%.([%w_]+)%s*=%s*function")
		or line:match('^%s*actionList%[%s*"([^"]+)"%s*%]%s*=%s*function')
		or line:match("^%s*local%s+function%s+([%w_]+)")
		or line:match("^%s*function%s+([%w_.:]+)%s*%(")
		or line:match("^%s*local%s+([%w_]+)%s*=%s*function")
end

--- Indexes a profile file's functions (ProfileLoader, as it loads the file). A function runs from
-- its first line to the "end" at the same indent, as BR's profiles are written.
function rotation:registerSource(chunkName, text)
	if type(chunkName) ~= "string" or type(text) ~= "string" then return end
	local ranges, open, n = {}, {}, 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		n = n + 1
		line = line:gsub("\r$", "")
		local name = functionName(line)
		if name then
			-- one-line functions end on their own line
			if line:find("%f[%w]end[%s%),;]*$") and not line:find("function%s*%(.*%)%s*$") then
				ranges[#ranges + 1] = { first = n, last = n, name = name }
			else
				open[#open + 1] = { first = n, indent = line:match("^(%s*)"), name = name }
			end
		elseif #open > 0 then
			local indent = line:match("^(%s*)end%f[%W]")
			if indent ~= nil and indent == open[#open].indent then
				local range = tremove(open)
				range.last = n
				ranges[#ranges + 1] = range
			end
		end
	end
	sources[chunkName] = ranges
end

-- The innermost indexed function holding a line
local function enclosing(chunkName, lineNumber)
	local best
	for _, range in ipairs(sources[chunkName] or {}) do
		if range.first <= lineNumber and lineNumber <= range.last and (best == nil or range.first > best.first) then
			best = range
		end
	end
	return best and best.name
end

--- Where the profile asked for what is running now: up to the two nearest profile frames,
-- outermost first ("CasterForm 890 › casterCast 233"), or nil outside a profile.
function rotation.site()
	local frames = {}
	for level = 3, 40 do
		local _, location = pcall(error, "", level)
		local chunk, lineNumber = tostring(location):match('^%[string "(.-)"%]:(%d+):')
		if chunk and sources[chunk] then
			lineNumber = tonumber(lineNumber)
			frames[#frames + 1] = (enclosing(chunk, lineNumber) or chunk) .. " " .. lineNumber
			if #frames == 2 then break end
		end
	end
	if #frames == 0 then return nil end
	if #frames == 2 then return frames[2] .. " › " .. frames[1] end
	return frames[1]
end

---------------------------------------------------------------------------------------------------
-- Sends and answers
---------------------------------------------------------------------------------------------------
local pending = {}  -- sends this tick, not yet announced
local awaiting = {} -- sends waiting for the game's answer
local sent = 0      -- sends this session (the row number)
local announcing = false
local lastError, lastErrorAt = nil, 0
local refusedShown = {} -- spell ID -> { reason, name } of its last refusal row
local fight, fights = nil, 0 -- the fight going on (or just ended, until its summary), and how many so far

-- Counts a fight's casts: "sent" (BR's sends) and the results ("done", "failed", ...), for the
-- fight and, for BR's own rows, per spell and call site with the reasons given (why: the text after
-- "failed: ", or a refusal's reason)
local function tally(entryFight, key, entry, why)
	if entryFight == nil then return end
	entryFight[key] = (entryFight[key] or 0) + 1
	if entry == nil or not (entry.n or entry.who) then return end
	local siteKey = entry.name .. "|" .. (entry.site or "")
	local site = entryFight.sites[siteKey]
	if site == nil then
		site = { name = entry.name, site = entry.site, order = #entryFight.siteOrder + 1, why = {} }
		entryFight.sites[siteKey] = site
		entryFight.siteOrder[site.order] = site
	end
	site[key] = (site[key] or 0) + 1
	if why then
		local list = site.why[key] or {}
		site.why[key] = list
		for _, seen in ipairs(list) do if seen == why then return end end
		list[#list + 1] = why
	end
end

local function unitName(unit)
	if unit == nil then return nil end
	log:notePlayer(unit) -- a player's name becomes a stand-in in Rotation.log
	local name = br.game.UnitName(unit)
	return name and log.printable(name) or tostring(unit)
end

local function combatTime()
	local combat = br.functions and br.functions.combat
	return combat and combat.getCombatTime and combat:getCombatTime() or 0
end

-- The unit's GUID, or its handle where the game keeps the GUID secret (both unique while the unit lives)
local function unitID(unit)
	local guid = br.game.UnitGUID(unit)
	if guid ~= nil and br.functions.misc:canUseValue(guid) then return guid end
	return tostring(unit)
end

-- Combo points at the send: on the unit (power:getPower, the holder read) and in all. nil for classes without them.
local function comboNote(unit)
	local max = br.game.UnitPowerMax("player", 4)
	if not br.functions.misc:canUseValue(max) or max == 0 then return nil end
	local on, all = br.functions.power:getPower(unit, 4), br.game.UnitPower("player", 4)
	if not (br.functions.misc:canUseValue(on) and br.functions.misc:canUseValue(all)) then return nil end
	return ("CP %d/%d"):format(on, all)
end

--- A spell BR just sent (System/Engines/Cast/Helpers.lua; Dispatch.lua for pet abilities).
-- spellID is nil for a send by name. how: the way it was sent when that isn't the usual one
-- ("by ID", "by name with rank"), shown on its row.
function rotation:sent(spellID, spellName, unit, how)
	sent = sent + 1
	-- spells sent at the player (self buffs, roars and other self-centred casts) say "self"
	local target = unit == "player" and "self" or unitName(unit)
	local entry = { n = sent, spellID = spellID, name = log.printable(spellName), target = target,
		at = GetTime(), combat = combatTime(), site = rotation.site(), fight = fight, how = how }
	if unit ~= nil and unit ~= "player" and br.functions and br.game.UnitExists(unit) then
		entry.unitID, entry.combo = unitID(unit), comboNote(unit)
		-- the units each name stood for this fight: rows tag the unit once two share its name
		if fight and target then
			local ids = fight.unitIDs[target] or {}
			fight.unitIDs[target] = ids
			if not ids[entry.unitID] then ids[entry.unitID], ids.n = true, (ids.n or 0) + 1 end
		end
	end
	pending[#pending + 1] = entry
	awaiting[#awaiting + 1] = entry
	tally(fight, "sent", entry)
	if fight then fight.sentNames[entry.name] = true end
	-- the spell's refusals show again (a send by name has no ID: found by name)
	if spellID then
		refusedShown[spellID] = nil
	else
		for id, shown in pairs(refusedShown) do
			if shown.name == entry.name then refusedShown[id] = nil end
		end
	end
end

--- A Profile Debug line (br.log:debug): "Casting <spell>..." in the tick that spell was sent is
-- that send's label ("Casting Faerie Fire [Filler]")
function rotation:label(text)
	if announcing or #pending == 0 or type(text) ~= "string" or text:sub(1, 8) ~= "Casting " then return end
	local said = log.plain(text:sub(9))
	local lower = said:lower()
	for i = #pending, 1, -1 do
		local entry = pending[i]
		if entry.label == nil and lower:sub(1, #entry.name) == entry.name:lower() then
			entry.label = said
			return
		end
	end
end

-- The row for a send (or a cast of the player's) and how it ended. kind picks the result's color:
-- "success", "error" or "warning" (log.colors). Kept plain (the file, copying) and colored (the window).
local rows, rowNext = {}, 1
local function addLine(plain, colored)
	rowLine(plain)
	rows[rowNext] = { plain = plain, colored = colored }
	rowNext = rowNext % WINDOW_ROWS + 1
	rotation:refreshWindow()
end

-- countAs: what the row counts as in its fight's summary ("done", "failed", "you", ...); why: the
-- reason, for the per-site summary
local function addRow(entry, result, kind, countAs, why)
	local c = log.colors
	local who = entry.who or (entry.n and ("#" .. entry.n)) or "you"
	local time = ("%6.1fs"):format(entry.combat or 0)
	local spell = (entry.label or entry.name) .. (entry.how and (" (" .. entry.how .. ")") or "")
	local ids = entry.fight and entry.target and entry.fight.unitIDs[entry.target]
	local tag = (ids and ids.n > 1) and (" #" .. entry.unitID:sub(-4)) or ""
	local combo = entry.combo and ("  [" .. entry.combo .. "]") or ""
	local shown = entry.target and (entry.target .. tag .. combo)
	local plain = ("%s %s  %s%s  %s%s"):format(who, time, spell, shown and (" → " .. shown) or "",
		result, entry.site and ("  (" .. entry.site .. ")") or "")
	local colored = ("%s %s  %s%s  %s%s"):format(
		((entry.n or entry.who) and c.muted or br.ui.colors.class) .. who .. "|r", c.muted .. time .. "|r",
		c.text .. spell .. "|r", shown and (c.muted .. " → |r" .. log.highlight(shown)) or "",
		c[kind] .. result .. "|r", entry.site and (c.muted .. "  (" .. entry.site .. ")|r") or "")
	tally(entry.fight or fight, countAs, entry, why)
	addLine(plain, colored)
end

--- A spell cast.able turned away (Gates.lua recordRefusal). Only counted during a fight: its summary
-- lists the ones the fight never sent, with the reasons.
function rotation:checked(spellName, reason)
	if fight == nil or fight.duration then return end
	local name = log.printable(spellName)
	local reasons = fight.checked[name]
	if reasons == nil then
		reasons = {}
		fight.checked[name] = reasons
		fight.checkedOrder[#fight.checkedOrder + 1] = name
	end
	if not reasons[reason] then
		reasons[reason] = true
		reasons[#reasons + 1] = reason
	end
end

-- "— fight 1 · Moonstalker —". An em dash, which the game's fonts have: the box-drawing line used
-- before (U+2500) showed as empty boxes in the Rotation Log window (2026-10-26)
local function divider(text)
	addLine("— " .. text .. " —", log.colors.muted .. "— |r" .. log.colors.text .. text .. "|r" .. log.colors.muted .. " —|r")
end

-- The send a cast event is about: the oldest waiting one for that spell, by ID or by name (a send by
-- name has no ID, and can come back as another rank)
local function findAwaiting(spellID)
	local name
	for i = 1, #awaiting do
		local entry = awaiting[i]
		if entry.spellID ~= nil and entry.spellID == spellID then return i end
		name = name or log.printable(br.functions.spell:getName(spellID) or "")
		if entry.name == name then return i end
	end
end

-- The red error just before a failed cast: its reason
local function recentError()
	return lastError and GetTime() - lastErrorAt <= ERROR_WAIT and lastError or nil
end

-- The cast system's own word that a send started nothing (Dispatch.lua "Cast Failed")
local SEND_FAILED = "CAST_FAILED"

--- A spell the cast system refused (Gates.lua recordRefusal). One row per spell and reason: again
-- only after the spell was sent or refused for something else. Called for every refusal, so the
-- repeat check comes first and is cheap.
-- lasting: a refusal that holds until the profile is fixed (a cone/rect cast without its shape):
-- shown once a session rather than again every fight
function rotation:refused(spellID, spellName, reason, detail, lasting)
	-- A send that started nothing is that send's own row, failed: not a refusal row beside a "no answer" one
	-- (2026-11-18: War Stomp "Can't do that while moving" counted as 1 refused + 1 no answer, three times)
	local i = reason == SEND_FAILED and findAwaiting(spellID)
	if i then
		local why = recentError()
		return addRow(tremove(awaiting, i), "failed" .. (why and (": " .. why) or ""), "error", "failed", why)
	end
	local shown = refusedShown[spellID]
	if shown and shown.reason == reason then return end
	local name = log.printable(spellName)
	refusedShown[spellID] = { reason = reason, name = name, lasting = lasting }
	addRow({ who = "BR", name = name, combat = combatTime(), site = rotation.site() },
		"refused " .. reason .. (detail and (": " .. log.plain(detail)) or ""), "muted", "refused", reason)
end

-- Called with a send's entry (spellID, name, target, how) when the game never answered it
local noAnswerListeners = {}
function rotation:onNoAnswer(fn)
	noAnswerListeners[#noAnswerListeners + 1] = fn
end

-- Sends that waited longer than ANSWER_WAIT get their "no answer" row
local function expireAnswers(now)
	for i = #awaiting, 1, -1 do
		local entry = awaiting[i]
		if now - entry.at > ANSWER_WAIT then
			tremove(awaiting, i)
			addRow(entry, "no answer", "warning", "noAnswer")
			for _, fn in ipairs(noAnswerListeners) do fn(entry) end
		end
	end
end

local SUMMARY_PARTS = { { "done", "done" }, { "channelling", "channelling" }, { "failed", "failed" },
	{ "interrupted", "interrupted" }, { "noAnswer", "no answer" } }

-- "2 done, 1 failed (Not enough rage)": the results counted in a fight's or a site's tally
local function resultsText(counts)
	local results = {}
	for _, part in ipairs(SUMMARY_PARTS) do
		local n = counts[part[1]]
		if n then
			local why = counts.why and counts.why[part[1]]
			results[#results + 1] = n .. " " .. part[2] .. (why and (" (" .. table.concat(why, ", ") .. ")") or "")
		end
	end
	return table.concat(results, ", ")
end

-- One line per spell and call site under the fight's summary, the most sent first
local function siteLines(ended)
	local list = {}
	for i, site in ipairs(ended.siteOrder) do list[i] = site end
	table.sort(list, function(a, b)
		if (a.sent or 0) ~= (b.sent or 0) then return (a.sent or 0) > (b.sent or 0) end
		return a.order < b.order
	end)
	local c = log.colors
	for _, site in ipairs(list) do
		local parts = {}
		if site.sent then
			local results = resultsText(site)
			parts[#parts + 1] = "sent " .. site.sent .. (results ~= "" and (": " .. results) or "")
		end
		if site.refused then
			parts[#parts + 1] = "refused " .. site.refused .. " (" .. table.concat(site.why.refused, ", ") .. ")"
		end
		local text = table.concat(parts, " · ")
		local where = site.site and ("  (" .. site.site .. ")") or ""
		addLine("    " .. site.name .. "  " .. text .. where,
			"    " .. c.text .. site.name .. "|r  " .. c.muted .. text .. where .. "|r")
	end
end

-- Called as fn(phase, fight) when a fight starts ("start"), when combat ends ("end") and when its
-- summary is written ("close", once its last casts are answered). fight: n, startedAt, duration (from
-- "end"), the casts' counts (sent, done, failed, interrupted, noAnswer, channelling, refused, you).
local fightListeners = {}
function rotation:onFight(fn)
	fightListeners[#fightListeners + 1] = fn
end
local function tellFight(phase, which)
	for _, fn in ipairs(fightListeners) do fn(phase, which) end
end

-- The fight's closing divider: how long it lasted and what came of its casts
local function closeFight()
	local ended = fight
	if ended == nil or ended.closed then return end
	ended.closed = true
	expireAnswers(GetTime())
	local results = resultsText(ended)
	local text = ("fight %d ended %.1fs · BR sent %d"):format(ended.n, ended.duration or 0, ended.sent or 0)
	if results ~= "" then text = text .. ": " .. results end
	if ended.you then text = text .. " · you " .. ended.you end
	if ended.refused then text = text .. " · refused " .. ended.refused end
	divider(text)
	siteLines(ended)
	-- cast.able's refusals of spells the fight never sent
	local checked = {}
	for _, name in ipairs(ended.checkedOrder) do
		if not ended.sentNames[name] then
			checked[#checked + 1] = name .. " (" .. table.concat(ended.checked[name], ", ") .. ")"
		end
	end
	if #checked > 0 then
		local text = "checked only: " .. table.concat(checked, ", ")
		addLine("    " .. text, "    " .. log.colors.muted .. text .. "|r")
	end
	tellFight("close", ended)
	if fight == ended then fight = nil end
end

local function startFight()
	closeFight() -- a fight that ended moments ago gets its summary first
	fights = fights + 1
	fight = { n = fights, startedAt = GetTime(), sites = {}, siteOrder = {}, checked = {}, checkedOrder = {}, sentNames = {}, unitIDs = {} }
	for id, shown in pairs(refusedShown) do
		if not shown.lasting then refusedShown[id] = nil end
	end
	local target = br.game.UnitExists("target") and unitName("target")
	divider(("fight %d%s"):format(fights, target and (" · " .. target) or ""))
	tellFight("start", fight)
end

local function endFight()
	if fight == nil or fight.duration then return end
	fight.duration = GetTime() - fight.startedAt
	local ended = fight
	tellFight("end", ended)
	-- the summary waits for the last casts' answers
	br.game.C_Timer.After(ANSWER_WAIT + 0.1, function()
		if fight == ended then closeFight() end
	end)
end

--- End of a rotation tick (Player:startRotation): announces the sends the profile didn't, and
-- gives up on answers that didn't come
function rotation:endTick()
	if #pending > 0 then
		announcing = true
		for _, entry in ipairs(pending) do
			if entry.label == nil then
				log:debug("Casting " .. entry.name .. (entry.site and (" (" .. entry.site .. ")") or ""))
			end
		end
		announcing = false
		wipe(pending)
	end
	expireAnswers(GetTime())
end

-- Spells of the player's that aren't casts worth a row: auto attack, auto shot / wand
local function isAutomatic(spellID)
	local autoAttack = br.functions.spell.getHighestSpellID and br.functions.spell:getHighestSpellID("autoAttack")
	if autoAttack ~= nil and spellID == autoAttack then return true end
	local name = br.functions.spell:getName(spellID)
	return name ~= nil and br.game.C_Spell.IsAutoRepeatSpell and br.game.C_Spell.IsAutoRepeatSpell(name) or false
end

-- UNIT_SPELLCAST_* (the cast engine's, below): unit, castGUID, spellID; UI_ERROR_MESSAGE: errorType, message
local function onEvent(event, a, b, c)
	if event == "PLAYER_REGEN_DISABLED" then return startFight() end
	if event == "PLAYER_REGEN_ENABLED" then return endFight() end
	if event == "UI_ERROR_MESSAGE" then
		lastError, lastErrorAt = b ~= nil and log.plain(b) or nil, GetTime()
		return
	end
	local unit, spellID = a, c
	if unit ~= "player" or spellID == nil or not br.functions or not br.functions.spell then return end
	if event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_DELAYED" then
		-- a cast with a cast time answers when it ends: wait from then, and from its new end when pushed back
		-- (2026-11-11: a Healing Touch pushed back 6 times said "no answer", then came back as the player's own)
		local i = findAwaiting(spellID)
		local endMS = i and select(5, br.game.UnitCastingInfo("player"))
		if endMS then awaiting[i].at = math.max(awaiting[i].at, br.functions.misc:plainNumber(endMS) / 1000) end
		return
	end
	local i = findAwaiting(spellID)
	local entry = i and tremove(awaiting, i)
	if event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_CHANNEL_START" then
		if entry == nil then
			-- the player's own cast
			if not br.game.IsPlayerSpell or not br.game.IsPlayerSpell(spellID) or isAutomatic(spellID) then return end
			entry = { name = log.printable(br.functions.spell:getName(spellID) or tostring(spellID)),
				target = unitName("target"), combat = combatTime() }
		end
		local result = event == "UNIT_SPELLCAST_CHANNEL_START" and "channelling" or "done"
		addRow(entry, result, "success", entry.n and result or "you")
	elseif entry ~= nil then
		local why = recentError()
		local reason = why and (": " .. why) or ""
		if event == "UNIT_SPELLCAST_INTERRUPTED" then
			addRow(entry, "interrupted" .. reason, "warning", "interrupted", why)
		else
			addRow(entry, "failed" .. reason, "error", "failed", why)
		end
	end
end
local events = br.game.CreateFrame("Frame")
events:RegisterEvent("UI_ERROR_MESSAGE")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function(_, event, a, b, c) onEvent(event, a, b, c) end)
-- A send the game turned away while another cast was still on (2026-11-01, TBC: a Lightning Shield pre-cast refused
-- "Another action is in progress" after a pushback) fails quietly. Without FAILED_QUIET the send stayed waiting and
-- took the next cast of the spell as its answer; that one then said "no answer".
br.engines.cast:onPlayerCast({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_DELAYED", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_SUCCEEDED",
	"UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET", "UNIT_SPELLCAST_INTERRUPTED" }, onEvent)

---------------------------------------------------------------------------------------------------
-- The window
---------------------------------------------------------------------------------------------------
--- The rows, oldest first, as plain text (colored: as the window shows them)
function rotation:rows(colored)
	local list = {}
	for i = 0, WINDOW_ROWS - 1 do
		local row = rows[(rowNext + i - 1) % WINDOW_ROWS + 1]
		if row then list[#list + 1] = colored and row.colored or row.plain end
	end
	return list
end

-- The window's text box, when it's built and shown
local function windowBox()
	local box = br.ui and br.ui.window and br.ui.window.debug
	if box and box.parent and box.parent.frame and box.parent.frame:IsShown() then return box end
end

function rotation:refreshWindow()
	local box = windowBox()
	if box == nil then return end
	local colored = rotation:rows(true)
	if #colored == 0 then colored = { "Nothing cast yet this session." } end
	-- shown colored; clicking in to copy shows the plain text (br.ui:createWindow's copy box)
	box.settings.text = table.concat(colored, "\n")
	box.plainText = table.concat(rotation:rows(), "\n")
	-- while the player is selecting text to copy, the new rows wait until they click out
	if not box.editBox:HasFocus() then box:SetText(box.settings.text) end
end
