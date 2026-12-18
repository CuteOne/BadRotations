-- Claude's Forever Warrior: Arms or Fury damage, picked by the talents you have (Mortal Strike: Arms; Bloodthirst: Fury;
-- neither: the levelling Battle Stance rotation). Priorities from wowsims/forever's arms, fury and fury_2h APLs,
-- adapted for solo play at every level.

-- Editor types: the keys of Forever Warrior's spell lists (written by Types/generate.lua)
local buff = buff --[[@as BR.Forever.Warrior.buff]]
local cast = cast --[[@as BR.Forever.Warrior.cast]]
local cd = cd --[[@as BR.Forever.Warrior.cd]]
local debuff = debuff --[[@as BR.Forever.Warrior.debuff]]
local spell = spell --[[@as BR.Forever.Warrior.spell]]

-----------------
--- Constants ---
-----------------
local EXECUTE_HP = 20 -- Execute phase: the target under this health percent
local SLAM_WINDOW = 0.4 -- Slam right after a swing, so its cast pushes the next swing back the least (sim: input delay)
local REND_FIGHT = 9 -- Rend only on an enemy that lives this long (three ticks)
local WHIRLWIND_RAGE = 25 -- Arms: dance to Berserker Stance for Whirlwind from this much Rage (sim: 25-40)
local WHIRLWIND_PACK = 4 -- Arms: ... or on this many enemies whatever the Rage (sim)
local TACTICAL_MASTERY_RAGE = 10 -- Rage a stance swap keeps with Tactical Mastery (level 14; Forever spell data)
local IMPROVED_TACTICAL_RAGE = 15 -- Rage one rank of Improved Tactical Mastery adds (the talent's rank 1 is all we can see)
local STANCE_KEYS = { battle = "battleStance", berserker = "berserkerStance", defensive = "defensiveStance" }
local SHOUT_EARLY = 10 -- Battle Shout this many seconds before it runs out (sim)

---------------
--- Toggles ---
---------------
local function toggles()
    ui.toggle("Rotation", { key = "RightShift", modes = {
        { name = "Auto", icon = 1680, tip = "Single target or AoE, by the number of enemies around you." },
        { name = "Mult", icon = 1680, tip = "Always the AoE rotation." },
        { name = "Sing", icon = 1680, tip = "Always the single target rotation." },
        { name = "Off",  icon = 1680, tip = "The rotation does nothing." },
    } })
    ui.toggle("Cooldown", { key = "RightCtrl", modes = {
        { name = "Auto", icon = 1719, tip = "Death Wish and Recklessness on bosses only." },
        { name = "On",   icon = 1719, tip = "Death Wish and Recklessness on any target." },
        { name = "Off",  icon = 1719, tip = "No cooldowns." },
    } })
    ui.toggle("Defensive", { modes = {
        { name = "On",  icon = 871, tip = "Use defensive abilities." },
        { name = "Off", icon = 871, tip = "No defensive abilities." },
    } })
    ui.toggle("Interrupt", { modes = {
        { name = "On",  icon = 6552, tip = "Interrupt enemy casts." },
        { name = "Off", icon = 6552, tip = "No interrupts." },
    } })
    -- Charge and Intercept move your character: off until you switch them on
    ui.toggle("Charge", { modes = {
        { name = "Off", icon = 100, tip = "No Charge or Intercept." },
        { name = "On",  icon = 100, tip = "Charge your target to start a fight, Intercept in combat." },
    } })
end

---------------
--- Options ---
---------------
local function options()
    local section = ui.section("General")
    ui.checkbox(section, "Battle Shout", { checked = true, tip = "Keep Battle Shout up." })
    ui.checkbox(section, "Stance Dance", { checked = true,
        tip = "Arms: Berserker Stance for Whirlwind on packs. Fury: Battle Stance for Overpower and Rend. Only when the swap keeps your Rage." })
    ui.spinner(section, "Sunder Armor", { value = 20, min = 5, max = 120, checked = true,
        tip = "Stack Sunder Armor on a single enemy that will live this many seconds or more." })
    ui.spinner(section, "Demoralizing Shout", { value = 2, min = 1, max = 10, checked = true,
        tip = "Demoralizing Shout when this many enemies are within 10 yards and it isn't on them." })
    ui.checkbox(section, "Hamstring Fleeing", { checked = true, tip = "Hamstring an enemy that runs away." })
    ui.spinner(section, "Reckless Swings", { value = 60, min = 30, max = 100, checked = true,
        tip = "Reckless Swings (costs 25% of your base health) only while your health is above this percent." })

    section = ui.section("Cooldowns")
    ui.dropdown(section, "Death Wish", { choices = "AlwaysCdNever", value = "Cooldowns", checkbox = false })
    ui.dropdown(section, "Recklessness", { choices = "AlwaysCdNever", value = "Cooldowns", checkbox = false })

    section = ui.section("Defensive")
    ui.spinner(section, "Intimidating Shout", { value = 30, checked = true,
        tip = "Your health percent to fear the enemies around you, with 2 or more fighting you." })
    ui.spinner(section, "Retaliation", { value = 50, checked = true,
        tip = "Your health percent for Retaliation, with 3 or more enemies fighting you in melee." })
    ui.checkbox(section, "Berserker Rage Fear", { checked = true, tip = "Break fear with Berserker Rage." })

    section = ui.section("Interrupts")
    ui.spinner(section, "Interrupt At", { value = 0, max = 95, checkbox = false,
        tip = "How far into the enemy's cast, in percent (0 = random)." })
end

--------------
--- Locals ---
--------------
local actionList = {}
local enemy -- the enemy to hit this tick: your target out of combat, BR's melee pick in combat
local rage -- Rage now
local style -- "arms", "fury" or "levelling" (from the talents you know)
local stance -- "battle", "berserker", "defensive" or nil
local homeStance -- the stance the rotation lives in
local rageKept -- Rage a stance swap keeps
local coreCost -- Rage the style's main attacks want kept back from Heroic Strike and Cleave
local executePhase -- the enemy is under EXECUTE_HP
local packSize -- enemies within 8 yards
local aoe -- the Rotation toggle allows the AoE rotation

-----------------
--- Functions ---
-----------------
-- * Stances
local function currentStance()
    for name, key in pairs(STANCE_KEYS) do
        if spell[key].known() and unit.formActive(spell[key].id()) then return name end
    end
end

-- Swap stance when the swap throws away no Rage beyond what it keeps
local function swapTo(name, why)
    if stance == name or rage > rageKept then return false end
    if cast[STANCE_KEYS[name]]("player") then
        ui.debug("Casting " .. name:gsub("^%l", string.upper) .. " Stance [" .. why .. "]")
        return true
    end
    return false
end

-- * Rage
-- Heroic Strike and Cleave spend only what the main attacks don't need
local function spareRage(key)
    return power.rage.affordable(cast.cost[key](), coreCost)
end

-- * Targets
local function bleedTarget(thisUnit)
    return not unit.bleedImmune(thisUnit) and unit.fightLength(thisUnit) >= REND_FIGHT
end

local function interruptTarget(thisUnit)
    return unit.interruptable(thisUnit, ui.value("Interrupt At"))
end

-------------
--- State ---
-------------
local function updateState()
    -- * Targets
    -- Out of combat only your target; in combat BR's melee pick (Targeting in Bot Options)
    if unit.inCombat() then
        enemy = units.dyn5
    else
        enemy = unit.valid("target") and not unit.deadOrGhost("target") and "target" or nil
    end
    executePhase = enemy ~= nil and unit.hp(enemy) < EXECUTE_HP
    packSize = #enemies.yards8
    aoe = ui.useAOE(8, 2)

    -- * Style and stances
    style = spell.mortalStrike.known() and "arms" or spell.bloodthirst.known() and "fury" or "levelling"
    stance = currentStance()
    homeStance = (style == "fury" and spell.berserkerStance.known()) and "berserker" or "battle"
    rageKept = 0
    if spell.tacticalMastery.known() then rageKept = TACTICAL_MASTERY_RAGE end
    if spell.improvedTacticalMastery.known() then rageKept = rageKept + IMPROVED_TACTICAL_RAGE end

    -- * Rage
    rage = power.rage()
    coreCost = 0
    if style == "arms" then
        coreCost = cast.cost.mortalStrike()
    elseif style == "fury" then
        coreCost = cast.cost.bloodthirst() + (spell.whirlwind.known() and cast.cost.whirlwind() or 0)
    end
end

--------------------
--- Action Lists ---
--------------------
actionList.Defensive = function()
    if not ui.useDefensive() then return end
    -- * Berserker Rage
    -- Breaks fear (and with the Improved talent more); BR knows which effects it frees you from
    if ui.checked("Berserker Rage Fear") and cast.noControl.berserkerRage() then
        if cast.berserkerRage("player") then
            ui.debug("Casting Berserker Rage [Break control]")
            return true
        end
    end
    if not unit.inCombat() then return end
    local attackers = #enemies.yards5
    -- * Intimidating Shout
    if ui.checked("Intimidating Shout") and unit.hp() <= ui.value("Intimidating Shout") and #enemies.yards8 >= 2 then
        if cast.intimidatingShout(enemy) then
            ui.debug("Casting Intimidating Shout [Low health]")
            return true
        end
    end
    -- * Retaliation
    if ui.checked("Retaliation") and unit.hp() <= ui.value("Retaliation") and attackers >= 3 then
        if cast.retaliation("player") then
            ui.debug("Casting Retaliation [Low health]")
            return true
        end
    end
end

actionList.Interrupt = function()
    if not ui.useInterrupt() then return end
    local thisUnit = enemies.first(enemies.yards5, interruptTarget)
    if thisUnit == nil then return end
    -- * Pummel
    if cast.pummel(thisUnit) then
        ui.debug("Casting Pummel [Interrupt]")
        return true
    end
    -- * Shield Bash
    if cast.shieldBash(thisUnit) then
        ui.debug("Casting Shield Bash [Interrupt]")
        return true
    end
end

actionList.Cooldowns = function()
    -- * Death Wish
    if ui.alwaysCdNever("Death Wish") then
        if cast.deathWish("player") then
            ui.debug("Casting Death Wish [Cooldowns]")
            return true
        end
    end
    -- * Recklessness
    -- Berserker Stance only (the game refuses it elsewhere): never a swap for it
    if ui.alwaysCdNever("Recklessness") then
        if cast.recklessness("player") then
            ui.debug("Casting Recklessness [Cooldowns]")
            return true
        end
    end
end

-- Things every style does in a fight before its own priority list
actionList.Shared = function()
    -- * Victory Rush
    -- Free hit and heal after a killing blow
    if cast.victoryRush(enemy) then
        ui.debug("Casting Victory Rush")
        return true
    end
    -- * Hamstring
    if ui.checked("Hamstring Fleeing") and unit.isFleeing(enemy) and not debuff.hamstring.exists(enemy, "any") then
        if cast.hamstring(enemy) then
            ui.debug("Casting Hamstring [Fleeing]")
            return true
        end
    end
    -- * Bloodrage
    -- Rage now; only once a fight is on and the Rage would be spent
    if rage < coreCost + cast.cost.heroicStrike() then
        if cast.bloodrage("player") then
            ui.debug("Casting Bloodrage")
            return true
        end
    end
    -- * Berserker Rage
    -- With Improved Berserker Rage it's 10 Rage (sim: Fury, on cooldown); Berserker Stance only
    if spell.improvedBerserkerRage.known() then
        if cast.berserkerRage("player") then
            ui.debug("Casting Berserker Rage [Rage]")
            return true
        end
    end
    -- * Reckless Swings
    -- Rage on the next swings for 25% of base health: the sim uses it on cooldown, solo only while healthy
    if ui.checked("Reckless Swings") and unit.hp() > ui.value("Reckless Swings") and not buff.recklessSwings.exists() then
        if cast.recklessSwings("player") then
            ui.debug("Casting Reckless Swings")
            return true
        end
    end
    -- * Battle Shout
    if ui.checked("Battle Shout") and buff.battleShout.remain() < SHOUT_EARLY then
        if cast.battleShout("player") then
            ui.debug("Casting Battle Shout")
            return true
        end
    end
    -- * Demoralizing Shout
    if ui.checked("Demoralizing Shout") and #enemies.yards10 >= ui.value("Demoralizing Shout")
        and not debuff.demoralizingShout.exists(enemy, "any")
    then
        if cast.demoralizingShout("player") then
            ui.debug("Casting Demoralizing Shout")
            return true
        end
    end
    -- * Sunder Armor
    -- Single target on a long fight (the sim stacks 5 on raid bosses; solo trash dies before it pays)
    if ui.checked("Sunder Armor") and packSize <= 1 and unit.fightLength(enemy) >= ui.value("Sunder Armor")
        and debuff.sunderArmor.stack(enemy, "any") < 5 and spareRage("sunderArmor")
    then
        if cast.sunderArmor(enemy) then
            ui.debug("Casting Sunder Armor [Long fight]")
            return true
        end
    end
end

-- Arms: Battle Stance; Berserker Stance only for Whirlwind on packs (sim arms.apl.json)
actionList.Arms = function()
    -- * Sweeping Strikes
    if aoe and packSize >= 2 then
        if cast.sweepingStrikes("player") then
            ui.debug("Casting Sweeping Strikes [AoE]")
            return true
        end
    end
    -- * Whirlwind
    -- Dance to Berserker Stance for it while it's ready, then back; on 4+ enemies whatever the Rage (sim)
    local whirlwindReady = aoe and packSize >= 2 and spell.whirlwind.known() and cd.whirlwind.ready()
    if whirlwindReady then
        if stance == "berserker" then
            if cast.whirlwind("player") then
                ui.debug("Casting Whirlwind [AoE]")
                return true
            end
        elseif ui.checked("Stance Dance") and (rage >= WHIRLWIND_RAGE or packSize >= WHIRLWIND_PACK)
            and swapTo("berserker", "Whirlwind")
        then
            return true
        end
    end
    -- * Battle Stance
    -- Not while Whirlwind waits for its Rage in Berserker Stance
    if stance ~= "battle" and not (stance == "berserker" and whirlwindReady) and swapTo("battle", "Home") then
        return true
    end
    -- * Overpower
    if cast.overpower(enemy) then
        ui.debug("Casting Overpower")
        return true
    end
    -- * Slam (Improved Slam)
    -- With Improved Slam ahead of Mortal Strike (sim)
    local slamOk = not executePhase and not unit.dualWielding() and not unit.moving()
    local improvedSlam = spell.improvedSlam.known()
    if slamOk and improvedSlam then
        if cast.slam(enemy) then
            ui.debug("Casting Slam [Improved Slam]")
            return true
        end
    end
    -- * Mortal Strike
    if cast.mortalStrike(enemy) then
        ui.debug("Casting Mortal Strike")
        return true
    end
    -- * Execute
    if executePhase then
        if cast.execute(enemy) then
            ui.debug("Casting Execute")
            return true
        end
    end
    -- * Rend
    if not executePhase and debuff.rend.remain(enemy) < unit.gcd(true) and bleedTarget(enemy) then
        if cast.rend(enemy) then
            ui.debug("Casting Rend")
            return true
        end
    end
    -- * Slam
    -- Without Improved Slam only right after a swing, so its cast pushes the next swing back the least
    if slamOk and not improvedSlam and (unit.sinceSwing() or 99) <= SLAM_WINDOW then
        if cast.slam(enemy) then
            ui.debug("Casting Slam")
            return true
        end
    end
    -- * Spearing Strike
    if cast.spearingStrike(enemy) then
        ui.debug("Casting Spearing Strike")
        return true
    end
    -- * Cleave
    if aoe and packSize >= 2 and spareRage("cleave") then
        if cast.cleave(enemy) then
            ui.debug("Casting Cleave [AoE]")
            return true
        end
    end
    -- * Heroic Strike
    -- The sim waits for 80 Rage; here: what Mortal Strike won't need
    if not executePhase and spareRage("heroicStrike") then
        if cast.heroicStrike(enemy) then
            ui.debug("Casting Heroic Strike [Spare Rage]")
            return true
        end
    end
end

-- Fury: Berserker Stance; Battle Stance only for Overpower, Spearing Strike and Rend at low Rage (sim fury.apl.json)
actionList.Fury = function()
    local overpowerUp = buff.overpower.exists() and buff.overpower.remain() > unit.gcd(true) and cd.overpower.ready()
    local rendWanted = not executePhase and packSize <= 1 and not debuff.rend.exists(enemy) and bleedTarget(enemy)
    -- Spearing Strike on every target: free, and it gives Rage even when it misses (sim)
    local spearingWanted = not executePhase and spell.spearingStrike.known() and cd.spearingStrike.ready()
    -- * Whirlwind (AoE)
    if aoe and packSize >= 2 then
        if cast.whirlwind("player") then
            ui.debug("Casting Whirlwind [AoE]")
            return true
        end
    end
    -- * Overpower
    if overpowerUp then
        if cast.overpower(enemy) then
            ui.debug("Casting Overpower")
            return true
        end
    end
    -- * Spearing Strike
    if spearingWanted then
        if cast.spearingStrike(enemy) then
            ui.debug("Casting Spearing Strike")
            return true
        end
    end
    -- * Rend
    if rendWanted then
        if cast.rend(enemy) then
            ui.debug("Casting Rend")
            return true
        end
    end
    -- * Battle Stance
    if ui.checked("Stance Dance") and stance ~= "battle" and (overpowerUp or spearingWanted or rendWanted)
        and not executePhase
        and swapTo("battle", overpowerUp and "Overpower" or spearingWanted and "Spearing Strike" or "Rend")
    then
        return true
    end
    -- * Berserker Stance
    if stance ~= homeStance and swapTo(homeStance, "Home") then return true end
    -- * Whirlwind
    -- Sim: before Execute in the execute phase too
    if cast.whirlwind("player") then
        ui.debug("Casting Whirlwind")
        return true
    end
    -- * Execute
    if executePhase then
        if cast.execute(enemy) then
            ui.debug("Casting Execute")
            return true
        end
    end
    -- * Cleave
    if aoe and packSize >= 2 and spareRage("cleave") then
        if cast.cleave(enemy) then
            ui.debug("Casting Cleave [AoE]")
            return true
        end
    end
    -- * Bloodthirst
    if cast.bloodthirst(enemy) then
        ui.debug("Casting Bloodthirst")
        return true
    end
    -- * Heroic Strike
    -- Sim: at 40 Rage on one enemy; here what Bloodthirst and Whirlwind won't need
    if not executePhase and spareRage("heroicStrike") then
        if cast.heroicStrike(enemy) then
            ui.debug("Casting Heroic Strike [Spare Rage]")
            return true
        end
    end
end

-- Before Mortal Strike or Bloodthirst: Battle Stance, each attack once learned
actionList.Levelling = function()
    -- * Battle Stance
    if stance ~= "battle" and swapTo("battle", "Home") then return true end
    -- * Overpower
    if cast.overpower(enemy) then
        ui.debug("Casting Overpower")
        return true
    end
    -- * Execute
    if executePhase then
        if cast.execute(enemy) then
            ui.debug("Casting Execute")
            return true
        end
    end
    -- * Thunder Clap
    if aoe and #enemies.yards8 >= 3 then
        if cast.thunderClap("player") then
            ui.debug("Casting Thunder Clap [AoE]")
            return true
        end
    end
    -- * Rend
    if not executePhase and not debuff.rend.exists(enemy) and bleedTarget(enemy) then
        if cast.rend(enemy) then
            ui.debug("Casting Rend")
            return true
        end
    end
    -- * Slam
    -- Two-hander, right after a swing
    if not executePhase and not unit.dualWielding() and not unit.moving() and (unit.sinceSwing() or 99) <= SLAM_WINDOW then
        if cast.slam(enemy) then
            ui.debug("Casting Slam")
            return true
        end
    end
    -- * Cleave
    if aoe and packSize >= 2 and spareRage("cleave") then
        if cast.cleave(enemy) then
            ui.debug("Casting Cleave [AoE]")
            return true
        end
    end
    -- * Heroic Strike
    if not executePhase and spareRage("heroicStrike") then
        if cast.heroicStrike(enemy) then
            ui.debug("Casting Heroic Strike [Spare Rage]")
            return true
        end
    end
end

actionList.PreCombat = function()
    if unit.inCombat() then return end
    -- * Battle Shout
    -- Before the pull, once your target is a hostile you can reach
    if ui.checked("Battle Shout") and enemy and unit.distance(enemy) < 30 and buff.battleShout.remain() < SHOUT_EARLY then
        if cast.battleShout("player") then
            ui.debug("Casting Battle Shout [Pre-pull]")
            return true
        end
    end
    -- * Charge
    -- Battle Stance; Intercept in Berserker Stance
    if ui.mode.charge == 2 and enemy then
        if cast.charge(enemy) then
            ui.debug("Casting Charge [Pull]")
            return true
        end
        if cast.intercept(enemy) then
            ui.debug("Casting Intercept [Pull]")
            return true
        end
    end
end

actionList.Combat = function()
    if not (unit.inCombat() and enemy) then return end
    -- * Auto Attack
    if unit.distance(enemy) < 5 and not cast.auto.autoAttack() and unit.startAttack(enemy) then
        ui.debug("Casting Auto Attack")
        return true
    end
    -- * Intercept
    if ui.mode.charge == 2 then
        if cast.intercept(enemy) then
            ui.debug("Casting Intercept")
            return true
        end
        if cast.vanguardCharge(enemy) then
            ui.debug("Casting Charge [Vanguard]")
            return true
        end
    end
    if unit.distance(enemy) >= 5 then return end
    if actionList.Interrupt() then return true end
    if ui.useCDs() and actionList.Cooldowns() then return true end
    if actionList.Shared() then return true end
    if style == "arms" then return actionList.Arms() end
    if style == "fury" then return actionList.Fury() end
    return actionList.Levelling()
end

----------------
--- Rotation ---
----------------
local function runRotation()
    if ui.mode.rotation == 4 then return end
    units.get(5) -- units.dyn5
    enemies.get(5) -- enemies.yards5
    enemies.get(8) -- enemies.yards8
    enemies.get(10) -- enemies.yards10
    updateState()
    if actionList.Defensive() then return true end
    if actionList.PreCombat() then return true end
    if actionList.Combat() then return true end
end

-------------------------
--- Register Rotation ---
-------------------------
registerRotation({
    name      = "Claude",
    specID    = 1491, -- Warrior class-level spec on Forever (as Crono-Protection-Forever)
    expansion = "Forever",
    author    = "Claude",
    toggles   = toggles,
    options   = options,
    run       = runRotation,
})
