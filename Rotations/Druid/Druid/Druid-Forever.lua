-- WoW Forever Druid: Cat Form is the main rotation; Bear and Caster/Moonkin are complete but simpler.
-- Forever changes that shape the logic (Wowhead Forever data, 2026-10-11):
--   * Rend and Tear: +20% melee damage on bleeding targets, so a bleed (Rake, Rip, Pounce, Lacerate) stays up.
--   * Tiger's Fury: +15% Physical damage for 6 sec on a 30 sec cooldown, costs nothing.
--   * Omen of Clarity is trained; Clearcasting isn't spent by Wrath, so it goes to Shred/Claw or Starfire.
--   * Eclipse: each Wrath makes the next Starfires faster (the Starfire timing reads the game's cast time).
--   * Shifting Power: 55% of base mana on an 8 sec cooldown (live build; 16 sec in the beta).
--   * Hurricane has no cooldown; Nature's Grasp and Shifting Power work while shapeshifted.

-- Editor types: the keys of Forever Druid's spell lists (written by Types/generate.lua)
local buff = buff --[[@as BR.Forever.Druid.buff]]
local cast = cast --[[@as BR.Forever.Druid.cast]]
local cd = cd --[[@as BR.Forever.Druid.cd]]
local debuff = debuff --[[@as BR.Forever.Druid.debuff]]
local spell = spell --[[@as BR.Forever.Druid.spell]]
local talent = talent --[[@as BR.Forever.Druid.talent]]

-----------------
--- Constants ---
-----------------
-- Feral Charge reaches from CHARGE_MIN to CHARGE_MAX yards
local CHARGE_MIN, CHARGE_MAX = 8, 25
-- Out of form for another buff, buffs are renewed early from this share of their duration left (buffShare)
local BUFF_EARLY_SHARE = 0.5
-- After leaving a form for a heal, Forms waits this long for the heal to go out (casterCast)
local HEAL_SHIFT_HOLD = 1.5
-- After a shift to Bear for a Bash, Forms leaves you in Bear this long (the shift's global cooldown and the Bash):
-- it runs before the interrupts and would shift straight back to the toggle's form
local BASH_SHIFT_HOLD = 2.5
-- Caster DoTs spread to other enemies, up to MAX_DOTS of each
local SPREAD_DOTS, MAX_DOTS = { "moonfire", "insectSwarm" }, 4
-- Your DoTs: Hibernate skips a mob with one (damage breaks the sleep; unit.takingDotDamage sees them only once they tick)
local OWN_DOTS = { "rake", "rip", "pounceBleed", "lacerate", "moonfire", "insectSwarm" }
-- Mana Use choices (ui.value)
local MANA_CONSERVE, MANA_BURN = 1, 3
-- Aquatic Form: no live hostile target within AQUATIC_TARGET + lead yards; lead is AQUATIC_LEAD to shift in, 0 to
-- stay in (the gap stops flip-flopping)
local AQUATIC_TARGET, AQUATIC_LEAD = 30, 5
-- A Travel or Aquatic Form BR sent shows within this many seconds; one that shows without a send is yours
local TRAVEL_SENT_WINDOW = 2
-- The toggle's forms that have a shapeshift spell
local SHAPE_FORMS = { bear = { key = "bearForm", name = "Bear Form" }, cat = { key = "catForm", name = "Cat Form" },
    moonkin = { key = "moonkinForm", name = "Moonkin Form" } }
-- Stealth openers, in the Cat Opener option's order: the chosen one, else the next one learned, down to Claw.
-- Ravage and Shred need you behind the target.
local STEALTH_OPENERS = { "pounce", "ravage", "shred", "rake", "claw" }
local STEALTH_OPENER_NAMES = { pounce = "Pounce", ravage = "Ravage", shred = "Shred", rake = "Rake", claw = "Claw" }
local OPENS_BEHIND = { ravage = true, shred = true }
-- Cat numbers from wowsims/forever's Cat rotation, one row per talent build: Blood Frenzy's rank (0, 1 or 2) and
-- whether Claw is the paid builder (no Shredding Attacks) or Shred. The sim's level 60 idol tunings are left out.
--   bite4             Energy for a mid-fight Predatory Discipline Bite on 4 combo points (nil: only on 5). On 5 it is
--                     60 and with Clearcasting 45, on every build.
--   ripLeft           seconds of Rip left for that Bite (shortRipLeft in a fight of up to 60 sec, time in combat + ttd)
--   builderCP         the paid builder goes below these combo points, or at 60 Energy
--   fifthCP           before Rip, build a 5th combo point when it fits (true, or "shiftingPower": once that's known)
local CAT_TUNING = {
    zeroClaw  = { ripLeft = 4, shortRipLeft = 2, builderCP = 4, fifthCP = true },
    zeroShred = { ripLeft = 4, builderCP = 4, fifthCP = true },
    oneBF     = { bite4 = 85, ripLeft = 4, builderCP = 4, fifthCP = true },
    twoClaw   = { bite4 = 60, ripLeft = 4, builderCP = 4, fifthCP = "shiftingPower" },
    twoShred  = { bite4 = 65, ripLeft = 4, builderCP = 4, fifthCP = "shiftingPower" },
}
-- The sim's cleave numbers on 2 and 3 enemies, by the same builds:
--   ripCP             Rip on these combo points (no 5th)
--   rakeLife          Rake on an enemy living longer than this
--   biteCP            the fight-end Bite on these combo points
--   bite              a mid-fight Bite { Energy, with Clearcasting, Rip seconds left }; nil: none
--   builderEnergy     the paid builder at 5 combo points from this Energy
--   switchCP          at most these combo points for a switch to Rake or Rip another (they go with the switch)
--   spread            spread Rake in short pulls
--   switchOnRip       switch only while this one has Rip, onto one living 12+ sec
local CLEAVE_TUNING = {
    [2] = {
        zeroClaw  = { ripCP = 2, rakeLife = 6, biteCP = 5, builderEnergy = 60, switchCP = 0, spread = true },
        zeroShred = { ripCP = 2, rakeLife = 6, biteCP = 5, builderEnergy = 60, switchCP = 0 },
        oneBF     = { ripCP = 2, rakeLife = 6, biteCP = 5, builderEnergy = 60, switchCP = 0 },
        twoClaw   = { ripCP = 3, rakeLife = 4, biteCP = 5, builderEnergy = 60, switchCP = 2 },
        twoShred  = { ripCP = 4, rakeLife = 6, biteCP = 5, builderEnergy = 60, switchCP = 0, spread = true, bite = { 50, 25, 3 }, switchOnRip = true },
    },
    [3] = {
        zeroClaw  = { ripCP = 3, rakeLife = 4, biteCP = 3, builderEnergy = 45, switchCP = 0, spread = true, bite = { 50, 30, 2 } },
        zeroShred = { ripCP = 3, rakeLife = 4, biteCP = 3, builderEnergy = 45, switchCP = 0, bite = { 50, 30, 2 } },
        oneBF     = { ripCP = 3, rakeLife = 4, biteCP = 3, builderEnergy = 45, switchCP = 0, bite = { 50, 30, 2 } },
        twoClaw   = { ripCP = 3, rakeLife = 6, biteCP = 5, builderEnergy = 60, switchCP = 0, spread = true },
        twoShred  = { ripCP = 3, rakeLife = 4, biteCP = 3, builderEnergy = 45, switchCP = 0, spread = true, bite = { 50, 25, 3 }, switchOnRip = true },
    },
}
-- Yards outside the nearest aggro radius at which Prowl goes up, and how near a neutral or tagged target first (see PreCombat)
local PROWL_LEAD, PROWL_NEUTRAL = 1, 8
-- Prowl before attacking: one the game didn't put up within this many seconds isn't sent again for that target
local PROWL_RETRY = 1.5

---------------
--- Toggles ---
---------------
local function toggles()
    ui.toggle("Rotation", { key = "RightShift", modes = {
        { name = "Auto",   icon = "swipe",        overlay = "Automatic Rotation",       tip = "Swaps between Single and Multiple based on number of enemies within 8 yards." },
        { name = "Multi",  icon = "swipe",        overlay = "Multiple Target Rotation", tip = "Forces Multiple Target Rotation." },
        { name = "Single", icon = "claw",         overlay = "Single Target Rotation",   tip = "Forces Single Target Rotation." },
        { name = "Off",    icon = "healingTouch", overlay = "DPS Rotation Disabled",    tip = "Disable DPS Rotation" },
    } })
    ui.toggle("Cooldown", { key = "RightCtrl", modes = {
        { name = "Auto", icon = "tigersFury", overlay = "Cooldowns Automated", tip = "Automatic Cooldowns - Boss Detection." },
        { name = "On",   icon = "tigersFury", overlay = "Cooldowns Enabled",   tip = "Cooldowns used regardless of target." },
        { name = "Off",  icon = "tigersFury", overlay = "Cooldowns Disabled",  tip = "No Cooldowns will be used." },
    } })
    ui.toggle("Defensive", { modes = {
        { name = "On",  icon = "healingTouch", overlay = "Defensive Enabled",  tip = "Includes Defensive Cooldowns." },
        { name = "Off", icon = "healingTouch", overlay = "Defensive Disabled", tip = "No Defensives will be used." },
    } })
    ui.toggle("Interrupt", { modes = {
        { name = "On",  icon = "bash", overlay = "Interrupts Enabled",  tip = "Includes Basic Interrupts." },
        { name = "Off", icon = "bash", overlay = "Interrupts Disabled", tip = "No Interrupts will be used." },
    } })
    ui.toggle("Forms", { modes = {
        { name = "Auto",   icon = "catForm",  overlay = "Automatic Form", tip = "Bear when your group role is Tank, otherwise Cat, Bear, then Caster - whichever you have learned. Fights a target out of reach (up on a ledge or pillar you can't get to) from Caster Form (any setting), and a fleeing one it can't catch too (Cat: after a Feral Charge try)." },
        { name = "Caster", icon = "wrath",    overlay = "Caster Form",    tip = "Will force and use Caster Form (Moonkin Form once learned, if enabled). Heals, Bash and Travel/Aquatic Form still leave it when their options are on." },
        { name = "Cat",    icon = "catForm",  overlay = "Cat Form",       tip = "Will force and use Cat Form (Caster until learned). Stays in Cat for fleeing targets (Feral Charge (Cat) from 8 yards). A target out of reach (on a ledge or pillar), heals, Bash and Travel/Aquatic Form still leave it (their options)." },
        { name = "Bear",   icon = "bearForm", overlay = "Bear Form",      tip = "Will force and use Bear Form (Caster until learned). Stays in Bear for fleeing targets; a target out of reach (on a ledge or pillar), heals and Travel/Aquatic Form still leave it (their options)." },
    } })
    ui.toggle("Prowl", { modes = {
        { name = "On",  icon = "prowl", overlay = "Prowl Enabled",  tip = "Rotation will use Prowl in Cat Form just before you come into an enemy's aggro range" },
        { name = "Off", icon = "prowl", overlay = "Prowl Disabled", tip = "Rotation will not use Prowl" },
    } })
end

---------------
--- Options ---
---------------
local function options()
    local section = ui.section("General")
    ui.spinner(section, "Shift Wait Time", { value = 2, max = 5, step = 1, checkbox = false,
        tip = "Time in seconds the profile will wait while moving to shift. Combat is instant!" })
    ui.dropdown(section, "Clearcasting Use", { choices = { "Any", "DPS Only", "Healing Only", "None" }, checkbox = false,
        tip = "What Clearcasting (Omen of Clarity) procs should be spent on" })
    ui.spinner(section, "Faerie Fire", { value = 40, checked = true,
        tip = "Keep Faerie Fire on your target in any form: it lowers the target's armor and stops it stealthing",
        boxTip = "In Cat or Bear Form, only while your mana is at or above this percent, so heals and shifting back stay affordable" })
    ui.checkbox(section, "Faerie Fire Pull", { tip = "Out of combat, pull your hostile target from up to 30 yards with Faerie Fire in Bear or Caster Form "
        .. "(never from Prowl), once you're ready to fight (Ready To Fight options, Targeting page)" })

    section = ui.section("Cat Form")
    ui.dropdown(section, "Cat Opener", { choices = { "Pounce", "Ravage", "Shred", "Rake" }, value = "Ravage", checkbox = false,
        tip = "Select Spell to Open with from Stealth (falls back to the next learned option). Ravage and Shred need you behind the target: "
            .. "from Prowl you get 4 sec in melee range to step behind it (over once you stand still or it attacks you), then Rake or Claw" })
    ui.checkbox(section, "Tiger's Fury", { checked = true, tip = "Use Tiger's Fury on cooldown in Cat Form" })
    ui.spinner(section, "Shifting Power", { value = 50, checked = true,
        tip = "Use Shifting Power (talent) to convert Mana into Energy in Cat Form",
        boxTip = "Only while the cast leaves at least this percent of your mana, so the next fight doesn't start empty" })
    ui.checkbox(section, "Feral Charge (Cat)", { checked = true, tip = "Leap behind your target from 8-25 yards in combat (talent)" })
    ui.checkbox(section, "Cower", { tip = "In a group, Cower when you pull your target's attention in Cat Form, while a tank is alive within 40 yards to take it back" })

    section = ui.section("Bear Form")
    ui.checkbox(section, "Bear Opener", { tip = "Open a Bear Form pull with Enrage, Demoralizing Roar, then Maul, in that order" })
    ui.checkbox(section, "Feral Charge - Engage", { checked = true, tip = "Charge your target from 8-25 yards in Bear Form" })
    ui.checkbox(section, "Growl", { tip = "In a group, taunt an enemy in melee range that is attacking someone else" })
    ui.spinner(section, "Challenging Roar", { value = 3, min = 2, max = 10, step = 1,
        tip = "In a group, Challenging Roar when at least this many enemies within 10 yards are attacking others" })

    section = ui.section("Caster Form")
    ui.checkbox(section, "Moonkin Form", { checked = true, tip = "Use Moonkin Form (talent) when the Forms toggle picks Caster" })
    ui.spinner(section, "Hurricane", { value = 4, min = 2, max = 10, step = 1,
        tip = "Channel Hurricane on your target when at least this many enemies are within 8 yards of it" })
    ui.checkbox(section, "Hibernate", { tip = "In Caster Form, Hibernate a Beast or Dragonkin attacking you that isn't your target" })
    ui.dropdown(section, "Mana Use", { choices = { "Conserve", "Balanced", "Burn" }, value = "Balanced", checkbox = false,
        tip = "What mana goes on damage spells (Wrath, Starfire, Moonfire and Insect Swarm's damage over time, Hurricane). "
            .. "One heal's mana (Regrowth once known, Healing Touch before) is always kept back. Balanced: damage down to that heal. "
            .. "Conserve: as Balanced, but with an enemy in melee (auto attack costs nothing) only above Conserve Above, or when the "
            .. "fight is going badly (2+ enemies on you, under half health, or you'd die first). Burn: as Balanced, and while nothing "
            .. "threatens you (60%+ health, one enemy at most on you, winning) no heal is kept back. Fights aren't refused at low mana: "
            .. "the Moonfire finisher and heals always may." })
    ui.spinner(section, "Conserve Above", { value = 60, min = 0, max = 100, step = 5, checkbox = false,
        tip = "Mana Use Conserve: mana percent above which damage spells still go out with an enemy in melee." })

    section = ui.section("Form Management")
    ui.checkbox(section, "Aquatic Form", { checked = true, tip = "Shift to Aquatic Form while swimming with the breath bar up (under water); kept while you swim on" })
    ui.checkbox(section, "Travel Form", { tip = "Shift to Travel Form while moving out of combat" })
    ui.spinner(section, "Break Form for Heals Below Energy", { value = 30, min = 1, step = 1, checkbox = false,
        tip = "Only leave Cat Form to heal when Energy is below this" })
    ui.spinner(section, "Break Form for Heals Below Rage", { value = 10, min = 1, step = 1, checkbox = false,
        tip = "Only leave Bear Form to heal when Rage is below this" })

    section = ui.section("Cooldowns")
    ui.spinner(section, "Innervate", { value = 30, min = 5, checked = true, tip = "Self-Innervate at or below this Mana Percent" })

    section = ui.section("Buffs")
    ui.dropdown(section, "Mark of the Wild", { choices = "CastOn", checked = true,
        tip = "Who gets Mark of the Wild out of combat: you, then your target, mouseover, focus or group members (friendly players only)" })
    ui.dropdown(section, "Thorns", { choices = "CastOn", checked = true,
        tip = "Who gets Thorns out of combat: you, then your target, mouseover, focus or group members (tanks first; friendly players only)" })

    section = ui.section("Defensive")
    ui.checkbox(section, "Self Heal In Group", { checked = true, tip = "Heal yourself in a group even when it has a healer. Off: only while the group has none (no member in the Healer role or seen healing others), or yours is dead or beyond 40 yards" })
    ui.dropdown(section, "Heal Others", { choices = "CastOn", checkbox = false,
        tip = "Who the heals below go on besides you: your target, mouseover, focus, or the group member lowest on health (You: only yourself; friendly players only, at the same thresholds)" })
    ui.dropdown(section, "Heal Others Key", { choices = "Toggle", value = "None", checkbox = false,
        tip = "Only heal others while this key is held (None: no key needed)" })
    ui.spinner(section, "Healing Touch", { value = 35, checked = true, tip = "Health Percent to Cast At" })
    ui.spinner(section, "Emergency Below", { value = 20, min = 1, max = 100, step = 1, checkbox = false,
        tip = "Healing Touch leaves Cat or Bear Form without the mana to shift back only at or below this health percent. "
            .. "Above it, it waits until you can pay for the heal and the shift back, so you aren't left out of form" })
    ui.checkbox(section, "Nature's Swiftness", { checked = true, tip = "Make an emergency Healing Touch instant with Nature's Swiftness (talent)" })
    ui.spinner(section, "Regrowth", { value = 55, checked = true, tip = "Health Percent to Cast At (Swiftmend first when a heal over time is on you)" })
    ui.spinner(section, "Rejuvenation", { value = 70, checked = true, tip = "Health Percent to Cast At" })
    ui.spinner(section, "Barkskin", { value = 65, checked = true, tip = "Health Percent to Cast At" })
    ui.spinner(section, "Frenzied Regeneration", { value = 45, checked = true, tip = "Health Percent to Cast At (Bear Form)" })
    ui.spinner(section, "Bash", { value = 35, tip = "Health Percent to stun your target at (Bear Form)" })
    ui.dropdown(section, "Cure Poison", { choices = "CastOn", checked = true,
        tip = "Cure poisons on you, then your target, mouseover, focus or group members (uses Abolish Poison once learned). In combat only while already out of Cat or Bear Form (for a heal, say)" })
    ui.dropdown(section, "Remove Curse", { choices = "CastOn", checked = true,
        tip = "Remove curses out of combat from you, then your target, mouseover, focus or group members" })
    ui.checkbox(section, "Entangling Roots", { tip = "Entangling Roots on fleeing enemies, only when already out of Cat or Bear Form (a fleeing target Cat or Bear can't catch is finished from range). A target running in fear: only with the Forms toggle on Auto." })
    ui.spinner(section, "Nature's Grasp", { value = 40,
        tip = "Escape tool: cast at or below this Health Percent while running from an enemy chasing you within 10 yards. The root breaks on damage, so it's meant for fleeing, not fighting." })
    ui.spinner(section, "Dash", { value = 40, tip = "Escape tool: Dash in Cat Form at or below this Health Percent while running from an enemy chasing you" })

    section = ui.section("Group")
    ui.dropdown(section, "Revive", { choices = "CastOn", value = "You + Group", checked = true,
        tip = "Who to Revive out of combat: a dead friendly player as your target, mouseover, focus or in your group (You: nobody, you can't revive yourself)" })
    ui.dropdown(section, "Rebirth", { choices = "CastOn", value = "You + Group",
        tip = "Who to Rebirth in combat: a dead friendly player as your target, mouseover, focus or in your group, tanks then healers first (You: nobody)" })

    section = ui.section("Interrupts")
    ui.checkbox(section, "Bash - Int", { checked = true, tip = "Interrupt with Bash while in Bear Form" })
    ui.checkbox(section, "Bash - Shift to Bear", { tip = "Allow leaving Cat/Caster Form to Bash (costs Mana and your Energy)" })
    ui.checkbox(section, "Feral Charge - Int", { checked = true, tip = "Interrupt with Feral Charge (Bear) from 8-25 yards" })
    ui.spinner(section, "Interrupt At", { value = 0, max = 95, checkbox = false, tip = "Cast Percent to Cast At (0 is random)" })

    section = ui.section("Druid Debug")
end

--------------
--- Locals ---
--------------
-- BR API Locals
local comboPoints
local energy
local mana
local rage
-- General Locals - Common Non-BR API Locals used in profiles
local haltProfile
-- Profile Specific Locals - Any custom to profile locals
local actionList = {}
local activeForm
local freeDPS
local freeHeal
local inForm
local noShapeshiftPower
local savingForForm
local targetOnly
local dyn5, dyn30 -- BR's melee and 30 yd picks this tick, or your target only (targetOnly)
local cleave -- Cat Form: the 2 or 3 enemies fighting you in melee (cleavePack), the sim's cleave; else nil
local switching = false -- the Cat list is running again on the enemy it just moved to (cleaveSwitch)
local travelling

-----------------
--- Functions ---
-----------------
-- * Targets
-- An enemy you may act on now: any, or only your target while targetOnly (out of combat or in Prowl)
local function mayFight(thisUnit)
    return not targetOnly or unit.isUnit(thisUnit, "target")
end

-- " on <name>" for a cast on someone else, for the debug label
local function onName(thisUnit)
    return thisUnit == "player" and "" or (" on " .. unit.name(thisUnit))
end

-- " [why]" for a debug line
local function tag(why) return type(why) == "string" and (" [" .. why .. "]") or "" end

-- Your target is a live hostile within yards: you're going to fight it (a corpse you looted doesn't count)
local function hostileTargetWithin(yards)
    return unit.valid("target") and not unit.deadOrGhost("target") and not unit.friend("target")
        and (unit.distance("target") or 99) < yards
end

-- Bear filler: another enemy in Swipe's reach without Faerie Fire that will live long enough to matter
local function faerieFireFiller(thisUnit)
    return not unit.isUnit(thisUnit, "target") and not unit.fodder(thisUnit) and unit.ttd(thisUnit) > 10
        and not debuff.faerieFire.exists(thisUnit, "any") and cast.able.faerieFire(thisUnit)
end

-- Rend and Tear counts anyone's bleed on the target (druid bleeds only: other classes' aren't in the lists)
local function bleeding(thisUnit)
    return debuff.lacerate.exists(thisUnit, "any") or debuff.rake.exists(thisUnit, "any")
        or debuff.rip.exists(thisUnit, "any") or debuff.pounceBleed.exists(thisUnit, "any")
end

-- No bleeds on it: a mob shown immune to them, or fodder
local function noBleeds(thisUnit)
    return unit.bleedImmune(thisUnit) or unit.fodder(thisUnit)
end

-- A Beast or Dragonkin fighting the player that isn't the target and takes no damage over time (Hibernate)
local function hibernateTarget(thisUnit)
    if not ((unit.beast(thisUnit) or unit.dragonkin(thisUnit)) and not unit.isUnit(thisUnit, "target")
        and unit.isTanking(thisUnit) and not unit.takingDotDamage(thisUnit)) then return false end
    for i = 1, #OWN_DOTS do
        if debuff[OWN_DOTS[i]].exists(thisUnit) then return false end
    end
    return cast.able.hibernate(thisUnit)
end


-- Another enemy fighting you without your DoT that lives long enough for it, and isn't asleep or otherwise controlled
-- (damage would break it)
local function dotSpreadTarget(key, thisUnit)
    return not unit.isUnit(thisUnit, "target") and unit.isTanking(thisUnit) and not unit.fodder(thisUnit)
        and unit.ttd(thisUnit) > 9 and not debuff[key].exists(thisUnit)
        and not debuff.hibernate.exists(thisUnit, "any") and not unit.crowdControlled(thisUnit)
        and cast.able[key](thisUnit)
end

-- * Forms
-- Caster Form, or Moonkin Form once it's learned (option)
local function casterForm()
    return (ui.checked("Moonkin Form") and spell.moonkinForm.known()) and "moonkin" or "caster"
end

-- Resolve the Forms toggle (Auto/Caster/Cat/Bear) into a form we can actually use. A forced form
-- that isn't learned yet falls back to Caster; Caster becomes Moonkin once it's learned (option).
local function resolveForm()
    local mode = ui.mode.forms
    local hasCat = spell.catForm.known()
    local hasBear = spell.bearForm.known()
    local form = "caster"
    if mode == 1 then
        if hasBear and unit.role("player") == "TANK" then form = "bear"
        elseif hasCat then form = "cat"
        elseif hasBear then form = "bear" end
    elseif mode == 3 and hasCat then form = "cat"
    elseif mode == 4 and hasBear then form = "bear" end
    if form == "caster" then form = casterForm() end
    return form
end

-- The mana to shift back into the toggle's Cat or Bear Form after Aquatic or Travel Form
local function shiftBackCost()
    if activeForm == "cat" then return cast.cost.catForm() end
    if activeForm == "bear" then return cast.cost.bearForm() end
    return 0
end

-- Swimming where Aquatic Form fits: the option on, no mob within its aggro radius + lead, and no live hostile target
local function aquaticSwim(lead)
    if not (ui.checked("Aquatic Form") and unit.swimming()) or unit.anyInAggroRange(lead) then return false end
    return not hostileTargetWithin(AQUATIC_TARGET + lead)
end

-- Travel or Aquatic Form, sent by BR (recorded, so it isn't taken for yours)
local function castTravelForm(key, label)
    -- Travel Form only works outdoors
    if key == "travelForm" and not unit.outdoors() then return false end
    if cast[key]() then
        var.travelSent = { key = key, at = util.time() }
        ui.debug("Casting " .. label)
        return true
    end
    return false
end

-- Travelling mode (var.travelMode): you shifted into Travel or Aquatic Form yourself, or BR left one for a cast out of
-- combat. BR keeps you in the one for the ground under you: Travel on land, Aquatic in water (at the surface too: you
-- drift in and out), and never shifts into the Forms toggle's form meanwhile. Ends in combat (see runRotation).
local function travelForms()
    if unit.swimming() then
        if not (spell.aquaticForm.known() and unit.moving()) or buff.aquaticForm.exists() or not cast.able.aquaticForm() then return false end
        if inForm or buff.moonkinForm.exists() then return unit.cancelFormFor(spell.aquaticForm) end
        return castTravelForm("aquaticForm", "Aquatic Form [travelling]")
    end
    if not unit.moving() or unit.falling() or buff.travelForm.exists() or not cast.able.travelForm() then return false end
    if inForm or buff.moonkinForm.exists() then return unit.cancelFormFor(spell.travelForm) end
    return castTravelForm("travelForm", "Travel Form [travelling]")
end

-- Casts a Caster Form spell, leaving the form first when it blocks the spell (Cat, Bear, Travel and Aquatic block
-- every caster spell, Moonkin blocks heals). free: Clearcasting pays for it; emergency: leave even without the mana
-- to shift back. After leaving for a heal, Forms waits HEAL_SHIFT_HOLD for it to go out.
-- While travelling, only a heal at the Healing Touch threshold leaves the form; the rest waits until you stop.
-- A Travel Form left out of combat puts BR in travelling mode (var.travelMode, see Forms): back to it once you move on.
local function casterCast(spellKey, thisUnit, label, free, emergency, isHeal)
    if inForm or (isHeal and buff.moonkinForm.exists()) then
        if travelling and not (isHeal and unit.hpAfterHeals(thisUnit) <= ui.value("Healing Touch")) then return false end
        local fromTravel = buff.travelForm.exists() and not unit.inCombat()
        local left = unit.cancelFormFor(spell[spellKey], free, emergency)
        if left and isHeal then var.leftFormForHealAt = util.time() end
        if left and fromTravel then var.travelMode = true end
        return left
    end
    if cast[spellKey](thisUnit) then
        if isHeal then var.leftFormForHealAt = nil end
        ui.debug("Casting " .. label)
        return true
    end
    return false
end

-- * Buffs
-- Out of form for one buff, renew the others early too (up to half their duration left), so each buff doesn't cost
-- its own form break. Only when BR shifts back afterwards (Cat, Bear or Travel Form): Caster pays no shift.
local function buffShare()
    if inForm or buff.moonkinForm.exists() then return nil end
    if activeForm == "cat" or activeForm == "bear" or var.travelMode then return BUFF_EARLY_SHARE end
    return nil
end

-- Gift of the Wild counts as Mark of the Wild (the game refuses a Mark over it)
local function needsMarkOfTheWild(thisUnit)
    -- anyone's Gift: buff.exists counts only your own casts on other players by default
    if buff.giftOfTheWild.exists(thisUnit, "any") and not buff.giftOfTheWild.refresh(thisUnit) then return false end
    return buff.markOfTheWild.refresh(thisUnit, nil, buffShare())
end

local function needsThorns(thisUnit)
    return buff.thorns.refresh(thisUnit, nil, buffShare())
end

-- * Healing and mana
-- Your health (after heals on their way) is at or below an enabled self-heal's threshold
local function healthLow()
    local hp = unit.hpAfterHeals()
    return (ui.checked("Rejuvenation") and hp <= ui.value("Rejuvenation"))
        or (ui.checked("Regrowth") and hp <= ui.value("Regrowth"))
        or (ui.checked("Healing Touch") and hp <= ui.value("Healing Touch"))
end

-- healthLow, and you heal yourself here (Self Heal In Group)
local function healWanted()
    if unit.inGroup() and not ui.checked("Self Heal In Group") and unit.groupHealer() then return false end
    return healthLow()
end

-- Another friendly player to heal (Heal Others option) at or below threshold, passing extra and castable for spellKey
-- (nil: castable or not); nil if none or the Heal Others Key isn't held
local function healOther(spellKey, threshold, extra)
    return units.castOn("Heal Others", function(thisUnit)
        return unit.hpAfterHeals(thisUnit) <= threshold and (extra == nil or extra(thisUnit))
    end, spellKey and cast.able[spellKey] or nil, { self = false, others = var.healOthersKey })
end


-- The heal mana is kept back for: Regrowth once known, Healing Touch before
local function healCost()
    if spell.regrowth.known() then return cast.cost.regrowth() end
    return cast.cost.healingTouch()
end

-- Mana may go on this damage spell (Mana Use): returns why for the debug line ("mana 64%", "free", "safe", ...), or
-- nil to hold it
local function spendOnDamage(spellKey, thisUnit)
    if freeDPS then return "free" end
    local percent = power.mana.percent()
    local manaWhy = ("mana %d%%"):format(percent)
    if ui.value("Mana Use") == MANA_BURN and thisUnit ~= nil and unit.unthreatened(thisUnit) then return "safe" end
    if not power.mana.affordable(cast.cost[spellKey](), healCost()) then return nil end
    if ui.value("Mana Use") == MANA_CONSERVE and thisUnit ~= nil and unit.distance(thisUnit) < 5 then
        local why = unit.pressure(thisUnit)
        if why then return why end
        if percent >= ui.value("Conserve Above") then return manaWhy end
        return nil
    end
    return manaWhy
end

-- War Stomp (Tauren) right before a cast-time heal on yourself while something hits you: the heal then lands inside
-- the 2 s stun, without pushback (module.RacialStun: needs an enemy within 8 yd attacking you)
local function stunFirst() return unit.inCombat() and module.RacialStun() end

-- Healing Touch may leave the form for thisUnit (any form, regardless of Energy/Rage; without the mana to shift back
-- only at or below Emergency Below), and whether it is an emergency
local function healingTouchLeaves(thisUnit)
    local emergency = unit.hpAfterHeals(thisUnit) <= ui.value("Emergency Below")
    local leaves = not (inForm or buff.moonkinForm.exists())
        or unit.canLeaveFormFor(spell.healingTouch, freeHeal, emergency)
    return leaves, emergency
end

-- A heal over time on thisUnit for Swiftmend to use, and no Regrowth on it yet
local function hasHot(thisUnit) return buff.rejuvenation.exists(thisUnit) or buff.regrowth.exists(thisUnit) end
local function noRegrowth(thisUnit) return not buff.regrowth.exists(thisUnit) end

-- Rejuvenation is recast only once gone (a recast throws away its last tick; Bloom heals when it runs out)
local function rejuvenationDue(thisUnit)
    return not buff.rejuvenation.exists(thisUnit)
end

-- * Bear Form

-- The Bear Form charge this character has: Forever's Feral Charge (Bear) once learned, else Feral Charge
local function bearChargeKey()
    return spell.feralChargeBear.known() and "feralChargeBear" or "feralCharge"
end

-- Feral Charge (Bear) at your target from 8-25 yards to engage (option)
local function bearChargeEngage(label)
    local dist = unit.distance("target") or 99
    if not (ui.checked("Feral Charge - Engage") and buff.bearForm.exists() and dist >= CHARGE_MIN and dist < CHARGE_MAX) then
        return false
    end
    local chargeKey = bearChargeKey()
    if cast.able[chargeKey]("target") and cast[chargeKey]("target") then
        ui.debug("Casting Feral Charge" .. label)
        return true
    end
    return false
end

-- * Cat Form
-- Feral Charge (Cat) can go at thisUnit now (the Combat charge and the flee chase share it)
local function catChargeReady(thisUnit)
    local dist = unit.distance(thisUnit)
    return ui.checked("Feral Charge (Cat)") and buff.catForm.exists() and not buff.prowl.exists()
        and dist >= CHARGE_MIN and dist < CHARGE_MAX and cast.able.feralChargeCat(thisUnit)
end

-- In front of the target, time to step behind it for Ravage or Shred (unit.behindWait), then the next opener that
-- works from the front
local function stealthWait(spellName)
    local waiting, started = unit.behindWait("target")
    if started then
        ui.debug((buff.prowl.exists() and "Stealth Opener: while you move, time to get behind %s for %s"
            or "Opener: time to get behind %s for %s"):format(unit.name("target") or "target", spellName))
    end
    return waiting
end

-- The opener's pick can't go out yet: short of its Energy, hold everything else for it (var.openerHold); refused for
-- another reason, the rotation goes on. Returns false.
local function openerWaits(key)
    if energy < cast.cost[key]() then var.openerHold = true end
    return false
end

-- The opening hit on your target is still to come (none of your combo points, Rake or Rip on it, no opener sent):
-- however the fight started, the first hit is the Cat Opener's, ahead of Faerie Fire
local function openerPending()
    local guid = unit.guid("target")
    if guid == nil then return false end
    -- your target's combo points, not BR's melee pick's (comboPoints): the pick may be another mob
    if var.openedGUID ~= guid and (power.comboPoints("target") > 0 or debuff.rake.exists("target") or debuff.rip.exists("target")) then
        var.openedGUID = guid
    end
    return var.openedGUID ~= guid
end

-- The enemies in melee fighting you or your group (no fodder) that you face: a Cat cleave at 2 or 3 of them. One
-- behind you can't be hit, and BR doesn't turn you.
local function cleavePack()
    local pack = {}
    for i = 1, #enemies.yards5 do
        local thisUnit = enemies.yards5[i]
        if not unit.fodder(thisUnit) and not unit.deadOrGhost(thisUnit) and unit.inCombat(thisUnit) and unit.threat(thisUnit)
            and unit.facing(thisUnit)
        then
            pack[#pack + 1] = thisUnit
        end
    end
    return pack
end


-- The row for your talents
local function catBuild(bloodFrenzy, clawBuilds)
    if bloodFrenzy == 1 then return "oneBF" end
    if bloodFrenzy == 0 then return clawBuilds and "zeroClaw" or "zeroShred" end
    return clawBuilds and "twoClaw" or "twoShred"
end

-- The paid builder goes now rather than pooling Energy (tune: the CAT_TUNING row; cl: the cleave row, if any)
local function paidBuilderFits(cp, tune, cl)
    if cl then return cp < 5 or energy >= cl.builderEnergy end
    return energy >= 60 or cp < tune.builderCP
end

-- Another enemy of the cleave pack (cleave) to move to, or nil (the sim's switch rules). Spreading Rake: in a pull of
-- up to 20 sec (time in combat and the longest time to die in the pack), on the talents it spreads on, with 2 enemies
-- only while your Rake can run out before this one dies: one without your Rake, when this one has it, that lives past
-- cl.rakeLife. Otherwise: one without your Rip when this one has it, that lives 8+ sec; on the Shred tuning only
-- while this one has Rip, onto one living 12+ sec. Either way only at cl.switchCP combo points or fewer: a builder on
-- another enemy starts over there, so the points here are lost (2026-11-26: a spread Rake threw away 5).
local function cleaveSwitch(thisUnit, cl, ttd)
    local rakeUp, ripUp = debuff.rake.exists(thisUnit), debuff.rip.exists(thisUnit)
    if not (rakeUp or ripUp) then return nil end
    -- A Rake this one still needs goes on it first (else two mobs can send the pick back and forth every tick)
    if not rakeUp and ttd > cl.rakeLife and not noBleeds(thisUnit) then return nil end
    local longest = 0
    for i = 1, #cleave do longest = math.max(longest, unit.ttd(cleave[i])) end
    local spread = cl.spread and unit.combatTime() + longest <= 20
        and (#cleave == 3 or ttd >= debuff.rake.remain(thisUnit))
    if comboPoints > cl.switchCP then return nil end
    for i = 1, #cleave do
        local other = cleave[i]
        if not unit.isUnit(other, thisUnit) and not noBleeds(other) then
            local life = unit.ttd(other)
            local needsRake = rakeUp and not debuff.rake.exists(other) and life > cl.rakeLife
            if spread then
                if needsRake then return other end
            else
                local needsRip = ripUp and not debuff.rip.exists(other) and life >= 8
                if (needsRake or needsRip) and (not cl.switchOnRip or (ripUp and life >= 12)) then return other end
            end
        end
    end
    return nil
end

-- * Prowl
-- A neutral or tagged mob doesn't notice you coming: Prowl only for your target, at PROWL_NEUTRAL yards, closing in
local function prowlForQuietTarget()
    if not unit.exists("target") or not unit.canAttack("target") or unit.deadOrGhost("target") then return false end
    if not (unit.reaction("target") == 4 or unit.tapDenied("target")) then return false end
    return (unit.distance("target") or 99) < PROWL_NEUTRAL and unit.closing("target")
end

-- Always Prowl before attacking if possible: your target in melee range out of combat (not a player) gets Prowl first,
-- closing in or not. One the game didn't put up within PROWL_RETRY seconds isn't sent again for that target.
local function prowlBeforeAttack()
    if not unit.valid("target") or unit.deadOrGhost("target") or unit.player("target") then return false end
    if (unit.distance("target") or 99) >= 5 then return false end
    local sent = var.prowlBeforeAttack
    return not (sent and sent.guid == unit.guid("target") and util.time() - sent.at > PROWL_RETRY)
end

-------------
--- State ---
-------------
-- What is true this tick (picks, forms, swaps), worked out once before the action lists run
local function updateState()
    -- * Targets
    -- Out of combat or in Prowl, attacks go only to your target; BR's picks of other mobs wait for combat out of Prowl
    targetOnly = not unit.inCombat() or buff.prowl.exists()
    dyn5, dyn30 = units.dyn5, units.dyn30AOE
    if targetOnly then
        local valid = unit.valid("target") and not unit.deadOrGhost("target")
        local targetDistance = valid and unit.distance("target") or 99
        dyn5 = valid and targetDistance < 5 and "target" or nil
        dyn30 = valid and targetDistance < 30 and "target" or nil
    end
    -- Cat cleave (the sim's): 2 or 3 enemies fighting you in melee, while BR may pick other enemies (Targeting Mode).
    -- The Cat list's switch (var.cleavePick) stays the melee pick while it's one of them.
    -- The switch is kept through ticks out of Cat Form (a heal, a trinket that cancels the form): dropping it there sent
    -- the pick back to your target and threw the switched-to enemy's points away (2026-11-27 12:02).
    cleave = nil
    local pack = not targetOnly and units.picking() and cleavePack() or nil
    if pack and (#pack == 2 or #pack == 3) and buff.catForm.exists() then cleave = pack end
    local pick = var.cleavePick
    var.cleavePick = nil
    if pack and pick ~= nil then
        for i = 1, #pack do
            if unit.isUnit(pack[i], pick) then
                var.cleavePick = pack[i]
                if cleave then dyn5 = pack[i] end
                break
            end
        end
    end
    -- Combo points sit on the unit they were built on (Forever): the melee pick's, your target or not
    comboPoints = power.comboPoints(dyn5 or "target")

    -- The form the Forms toggle picks, and whether a form that blocks caster spells is up
    activeForm = resolveForm()
    inForm = buff.catForm.exists() or buff.bearForm.exists() or buff.travelForm.exists() or buff.aquaticForm.exists()
    -- Out of combat on the move in Travel or Aquatic Form (casterCast waits for you to stop)
    travelling = not unit.inCombat() and unit.moving() and (buff.travelForm.exists() or buff.aquaticForm.exists())
    -- Travelling mode (see travelForms): starts when Travel or Aquatic Form shows out of combat without BR's send;
    -- ends in combat, mounted, in Cat, Bear or Moonkin Form (yours: BR doesn't shift into them meanwhile), or once
    -- your target is a live hostile within AQUATIC_TARGET yards (you're going to fight it: the toggle's form and Prowl)
    local travelUp = buff.travelForm.exists() and "travelForm" or buff.aquaticForm.exists() and "aquaticForm" or nil
    if travelUp and travelUp ~= var.travelUp and not unit.inCombat() then
        local sent = var.travelSent
        if not (sent and sent.key == travelUp and util.time() - sent.at < TRAVEL_SENT_WINDOW) then var.travelMode = true end
    end
    var.travelUp = travelUp
    if unit.inCombat() or unit.mounted() or buff.catForm.exists() or buff.bearForm.exists() or buff.moonkinForm.exists()
        or hostileTargetWithin(AQUATIC_TARGET)
    then
        var.travelMode = nil
    end

    -- Heals on others (healOther) only while the Heal Others Key is held, when one is set
    var.healOthersKey = ui.dropOptions.Toggle[ui.value("Heal Others Key")] == "None" or ui.toggleKey("Heal Others Key")

    -- Clearcasting Use: 1 Any, 2 DPS Only, 3 Healing Only, 4 None
    local omenSetting = ui.value("Clearcasting Use")
    local needsHealing = healthLow()
    freeDPS = (omenSetting == 1 or omenSetting == 2) and buff.clearcasting.exists()
        and (not needsHealing or omenSetting == 2)
    freeHeal = (omenSetting == 1 or omenSetting == 3) and buff.clearcasting.exists()

    -- A target out of reach hands Bear or Cat over to Caster Form on any Forms setting; a fleeing one only on Auto
    -- (Cat or Bear picked on the toggle stays in form and chases)
    local meleeForm = activeForm == "bear" or activeForm == "cat"
    local fleeForm = ui.mode.forms == 1 and meleeForm
    if not fleeForm then unit.fleeingAwayRestart() end
    -- Out of reach (unit.outOfReach): Bear or Cat hands over to Caster Form while nothing is in melee with you and
    -- mana may go on Wrath or Moonfire; back to the toggle's form once the target comes near
    local reachDist, reachRise
    if meleeForm and #enemies.yards5 == 0 then reachDist, reachRise = unit.outOfReach("target") end
    local reachSwap = false
    if reachDist and (spendOnDamage("wrath", "target") or spendOnDamage("moonfire", "target")) then
        activeForm = casterForm()
        reachSwap = true
        if not var.reachSaid then
            ui.debug(("Out of reach: %s %.0f yd, %.0f yd up or down, no closer while you moved, fighting from range"):format(
                unit.name("target") or "target", reachDist, reachRise or 0))
            var.reachSaid = true
        end
    elseif var.reachSaid then
        ui.debug("Back in reach")
        var.reachSaid = nil
    end
    -- A fleeing target (unit.fleeingAway): out of Cat or Bear while no other enemy is in melee with you; Cat tries Feral
    -- Charge (Cat) first once it's 8+ yd ahead
    var.fleeChase = false
    local fleeWaiting = false
    if fleeForm and not reachDist then
        local othersInMelee = false
        for i = 1, #enemies.yards5 do
            if not unit.isUnit(enemies.yards5[i], "target") then othersInMelee = true break end
        end
        local chase, waiting = unit.fleeingAway("target")
        -- Feral Charge (Cat) can reach it: the charge goes first, staying in Cat, and the wait starts over
        if chase and activeForm == "cat" and catChargeReady("target") then
            chase, waiting = false, false
            unit.fleeingAwayRestart()
        end
        local canSpend = (chase or waiting) and (spendOnDamage("moonfire", "target") or spendOnDamage("wrath", "target"))
        var.fleeChase = not othersInMelee and chase and canSpend and true or false
        -- Already out of form (a heal, say) while the wait runs: stay out rather than shift in and straight back
        fleeWaiting = (not othersInMelee and waiting and canSpend and not buff.bearForm.exists() and not buff.catForm.exists())
            and true or false
    end
    if fleeWaiting then activeForm = casterForm() end
    -- Caster Form is fighting your target from range for a Bear or Cat player: the Caster list sticks to it
    var.rangeTarget = reachSwap or fleeWaiting or var.fleeChase or false
    if var.fleeChase then
        activeForm = casterForm()
        if var.fleeSaid ~= unit.guid("target") then
            ui.debug(("Fleeing: %s %.0f yd, got away from melee, finishing it from range"):format(
                unit.name("target") or "target", unit.distance("target")))
            var.fleeSaid = unit.guid("target")
        end
    end

    -- Low on Energy/Rage, so leaving Cat or Bear Form to heal doesn't waste much
    noShapeshiftPower = ((not buff.catForm.exists() or energy < ui.value("Break Form for Heals Below Energy"))
        and (not buff.bearForm.exists() or rage < ui.value("Break Form for Heals Below Rage")))
        or not unit.inCombat()
    -- In combat out of the toggle's Cat or Bear Form without the mana to shift back: mana is kept for the form
    -- (no Faerie Fire, no Rejuvenation; heals from the Regrowth threshold down still go out)
    local formCost = shiftBackCost()
    savingForForm = unit.inCombat() and not inForm and not buff.moonkinForm.exists() and formCost > 0
        and not power.mana.affordable(formCost)
end

--------------------
--- Action Lists ---
--------------------
-- Action List - Buffs
actionList.Buffs = function()
    -- Out of combat, resting too (the option picks who). A heal you want goes first: buffing at low health
    -- (after a res, say) spends the mana the heal needs.
    if unit.inCombat() or healWanted() then return false end
    -- * Mark of the Wild
    if ui.checked("Mark of the Wild") then
        local markUnit = units.castOn("Mark of the Wild", needsMarkOfTheWild, cast.able.markOfTheWild)
        if markUnit and casterCast("markOfTheWild", markUnit, "Mark of the Wild" .. onName(markUnit)) then return true end
    end
    -- * Thorns
    -- Tanks first, where it does the most
    if ui.checked("Thorns") then
        local thornUnit = units.castOn("Thorns", needsThorns, cast.able.thorns, { roles = { "TANK" } })
        if thornUnit and casterCast("thorns", thornUnit, "Thorns" .. onName(thornUnit)) then return true end
    end
end -- End Action List - Buffs


-- Action List - Forms: Aquatic and Travel Form out of combat, then the form the Forms toggle picks.
-- Runs after Buffs, Defensive and Utility, so a buff or heal that needs Caster Form goes first; the
-- toggle's form waits out the GCD and any cast so it doesn't shift in just before one of those leaves again.
actionList.Forms = function()
    -- * Travelling mode
    -- The travel forms only, never the toggle's form
    if var.travelMode and not unit.inCombat() then return travelForms() end
    -- * Aquatic Form
    -- Only under water (breath bar up); keepAquatic below holds it while you swim on
    if not unit.inCombat() and aquaticSwim(AQUATIC_LEAD) and unit.breathBar() and cast.able.aquaticForm()
        and not buff.aquaticForm.exists() and not buff.prowl.exists() and unit.moving() and unit.movingTime() > 2
        and power.mana.affordable(cast.cost.aquaticForm(), shiftBackCost())
    then
        if buff.catForm.exists() or buff.bearForm.exists() or buff.travelForm.exists() or buff.moonkinForm.exists() then
            if unit.cancelFormFor(spell.aquaticForm) then return true end
        end
        if castTravelForm("aquaticForm", "Aquatic Form") then return true end
    end
    -- * Travel Form (the option)
    if ui.checked("Travel Form") and not unit.inCombat() and not unit.mounted()
        and not unit.swimming() and not unit.falling() and cast.able.travelForm()
        and not buff.travelForm.exists() and not buff.prowl.exists()
        and unit.moving() and unit.movingTime() > 2 and not unit.anyInAggroRange()
    then
        if buff.catForm.exists() or buff.bearForm.exists() or buff.moonkinForm.exists() then
            if unit.cancelFormFor(spell.travelForm) then return true end
        end
        if castTravelForm("travelForm", "Travel Form") then return true end
    end
    -- * Form from the Forms toggle
    local keepAquatic = buff.aquaticForm.exists() and aquaticSwim(0)
    if keepAquatic or buff.travelForm.exists() or unit.gcd() > 0 or unit.isCasting("player") then return false end
    -- Just left a form for a heal that hasn't gone out yet: wait for it rather than shift straight back
    if var.leftFormForHealAt and util.time() - var.leftFormForHealAt < HEAL_SHIFT_HOLD then return false end
    if var.bashShiftAt and util.time() - var.bashShiftAt < BASH_SHIFT_HOLD then return false end
    if not ((unit.moving() and unit.movingTime() > ui.value("Shift Wait Time")) or unit.inCombat() or unit.anyInAggroRange(5)) then
        return false
    end
    -- Out of combat with no enemy in aggro range, stay out of form while you still want a heal (no shift per heal)
    if not unit.inCombat() and not unit.anyInAggroRange() and healWanted() then return false end
    -- * Bear, Cat or Moonkin Form
    local shape = SHAPE_FORMS[activeForm]
    if shape and cast.able[shape.key]() and not buff[shape.key].exists() then
        if cast[shape.key]() then
            ui.debug("Casting " .. shape.name)
            return true
        end
    end
    -- * Caster Form
    if activeForm == "caster" and (buff.bearForm.exists() or buff.catForm.exists() or buff.moonkinForm.exists()) then
        if unit.cancelForm() then
            ui.debug("Casting Caster Form")
            return true
        end
    end
end -- End Action List - Forms

-- Action List - Defensive
actionList.Defensive = function()
    if not ui.useDefensive() then return false end
    -- Grouped: your own heals with Self Heal In Group, or while no one else heals (no healer, or yours is dead or away)
    local inGroupOk = not unit.inGroup() or ui.checked("Self Heal In Group") or not unit.groupHealer()
    -- * Remove Curse
    if ui.checked("Remove Curse") and not unit.inCombat() then
        local cursed = units.castOn("Remove Curse", cast.dispel.removeCurse, cast.able.removeCurse)
        if cursed and casterCast("removeCurse", cursed, "Remove Curse" .. onName(cursed)) then return true end
    end
    if unit.inCombat() then
        -- * Barkskin
        if ui.checked("Barkskin") and cast.able.barkskin() and unit.hp() <= ui.value("Barkskin") then
            if cast.barkskin() then
                ui.debug("Casting Barkskin")
                return true
            end
        end
        -- * Frenzied Regeneration
        -- Spends Rage, so only with some to spend
        if ui.checked("Frenzied Regeneration") and buff.bearForm.exists() and cast.able.frenziedRegeneration()
            and unit.hp() <= ui.value("Frenzied Regeneration") and rage >= 10
        then
            if cast.frenziedRegeneration() then
                ui.debug("Casting Frenzied Regeneration")
                return true
            end
        end
        -- * Nature's Grasp
        -- Escape tool, the root breaks on damage (castable while shapeshifted)
        if ui.checked("Nature's Grasp") and cast.able.naturesGrasp() and not buff.naturesGrasp.exists("player")
            and unit.hp() <= ui.value("Nature's Grasp") and unit.chased(10)
        then
            if cast.naturesGrasp("player") then
                ui.debug("Casting Nature's Grasp")
                return true
            end
        end
        -- * Dash
        -- Escape tool in Cat Form
        if ui.checked("Dash") and buff.catForm.exists() and cast.able.dash() and not buff.dash.exists()
            and unit.hp() <= ui.value("Dash") and unit.chased(10)
        then
            if cast.dash() then
                ui.debug("Casting Dash")
                return true
            end
        end
        -- * Entangling Roots
        -- Fleeing enemies; only already out of form, on a target that outlives the root and a
        -- Wrath, with a heal's mana kept. A mob running in fear (not the low-health flee) only with Forms on Auto.
        local loose = unit.isFleeing("target")
        if ui.checked("Entangling Roots") and not inForm and cast.able.entanglingRoots("target")
            and (loose == "flee" or (loose == "fear" and ui.mode.forms == 1))
            and unit.valid("target") and unit.hp("target") < 100 and not debuff.entanglingRoots.exists("target")
            and unit.distance("target") > 8 and not unit.moving()
            and unit.livesFor("target", cast.time.entanglingRoots() + cast.time.wrath())
            and power.mana.affordable(cast.cost.entanglingRoots(), healCost())
        then
            if casterCast("entanglingRoots", "target", "Entangling Roots", freeDPS) then return true end
        end
        -- * Bash (low health stun)
        if ui.checked("Bash") and unit.hp() <= ui.value("Bash") and buff.bearForm.exists() and cast.able.bash(dyn5) then
            if cast.bash(dyn5) then
                ui.debug("Casting Bash [Defensive]")
                return true
            end
        end
        -- * Cower
        -- In a group, when the mob you fight turns on you in Cat Form (that mob's threat: another one
        -- on you isn't helped by cowering this one)
        if ui.checked("Cower") and unit.inGroup() and buff.catForm.exists() and cast.able.cower(dyn5)
            and unit.threatStatus(dyn5) >= 2 and unit.role("player") ~= "TANK" and unit.isTankInRange()
        then
            if cast.cower(dyn5) then
                ui.debug("Casting Cower")
                return true
            end
        end
    end
    -- * Heals
    -- You first, then the Heal Others pick (healOther) at the same thresholds, by health after the
    -- heals already on their way (unit.hpAfterHeals): a heal about to land covers its gap
    -- * Healing Touch
    -- The big heal, leaves any form regardless of Energy/Rage. Without the mana to shift back too, only at
    -- or below Emergency Below. Nature's Swiftness (off the GCD) makes it instant.
    if ui.checked("Healing Touch") and not cast.current.healingTouch() then
        local selfLow = inGroupOk and unit.hpAfterHeals() <= ui.value("Healing Touch")
        local otherLow = healOther(nil, ui.value("Healing Touch")) ~= nil
        if (selfLow or otherLow) and ui.checked("Nature's Swiftness") and unit.inCombat() and not inForm
            and not buff.moonkinForm.exists() and cast.able.naturesSwiftness() and not buff.naturesSwiftness.exists()
        then
            if cast.naturesSwiftness() then
                ui.debug("Casting Nature's Swiftness")
                return true
            end
        end
        if not unit.moving() or buff.naturesSwiftness.exists() then
            local leaves, emergency = healingTouchLeaves("player")
            if selfLow and leaves and cast.able.healingTouch("player") then
                if not buff.naturesSwiftness.exists() and stunFirst() then return true end
                if casterCast("healingTouch", "player", "Healing Touch", freeHeal, emergency, true) then return true end
            end
            local other = otherLow and healOther("healingTouch", ui.value("Healing Touch"))
            if other then
                leaves, emergency = healingTouchLeaves(other)
                if leaves and casterCast("healingTouch", other, "Healing Touch" .. onName(other), freeHeal, emergency, true) then
                    return true
                end
            end
        end
    end
    -- * Swiftmend / Regrowth
    -- Leaves Cat or Bear Form only when Energy/Rage is low or the heal is free
    if ui.checked("Regrowth") and (freeHeal or noShapeshiftPower) then
        local threshold = ui.value("Regrowth")
        local regrowthNow = not cast.current.regrowth() and not unit.moving()
        if inGroupOk and unit.hpAfterHeals() <= threshold then -- you
            if cast.able.swiftmend("player") and hasHot("player") then
                if casterCast("swiftmend", "player", "Swiftmend", freeHeal, false, true) then return true end
            end
            if regrowthNow and cast.able.regrowth("player") and noRegrowth("player") then
                if stunFirst() then return true end
                if casterCast("regrowth", "player", "Regrowth", freeHeal, false, true) then return true end
            end
        end
        local other = healOther("swiftmend", threshold, hasHot) -- then the Heal Others pick
        if other and casterCast("swiftmend", other, "Swiftmend" .. onName(other), freeHeal, false, true) then return true end
        other = regrowthNow and healOther("regrowth", threshold, noRegrowth) or nil
        if other and casterCast("regrowth", other, "Regrowth" .. onName(other), freeHeal, false, true) then return true end
    end
    -- * Healing Touch (out of combat)
    -- Out of combat and standing still, one Healing Touch at the Rejuvenation threshold instead (more health for the
    -- mana). While moving, Rejuvenation.
    if ui.checked("Healing Touch") and ui.checked("Rejuvenation") and not unit.inCombat() and not unit.moving()
        and not cast.current.healingTouch()
    then
        if inGroupOk and unit.hpAfterHeals() <= ui.value("Rejuvenation") and cast.able.healingTouch("player") then
            if casterCast("healingTouch", "player", "Healing Touch [Out of combat]", freeHeal, false, true) then return true end
        end
        local other = healOther("healingTouch", ui.value("Rejuvenation"))
        if other and casterCast("healingTouch", other, "Healing Touch [Out of combat]" .. onName(other), freeHeal, false, true) then return true end
    end
    -- * Rejuvenation
    -- In combat only when already out of Cat, Bear and Moonkin Form (too slow for two shifts). Recast
    -- only once gone (a recast throws away its last tick; Bloom heals when it runs out). Out of combat only on the
    -- move: standing still, the Healing Touch above heals more for the mana and waits for it. Not while saving
    -- mana for the form: back in it the fight ends sooner than the ticks heal.
    local rejuvenationNow = unit.inCombat() or unit.moving() or not ui.checked("Healing Touch")
    if ui.checked("Rejuvenation") and rejuvenationNow and not savingForForm
        and (not unit.inCombat() or not (inForm or buff.moonkinForm.exists()))
    then
        if unit.hpAfterHeals() <= ui.value("Rejuvenation") and rejuvenationDue("player") and not buff.clearcasting.exists()
            and inGroupOk and cast.able.rejuvenation("player")
        then
            if casterCast("rejuvenation", "player", "Rejuvenation", freeHeal, false, true) then return true end
        end
        local other = healOther("rejuvenation", ui.value("Rejuvenation"), rejuvenationDue)
        if other and casterCast("rejuvenation", other, "Rejuvenation" .. onName(other), freeHeal, false, true) then return true end
    end
    -- * Cure Poison
    -- Abolish Poison once learned; after the heals, so a form left for a heal casts the heal first. In
    -- combat only while already out of Cat or Bear Form (it rides along with a heal, never costs its own shifts).
    if ui.checked("Cure Poison") and (not unit.inCombat() or not inForm) then
        if spell.abolishPoison.known() then
            local poisoned = units.castOn("Cure Poison", function(thisUnit)
                return not buff.abolishPoison.exists(thisUnit) and cast.dispel.abolishPoison(thisUnit)
            end, cast.able.abolishPoison)
            if poisoned and casterCast("abolishPoison", poisoned, "Abolish Poison" .. onName(poisoned)) then return true end
        else
            local poisoned = units.castOn("Cure Poison", cast.dispel.curePoison, cast.able.curePoison)
            if poisoned and casterCast("curePoison", poisoned, "Cure Poison" .. onName(poisoned)) then return true end
        end
    end
end -- End Action List - Defensive

-- Action List - Utility: bringing group members back, taunts and crowd control
actionList.Utility = function()
    -- * Revive (out of combat, 10 sec cast)
    -- The dead player the Revive option picks
    if ui.checked("Revive") and not unit.inCombat() and not unit.moving() then
        local thisUnit = units.castOn("Revive", nil, cast.able.revive.dead, { self = false, dead = true })
        if thisUnit then
            if inForm or buff.moonkinForm.exists() then
                if unit.cancelFormFor(spell.revive) then return true end
            elseif cast.revive.dead(thisUnit) then
                ui.debug("Casting Revive on " .. unit.name(thisUnit))
                return true
            end
        end
    end
    if not unit.inCombat() then return false end
    -- * Rebirth (in combat)
    -- The option's pick, tanks then healers first
    if ui.checked("Rebirth") and not unit.moving() then
        local thisUnit = units.castOn("Rebirth", nil, cast.able.rebirth.dead, { self = false, dead = true, roles = { "TANK", "HEALER" } })
        if thisUnit then
            if inForm or buff.moonkinForm.exists() then
                if unit.cancelFormFor(spell.rebirth) then return true end
            elseif cast.rebirth.dead(thisUnit) then
                ui.debug("Casting Rebirth on " .. unit.name(thisUnit))
                return true
            end
        end
    end
    -- * Growl
    -- An enemy in melee range attacking someone else
    -- Growl, Challenging Roar and Hibernate go to mobs that aren't your target: not out of combat (targetOnly)
    if ui.checked("Growl") and not targetOnly and unit.inGroup() and buff.bearForm.exists() and cast.able.growl() then
        local thisUnit = enemies.first(enemies.yards5, unit.attackingOthers)
        if thisUnit and cast.growl(thisUnit) then
            ui.debug("Casting Growl on " .. unit.name(thisUnit))
            return true
        end
    end
    -- * Challenging Roar
    -- Several enemies around you attacking others
    if ui.checked("Challenging Roar") and not targetOnly and unit.inGroup() and buff.bearForm.exists() and cast.able.challengingRoar()
        and enemies.count(enemies.yards10, unit.attackingOthers) >= ui.value("Challenging Roar")
    then
        if cast.challengingRoar() then
            ui.debug("Casting Challenging Roar")
            return true
        end
    end
    -- * Hibernate
    -- A Beast or Dragonkin add while you fight your target (Caster/Moonkin Form only), not while one is
    -- still casting (its debuff isn't there yet)
    if ui.checked("Hibernate") and not targetOnly and not inForm and not unit.moving() and debuff.hibernate.count() == 0
        and not cast.current.hibernate() and #enemies.yards30 > 1
    then
        local thisUnit = enemies.first(enemies.yards30, hibernateTarget)
        if thisUnit and cast.hibernate(thisUnit) then
            ui.debug("Casting Hibernate on " .. unit.name(thisUnit))
            return true
        end
    end
end -- End Action List - Utility

-- Action List - Interrupts
actionList.Interrupts = function()
    if not (ui.useInterrupt()) then return false end
    local thisUnit
    local inBear = buff.bearForm.exists()
    local interruptAt = ui.value("Interrupt At")
    -- * Feral Charge (Bear)
    -- 8 to 25 yards
    if ui.checked("Feral Charge - Int") and inBear then
        local chargeKey = bearChargeKey()
        if cast.able[chargeKey]() then
            enemies.get(CHARGE_MAX)
            thisUnit = enemies.first(enemies.yards25, function(thisUnit)
                return mayFight(thisUnit) and unit.distance(thisUnit) >= CHARGE_MIN and unit.interruptable(thisUnit, interruptAt)
                    and cast.able[chargeKey](thisUnit)
            end)
            if thisUnit and cast[chargeKey](thisUnit) then
                ui.debug("Casting Feral Charge on " .. unit.name(thisUnit))
                return true
            end
        end
    end
    -- * Bash
    if ui.checked("Bash - Int") and (inBear or ui.checked("Bash - Shift to Bear")) and cd.bash.remain() == 0 then
        thisUnit = enemies.first(enemies.yards5f, function(thisUnit)
            return mayFight(thisUnit) and unit.interruptable(thisUnit, interruptAt) and (not inBear or cast.able.bash(thisUnit))
        end)
        if thisUnit then
            -- Bash requires Bear Form; only shift when the player allowed it.
            if not inBear then
                if cast.able.bearForm() and cast.bearForm() then
                    var.bashShiftAt = util.time()
                    ui.debug("Shifting to Bear Form for Bash interrupt")
                    return true
                end
            elseif cast.bash(thisUnit) then
                var.bashShiftAt = nil
                ui.debug("Casting Bash on " .. unit.name(thisUnit))
                return true
            end
        end
    end
end -- End Action List - Interrupts

-- Action List - Cooldowns
actionList.Cooldowns = function()
    -- * Innervate
    -- Mana management, not gated by the Cooldown toggle. Not from Prowl: it leaves Cat Form and Prowl, and the opener
    -- goes first (2026-11-27: sent 0.2 s into a pull before Ravage, then a Rake opener and a Cat Form recast)
    if ui.checked("Innervate") and not buff.prowl.exists() and cast.able.innervate("player") and mana <= ui.value("Innervate") then
        if cast.innervate("player") then
            ui.debug("Casting Innervate")
            return true
        end
    end
end -- End Action List - Cooldowns

-- Action List - Bear Opener: Enrage, Demoralizing Roar, then Maul, in that order. Each cast.opener
-- line waits its turn; a step whose condition is false is passed over.
actionList.BearOpener = function()
    if not buff.bearForm.exists() then return false end
    if not unit.valid("target") or unit.deadOrGhost("target") or unit.distance("target") >= 5 then return false end
    -- * Enrage
    if not buff.enrage.exists() and rage < 10 then
        if cast.opener.enrage() then
            ui.debug("Casting Enrage [Opener]")
            return true
        end
    end
    -- * Demoralizing Roar
    if debuff.demoralizingRoar.refreshCount(10) > 0 then
        if cast.opener.demoralizingRoar.aoe(10) then
            ui.debug("Casting Demoralizing Roar [Opener]")
            return true
        end
    end
    -- * Maul
    if cast.opener.maul("target") then
        ui.debug("Casting Maul [Opener]")
        return true
    end
end -- End Action List - Bear Opener

-- Action List - Bear Form
actionList.BearForm = function()
    -- No Enrage in combat: its armor loss costs more than its Rage (the sim's; opener and precombat only)
    local lacerateStacks = debuff.lacerate.stack(dyn5)
    -- * Primal Bite (talent)
    -- High threat on a 6 sec cooldown
    if cast.able.primalBite(dyn5) then
        if cast.primalBite(dyn5) then
            ui.debug("Casting Primal Bite")
            return true
        end
    end
    -- * Demoralizing Roar
    -- An AoE around the player (10 yards), when any enemy in reach needs it, not
    -- just the target. As an AoE cast it won't go off while a mob that isn't fighting us is in reach.
    if cast.able.demoralizingRoar.aoe(10) and debuff.demoralizingRoar.refreshCount(10) > 0 then
        if cast.demoralizingRoar.aoe(10) then
            ui.debug("Casting Demoralizing Roar")
            return true
        end
    end
    -- * Swipe (hits 3)
    -- From 2 enemies once the target bleeds, anyone's bleed (Rend and Tear raises Swipe), else 3
    -- (the sim's rule)
    if cast.able.swipe() and ui.useAOE(8, bleeding(dyn5) and 2 or 3) then
        if cast.swipe() then
            ui.debug("Casting Swipe")
            return true
        end
    end
    -- * Lacerate
    -- A bleed (Rend and Tear) with high threat, and the filler for every global cooldown, 5 stacks or not
    -- (the sim's); stacking up starts only on a target that lives 6+ sec
    if cast.able.lacerate(dyn5) and (lacerateStacks > 0 or unit.ttd(dyn5) > 6)
        and not noBleeds(dyn5)
    then
        if cast.lacerate(dyn5) then
            ui.debug("Casting Lacerate")
            return true
        end
    end
    -- * Swipe (bleed-immune, or no Lacerate)
    -- Takes Lacerate's global cooldown on a mob bleeds can't hit, from 30 Rage, and is the filler before Lacerate is
    -- known (the sim's)
    if cast.able.swipe() and (not spell.lacerate.known() or unit.bleedImmune(dyn5) and rage >= 30) then
        if cast.swipe() then
            ui.debug(spell.lacerate.known() and "Casting Swipe [Bleed Immune]" or "Casting Swipe [No Lacerate]")
            return true
        end
    end
    -- * Maul
    -- On the next swing, keeping Rage for Primal Bite when it's nearly ready, and with 3+ enemies for the Swipe
    -- after it. From 10 Rage with 2+ enemies on two Feral Instinct or Blood Frenzy points, else 15 (the sim's).
    local reserve = (spell.primalBite.known() and cd.primalBite.remain() < 2) and 20 or 0
    local floor = (ui.useAOE(8, 2) and (talent.rank.feralInstinct >= 2 or talent.rank.bloodFrenzy >= 2)) and 10 or 15
    local swipeAfter = spell.swipe.known() and ui.useAOE(8, 3)
    if cast.able.maul(dyn5) and rage >= floor + reserve
        and (not swipeAfter or rage >= cast.cost.maul() + cast.cost.swipe())
    then
        if cast.maul(dyn5) then
            ui.debug("Casting Maul")
            return true
        end
    end
end -- End Action List - Bear Form

-- Action List - Cat Opener (Stealth + Non-Stealth)
actionList.CatOpener = function()
    var.openerHold = false
    if not buff.catForm.exists() then return false end
    if not unit.valid("target") or unit.deadOrGhost("target") or unit.distance("target") >= 5 then
        unit.behindWaitRestart() -- the time to get behind starts again on reaching melee range
        return false
    end
    if unit.player("target") then return false end

    -- * Tiger's Fury before the opening hit
    if ui.checked("Tiger's Fury") and cast.able.tigersFury() and not buff.tigersFury.exists() then
        if cast.tigersFury() then
            ui.debug("Casting Tiger's Fury [Opener]")
            return true
        end
    end

    -- * Stealth Opener
    -- The first learned opener from the Cat Opener option on. A behind-only one waits (stealthWait),
    -- then gives way to the next; a learned pick that isn't castable yet is waited for, not swapped.
    if buff.prowl.exists() then
        local behind = unit.isBehind("target")
        local passed
        for i = ui.value("Cat Opener"), #STEALTH_OPENERS do
            local key = STEALTH_OPENERS[i]
            local name = STEALTH_OPENER_NAMES[key]
            -- No Rake on a bleed-immune mob (it misses in full); Pounce still stuns and gives its combo point
            if spell[key].known() and not (OPENS_BEHIND[key] and passed) and not (key == "rake" and noBleeds("target")) then
                if OPENS_BEHIND[key] and not behind then
                    if stealthWait(name) then
                        var.openerHold = true
                        return false
                    end
                    passed = name
                else
                    if not cast.able[key]("target") then return openerWaits(key) end
                    if cast[key]("target") then
                        ui.debug(("Casting %s [Stealth Opener%s]"):format(name, passed and (", not behind for " .. passed) or ""))
                        return true
                    end
                    return false
                end
            end
        end
        return false
    end

    -- * Non-Stealth Opener
    -- Behind, Shred; in front, Rake (not on a bleed-immune mob, fodder or one dying within 6 sec),
    -- else Claw
    local behindTarget = unit.isBehind("target")
    -- In front, with a behind opener picked (any Cat Opener but Rake): the same time to step behind it as from Prowl
    if not behindTarget and spell.shred.known() and ui.value("Cat Opener") < #STEALTH_OPENERS - 1
        and stealthWait("Shred")
    then
        var.openerHold = true
        return false
    end
    -- * Shred (from behind)
    if behindTarget and spell.shred.known() then
        if cast.able.shred("target") and cast.shred("target") then
            ui.debug("Casting Shred [Opener]")
            return true
        end
        return openerWaits("shred")
    end
    -- * Rake (from the front)
    if spell.rake.known() and not noBleeds("target") and unit.ttd("target") > 3 then
        if cast.able.rake("target") and cast.rake("target") then
            ui.debug("Casting Rake [Opener]")
            return true
        end
        return openerWaits("rake")
    end
    -- * Claw (fallback)
    if cast.able.claw("target") then
        if cast.claw("target") then
            ui.debug("Casting Claw [Opener]")
            return true
        end
        return false
    end
    return openerWaits("claw")
end -- End Action List - Cat Opener

-- Action List - Cat Form
actionList.CatForm = function()
    -- The talents the sim's numbers depend on. Without Shredding Attacks, Shred costs 60 Energy to Claw's 45, so Claw
    -- is the paid builder even from behind (a Clearcasting Shred is free either way).
    local clawBuilds = talent.rank.shreddingAttacks == 0 or not spell.shred.known()
    local build = catBuild(talent.rank.bloodFrenzy, clawBuilds)
    local tune = CAT_TUNING[build]
    local cl = cleave and CLEAVE_TUNING[#cleave][build] or nil -- the cleave row, in a cleave
    -- A held switch (var.cleavePick) with none of your points while another enemy has more than cl.switchCP: they went
    -- up after the switch (a crit, a builder still landing), so a builder here would throw them away; back to them
    -- (2026-11-27 13:24:45: Rake on the switch at 3, switchCP 2)
    if cl and not switching and comboPoints == 0 and var.cleavePick ~= nil and unit.isUnit(dyn5, var.cleavePick) then
        for i = 1, #cleave do
            if power.comboPoints(cleave[i]) > cl.switchCP then
                ui.debug("Cleave: back to " .. unit.name(cleave[i]) .. " (your combo points are there)")
                var.cleavePick, dyn5 = cleave[i], cleave[i]
                comboPoints = power.comboPoints(dyn5)
                break
            end
        end
    end -- End cleave switch check
    local thisUnit = dyn5
    local ttd = unit.ttd(thisUnit)
    local behind = unit.isBehind(thisUnit)
    local finish = spell.ferociousBite.kills(thisUnit)
    local ripUp = debuff.rip.exists(thisUnit)
    -- No bleeds on it: no Rake or Rip, Ferocious Bite is the finisher
    local bleedImmune = noBleeds(thisUnit)
    -- Fight left for a new Rip to pay off: 8 sec (the sim's), 6 while Rip is the only finisher
    local ripTime = spell.ferociousBite.known() and 8 or 6
    local keepsBiteEnergy = spell.predatoryDiscipline.known()

    -- * Ferocious Bite
    -- Finish Him!
    if finish and cast.able.ferociousBite(thisUnit) and energy >= 35 then
        if cast.ferociousBite(thisUnit) then
            ui.debug("Casting Ferocious Bite [Finish Him!]")
            return true
        end
    end
    -- * Tiger's Fury
    -- +15% Physical damage (bleeds included) on cooldown; costs nothing
    if ui.checked("Tiger's Fury") and cast.able.tigersFury() and not buff.tigersFury.exists() then
        if cast.tigersFury() then
            ui.debug("Casting Tiger's Fury")
            return true
        end
    end
    -- * Shifting Power (talent)
    -- 40 Energy for mana, at or below the sim's Energy ceiling (53), keeping a heal's and
    -- the shift back's mana, and the option's share of max mana (so the next pull doesn't start empty)
    if ui.checked("Shifting Power") and cast.able.shiftingPower() and energy <= 53 and not buff.clearcasting.exists()
        and power.mana.affordable(cast.cost.shiftingPower(),
            math.max(healCost() + cast.cost.catForm(), power.mana.max() * ui.value("Shifting Power") / 100))
    then
        if cast.shiftingPower() then
            ui.debug("Casting Shifting Power")
            return true
        end
    end

    -- Finishers, in the sim's order
    -- * Ferocious Bite
    -- The normal Bite (untagged; the talent's mid-fight one is [Predatory Discipline]). Ferocious Bite spends all your
    -- Energy unless Predatory Discipline keeps it, so without the talent only at the end of the fight: in the last
    -- second on 2+ combo points, or once a Rip wouldn't pay off, on 5 (cleave: CLEAVE_TUNING) and at most 55 Energy
    -- (more goes on a builder first)
    if cast.able.ferociousBite(thisUnit) and ((ttd <= 1 and comboPoints >= 2)
        or ((ttd < ripTime or bleedImmune) and comboPoints >= (cl and cl.biteCP or 5) and (keepsBiteEnergy or energy <= 55)))
    then
        if cast.ferociousBite(thisUnit) then
            ui.debug("Casting Ferocious Bite")
            return true
        end
    end
    -- * Cleave
    -- Move to another enemy in the pack for its Rake (or Rip) when the sim would (cleaveSwitch); the switch
    -- holds next ticks (var.cleavePick) and the list runs again on it now
    if cl and not switching then
        local other = cleaveSwitch(thisUnit, cl, ttd)
        if other then
            ui.debug("Cleave: switching to " .. unit.name(other))
            var.cleavePick, dyn5 = other, other
            comboPoints = power.comboPoints(other)
            switching = true
            local acted = actionList.CatForm()
            switching = false
            return acted
        end
    end
    -- * Ferocious Bite (Predatory Discipline)
    -- With Predatory Discipline, Bite mid-fight while Rip has time left, at the sim's Energy for your talents and
    -- combo points (CAT_TUNING). Builders pool for it meanwhile. In a cleave, only on the builds the sim Bites
    -- with there (CLEAVE_TUNING's bite).
    local poolForBite = false
    local biteNeed, biteRip
    if not cl then
        local normal = comboPoints >= 5 and 60 or tune.bite4
        biteNeed = normal and (buff.clearcasting.exists() and 45 or normal)
        biteRip = (tune.shortRipLeft and unit.combatTime() + ttd <= 60) and tune.shortRipLeft or tune.ripLeft
    elseif cl.bite then
        biteNeed, biteRip = buff.clearcasting.exists() and cl.bite[2] or cl.bite[1], cl.bite[3]
    end
    if keepsBiteEnergy and biteNeed and comboPoints >= 4
        and ((ripUp and debuff.rip.remain(thisUnit) >= biteRip) or bleedImmune)
    then
        local need = biteNeed
        if energy >= need and cast.able.ferociousBite(thisUnit) then
            if cast.ferociousBite(thisUnit) then
                ui.debug("Casting Ferocious Bite [Predatory Discipline]")
                return true
            end
        end
        poolForBite = true
    end
    -- * Clearcasting
    -- The free hit goes on Shred, ahead of the bleeds and even while pooling for a Bite (the sim's order)
    if freeDPS and behind and cast.able.shred(thisUnit) then
        if cast.shred(thisUnit) then
            ui.debug("Casting Shred [Clearcasting]")
            return true
        end
    end
    -- * Rip
    -- Rip once it's gone (a recast throws the ticks left away), at 4 combo points: Forever counts attack power for 4 at
    -- most. A 5th is built first (except on two Blood Frenzy points without Shifting Power) when one more builder and
    -- Rip fit in the Energy plus a tick (the sim's). In a cleave at CLEAVE_TUNING's combo points, no 5th.
    if not ripUp and not bleedImmune and ttd > ripTime and comboPoints >= (cl and cl.ripCP or 4) and cast.able.rip(thisUnit) then
        local buildsFifth = not cl and (tune.fifthCP == true or (tune.fifthCP == "shiftingPower" and spell.shiftingPower.known()))
        local builder = clawBuilds and "claw" or (behind and "shred") or nil
        local oneMore = buildsFifth and builder ~= nil and comboPoints < 5 and ttd >= ripTime + 1
            and cast.able[builder](thisUnit) and energy + 10 >= cast.cost[builder]() + cast.cost.rip()
        if not oneMore and cast.rip(thisUnit) then
            ui.debug(("Casting Rip [%d combo points]"):format(comboPoints))
            return true
        end
    end
    -- * Rip (hold the combo points)
    -- Before Ferocious Bite Rip is the only finisher: with its last tick due, hold the combo points for the
    -- recast rather than build past 5 (not near the Energy cap, which the wait would waste)
    if comboPoints == 5 and not spell.ferociousBite.known() and ttd > ripTime + 2 and energy < 80
        and ripUp and debuff.rip.remain(thisUnit) < 2
    then
        return false
    end

    -- Combo Point Builders
    -- Ravage (from Prowl)
    if buff.prowl.exists() and behind and cast.able.ravage(thisUnit) then
        if cast.ravage(thisUnit) then
            ui.debug("Casting Ravage")
            return true
        end
    end
    -- * Rake
    -- Keep a bleed up on anything that lives long enough (Rend and Tear: 3 sec, in a cleave CLEAVE_TUNING's rakeLife);
    -- recast once it's gone (see Rip)
    if cast.able.rake(thisUnit) and not debuff.rake.exists(thisUnit) and ttd > (cl and cl.rakeLife or 3) and not bleedImmune then
        if cast.rake(thisUnit) then
            ui.debug("Casting Rake")
            return true
        end
    end
    if poolForBite then return false end -- Energy kept for the Predatory Discipline Bite
    -- * Swipe (multi-target)
    if cast.able.swipeCat() and ui.useAOE(8, 3) then
        if cast.swipeCat() then
            ui.debug("Casting Swipe")
            return true
        end
    end
    -- * The paid builder
    -- Claw without Shredding Attacks (clawBuilds), else Shred from behind; held to pool Energy once
    -- the combo points are nearly there (paidBuilderFits; in a cleave only at 5, below CLEAVE_TUNING's Energy)
    if paidBuilderFits(comboPoints, tune, cl) then
        if clawBuilds and cast.able.claw(thisUnit) then
            if cast.claw(thisUnit) then
                ui.debug("Casting Claw")
                return true
            end
        end
        if not clawBuilds and behind and cast.able.shred(thisUnit) then
            if cast.shred(thisUnit) then
                ui.debug("Casting Shred")
                return true
            end
        end
    end
    -- * Claw (in front)
    -- Claw where Shred can't land (in front of the target), once there's the Energy Shred would cost (the sim's)
    if not clawBuilds and not behind and energy >= cast.cost.shred() and cast.able.claw(thisUnit) then
        if cast.claw(thisUnit) then
            ui.debug("Casting Claw [In Front]")
            return true
        end
    end
end -- End Action List - Cat Form

-- Action List - Caster Form (and Moonkin Form)
actionList.CasterForm = function()
    -- Left Bear or Cat for your target (out of reach or fleeing): every spell at it, never BR's own pick
    local thisUnit = var.rangeTarget and "target" or dyn30
    local ttd = unit.ttd(thisUnit)
    -- * Hurricane
    -- No cooldown on Forever; channel it into a pack. Not while finishing your target from range (it lands
    -- where the most enemies are, fighting or not)
    local why = ui.checked("Hurricane") and not var.rangeTarget and not unit.moving() and spendOnDamage("hurricane", thisUnit)
    if why and cast.able.hurricane.ground(8, ui.value("Hurricane")) then
        if cast.hurricane.ground(8, ui.value("Hurricane")) then
            ui.debug("Casting Hurricane" .. tag(why))
            return true
        end
    end
    -- * Moonfire
    -- 12 sec DoT, where it pays off, or while moving; recast only once gone
    if cast.able.moonfire(thisUnit) and not debuff.moonfire.exists(thisUnit) and (ttd > 9 or unit.moving()) then
        why = spendOnDamage("moonfire", thisUnit)
        if why and cast.moonfire(thisUnit) then
            ui.debug("Casting Moonfire" .. tag(why))
            return true
        end
    end
    -- * Insect Swarm
    -- Talent; recast once it's gone (see Moonfire)
    if cast.able.insectSwarm(thisUnit) and not debuff.insectSwarm.exists(thisUnit) and (ttd > 9 or unit.moving()) then
        why = spendOnDamage("insectSwarm", thisUnit)
        if why and cast.insectSwarm(thisUnit) then
            ui.debug("Casting Insect Swarm" .. tag(why))
            return true
        end
    end
    -- * Moonfire and Insect Swarm (other enemies)
    -- Moonfire and Insect Swarm on other enemies fighting you, up to MAX_DOTS of each (the sim's multidot)
    if not targetOnly and not var.rangeTarget then
        for _, key in ipairs(SPREAD_DOTS) do
            if debuff[key].count() < MAX_DOTS then
                local other = enemies.first(enemies.yards30, function(u) return dotSpreadTarget(key, u) end)
                why = other and spendOnDamage(key, other)
                if why and cast[key](other) then
                    ui.debug("Casting " .. spell[key].name() .. onName(other) .. tag(why))
                    return true
                end
            end
        end
    end
    if unit.moving() then return false end
    -- * Starfire
    -- The main nuke. Wrath first to build Eclipse when it has no charges (Eclipse talent),
    -- and Starfire straight away with Eclipse or Clearcasting (which Wrath can't spend).
    local starfireTime = cast.time.starfire() -- the game's: Improved Starfire, Eclipse ranks and haste included
    -- A Starfire already casting takes the last Eclipse stack, so another one queued behind it builds first (the sim's guard)
    local eclipseLeft = buff.eclipse.exists() and not (cast.current.starfire() and buff.eclipse.stack() <= 1)
    local buildEclipse = spell.eclipse.known() and not eclipseLeft and not freeDPS
    if cast.able.starfire(thisUnit) and not buildEclipse and ttd > starfireTime then
        why = spendOnDamage("starfire", thisUnit)
        if why and cast.starfire(thisUnit) then
            ui.debug("Casting Starfire" .. tag(why))
            return true
        end
    end
    -- * Moonfire (finish)
    -- A target that dies before Wrath would land: finish it with instant Moonfire (not while yours ticks on it), else
    -- start nothing. ttd 999 is unknown, not dying.
    if ttd < 999 and ttd < cast.time.wrath() + 0.2 then
        if cast.able.moonfire(thisUnit) and not debuff.moonfire.exists(thisUnit) then
            if cast.moonfire(thisUnit) then
                ui.debug("Casting Moonfire [Finish]")
                return true
            end
        end
        return false
    end
    -- * Wrath
    -- Eclipse builder and filler (cheap 2 sec cast, also when Starfire wouldn't land in time)
    if cast.able.wrath(thisUnit) then
        why = spendOnDamage("wrath", thisUnit)
        if why and cast.wrath(thisUnit) then
            ui.debug("Casting Wrath" .. tag(why))
            return true
        end
    end
end -- End Action List - Caster Form


actionList.PreCombat = function()
    if unit.inCombat() or unit.flying() or unit.mounted() then return false end
    if buff.prowl.exists() then var.prowlBeforeAttack = nil end -- it went up: a later one is a new try
    -- * Prowl (before attack)
    -- Cat Form, not stealthed yet, Prowl toggle on
    local canProwl = not (buff.prowl.exists() or buff.shadowmeld.exists()) and ui.mode.prowl == 1 and buff.catForm.exists()
    if canProwl and cast.able.prowl("player") and prowlBeforeAttack() then
        local sent = var.prowlBeforeAttack
        if not (sent and sent.guid == unit.guid("target")) then
            var.prowlBeforeAttack = { guid = unit.guid("target"), at = util.time() }
        end
        if cast.prowl("player") then
            ui.debug("Casting Prowl [Before Attack]")
            return true
        end
    end
    -- The opener waits for that Prowl to show (up to PROWL_RETRY): the buff shows a moment after the send
    local sent = var.prowlBeforeAttack
    if canProwl and sent and sent.guid == unit.guid("target") and util.time() - sent.at <= PROWL_RETRY then return true end
    -- * Prowl (precombat)
    -- Prowl just before a hostile mob you're closing on would notice you: PROWL_LEAD yards outside its aggro radius
    -- (Prowl slows you). Neutral and tagged targets: prowlForQuietTarget.
    if canProwl and cast.able.prowl("player") and not unit.resting()
        and (unit.anyInAggroRange(PROWL_LEAD, 40, true, unit.closing) or prowlForQuietTarget())
    then
        if cast.prowl("player") then
            ui.debug("Casting Prowl [Precombat]")
            return true
        end
    end
    if not unit.valid("target") then return false end
    local thisDistance = unit.distance("target") or 99
    -- Out of form while Cat Form will Prowl: no pull from Caster Form, the shift to Cat and Prowl go first
    local prowlFirst = not inForm and activeForm == "cat" and ui.mode.prowl == 1 and spell.prowl.known()
    -- * Faerie Fire Pull
    -- Brings the target to you with the debuff already up (Bear or Caster Form)
    if ui.checked("Faerie Fire Pull") and (buff.bearForm.exists() or not (inForm or prowlFirst)) and not buff.prowl.exists()
        and thisDistance < 30 and unit.enemy("target") and unit.readyToFight() and not unit.fodder("target")
        and not debuff.faerieFire.exists("target", "any") and cast.able.faerieFire("target")
    then
        if cast.faerieFire("target") then
            ui.debug("Casting Faerie Fire [Pull]")
            return true
        end
    end
    -- * Pull from range before shifting
    -- Starfire for a Caster/Moonkin player once learned, else Wrath
    if not unit.moving() and not inForm and not prowlFirst and thisDistance < 30 then
        if (activeForm == "caster" or activeForm == "moonkin") and cast.able.starfire("target") and not cast.current.starfire() then
            if cast.starfire("target") then
                ui.debug("Casting Starfire [Precombat]")
                return true
            end
        end
        if cast.able.wrath("target") and (unit.level() < 2 or not cast.last.wrath() or cast.timeSinceLast.wrath() > unit.gcd(true) + 0.5) then
            if cast.wrath("target") then
                ui.debug("Casting Wrath [Precombat]")
                return true
            end
        end
    end
    if bearChargeEngage(" [Precombat]") then return true end
    if thisDistance < 5 then
        -- * Cat Opener (Stealth + Non-Stealth)
        if actionList.CatOpener() then return true end
        -- * Bear Opener
        if ui.checked("Bear Opener") and actionList.BearOpener() then return true end
        -- * Bear Form
        if activeForm == "bear" and buff.bearForm.exists() then
            -- * Enrage
            if cast.able.enrage() and not buff.enrage.exists() and rage < 10 then
                if cast.enrage() then
                    ui.debug("Casting Enrage [Precombat]")
                    return true
                end
            end
            -- * Swipe
            if cast.able.swipe() and ui.useAOE(8, 3) then
                if cast.swipe() then
                    ui.debug("Casting Swipe [Precombat]")
                    return true
                end
            end
            -- * Maul
            if cast.able.maul("target") and (ui.useST(8, 3) or not spell.swipe.known()) then
                if cast.maul("target") then
                    ui.debug("Casting Maul [Precombat]")
                    return true
                end
            end
        end
        -- * Auto Attack
        -- Auto Attack (do not break Prowl); when unit.startAttack() sends nothing, the rotation goes on
        if not buff.prowl.exists() and not prowlFirst and not cast.auto.autoAttack() and not unit.deadOrGhost("target")
            and unit.startAttack()
        then
            ui.debug("Casting Auto Attack [Precombat]")
            return true
        end
    end
end -- End Action List - PreCombat

-- Action List - Combat
actionList.Combat = function()
    -- Your target, or BR's picks (dyn5, dyn30) when your target isn't an enemy you can hit
    if not (unit.inCombat() and (unit.valid("target") or unit.exists(dyn5) or unit.exists(dyn30))) then
        return false
    end
    local inMelee = unit.exists(dyn5) and unit.distance(dyn5) < 5
    -- * Auto Attack
    -- Start Attack (do not break Prowl) on the melee pick, your target or not
    if not buff.prowl.exists() and unit.exists(dyn5) and not unit.deadOrGhost(dyn5)
        and unit.startAttack(dyn5)
    then
        ui.debug("Casting Auto Attack")
        return true
    end
    -- * Auto Attack (no mana to shift)
    -- Out of the toggle's Cat or Bear Form without the mana to shift back: swing at the target while the mana comes back
    local formKey = (activeForm == "cat" and "catForm") or (activeForm == "bear" and "bearForm") or nil
    local swingAt = unit.exists(dyn5) and dyn5
        or (unit.valid("target") and (unit.distance("target") or 99) < 8 and "target") or nil
    if formKey and swingAt and not inForm and not buff.moonkinForm.exists() and not buff.prowl.exists()
        and spell[formKey].known() and not power.mana.affordable(cast.cost[formKey]()) and not cast.auto.autoAttack()
        and not unit.deadOrGhost(swingAt) and unit.startAttack(swingAt)
    then
        ui.debug("Casting Auto Attack [no mana to shift]")
        return true
    end
    -- * Call Action List - Interrupts
    if actionList.Interrupts() then return true end
    -- * Call Action List - Cooldowns
    if actionList.Cooldowns() then return true end
    -- * Feral Charge (Cat)
    -- Leap behind the target (its own spell: the talent's ID is the Bear charge)
    if catChargeReady("target") then
        if cast.feralChargeCat("target") then
            ui.debug("Casting Feral Charge (Cat)")
            return true
        end
    end
    -- * Feral Charge (Bear) to engage
    if bearChargeEngage("") then return true end
    -- Fodder: the auto attack above takes it, no Energy or Rage on it. Only when it's your target: auto attack swings
    -- at your target, so fodder BR picked beside it gets the form's list
    local targetFodder = unit.fodder("target")
    local meleeFodder = inMelee and unit.fodder(dyn5) and unit.isUnit(dyn5, "target")
    -- * Cat Opener out of Prowl
    -- The first hit on a new target, ahead of Faerie Fire (see openerPending)
    if activeForm == "cat" and buff.catForm.exists() and inMelee and not targetFodder and not buff.prowl.exists() and openerPending() then
        if actionList.CatOpener() then
            var.openedGUID = unit.guid("target")
            return true
        end
        if var.openerHold then return true end
    end
    -- * Faerie Fire
    -- Any form on Forever, anyone's counts. Target only; in Cat/Bear above the mana reserve (heals and
    -- shifting back need it), and not while saving mana for the form. Never from Prowl or on fodder,
    -- nor at a target not yet fighting (the game can select an idle mob after a kill; a new pull stays yours).
    if ui.checked("Faerie Fire") and (not inForm or mana >= ui.value("Faerie Fire")) and not savingForForm
        and not buff.prowl.exists() and unit.inCombat("target")
        and not unit.fodder("target") and unit.ttd("target") > 10 and not debuff.faerieFire.exists("target", "any") and cast.able.faerieFire("target")
    then
        if cast.faerieFire("target") then
            ui.debug("Casting Faerie Fire")
            return true
        end
    end
    -- * Call Action List - Bear Form
    -- Frenzied Regeneration eats up to 10 Rage a second while it runs: the Rage spenders would only fail
    local rageFree = not buff.frenziedRegeneration.exists()
    if activeForm == "bear" and buff.bearForm.exists() and inMelee and not meleeFodder then
        if rageFree and ui.checked("Bear Opener") and actionList.BearOpener() then return true end
        if rageFree and actionList.BearForm() then return true end
        -- * Faerie Fire filler
        -- When the Bear list had nothing to do, the other enemies Swipe hits (lower
        -- armor means more Swipe damage and threat), above the mana reserve
        if ui.checked("Faerie Fire") and mana >= ui.value("Faerie Fire") and spell.swipe.known() and #enemies.yards8 > 1 then
            local thisUnit = enemies.first(enemies.yards8, faerieFireFiller)
            if thisUnit ~= nil and cast.faerieFire(thisUnit) then
                ui.debug("Casting Faerie Fire [Filler]")
                return true
            end
        end
    end
    -- * Call Action List - Cat Form
    if activeForm == "cat" and buff.catForm.exists() and inMelee and not meleeFodder then
        -- While prowled only the Cat Opener runs, on your target, so you keep Prowl until the opener's hit
        if buff.prowl.exists() then
            if not targetFodder and actionList.CatOpener() then return true end
            return true
        end
        if actionList.CatForm() then return true end
    end
    -- * Call Action List - Caster Form (and Moonkin Form)
    if (activeForm == "caster" or activeForm == "moonkin") and not inForm then
        if actionList.CasterForm() then return true end
    end
end -- End Action list - Combat

----------------
--- ROTATION ---
----------------
local function runRotation()
    ---------------------
    --- Define Locals ---
    ---------------------
    -- BR API Locals
    energy      = power.energy()
    mana        = power.mana.percent()
    rage        = power.rage()
    -- General Locals
    haltProfile = ui.pause() or ui.mode.rotation == 4
    -- Units
    units.get(5)        -- Makes a variable called, units.dyn5
    units.get(30, true) -- Makes a variable called, units.dyn30AOE (Forever caster range)
    -- Enemies
    enemies.get(5)      -- Makes a variable called, enemies.yards5
    enemies.get(5, "player", false, true)  -- makes enemies.yards5f
    enemies.get(8)      -- Makes a variable called, enemies.yards8
    enemies.get(10)     -- Makes a variable called, enemies.yards10
    enemies.get(30)     -- Makes a variable called, enemies.yards30
    -- What is true this tick (picks, forms, swaps)
    updateState()


    ---------------------
    --- Begin Profile ---
    ---------------------
    -- Pause
    if haltProfile then
        return true
    else
        -- Buffs, heals and group utility come before the form logic, so the shift into a form waits
        -- for anything that needs Caster Form
        if actionList.Buffs() then return true end
        if actionList.Defensive() then return true end
        if actionList.Utility() then return true end
        if actionList.Forms() then return true end
        if actionList.PreCombat() then return true end
        if actionList.Combat() then return true end
    end
    return true
end -- End runRotation
registerRotation({
    name      = "CuteOne",
    specID    = 1484, -- Forever Druid class-level spec ID.
    expansion = "Forever",
    author    = "CuteOne",
    toggles   = toggles,
    options   = options,
    run       = runRotation,
})
