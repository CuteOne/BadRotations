-- WoW Forever / BadRotations. Converted from Crono's 2026-11-14 Veil Warrior policy.
-- Uses only BR's profile API. Player combat is a "Play style" choice (it also switches on by itself
-- for a selected hostile player outdoors).

---------------
--- Toggles ---
---------------
-- Editor types: the keys of Forever Warrior's spell lists (written by Types/generate.lua)
local buff = buff --[[@as BR.Forever.Warrior.buff]]
local cast = cast --[[@as BR.Forever.Warrior.cast]]
local cd = cd --[[@as BR.Forever.Warrior.cd]]
local debuff = debuff --[[@as BR.Forever.Warrior.debuff]]
local equiped = equiped --[[@as BR.Forever.Warrior.equiped]]
local spell = spell --[[@as BR.Forever.Warrior.spell]]

local function toggles()
    ui.toggle("Rotation", { key="RightShift", modes={
        {name="Auto",icon=1680,tip="Choose single target or AoE from the engaged pack."},
        {name="Mult",icon=1680,tip="Allow area attacks."},
        {name="Sing",icon=1680,tip="Single-target attacks; no area shouts or Thunder Clap."},
        {name="Off",icon=1680,tip="Stop this profile."},
    } })
    ui.toggle("Cooldown", { key="RightCtrl", modes={
        {name="Auto",icon=1719,tip="Cooldowns on bosses."},
        {name="On",icon=1719,tip="Allow cooldowns on any target."},
        {name="Off",icon=1719,tip="No optional cooldowns."},
    } })
    ui.toggle("Defensive", { modes={
        {name="On",icon=871,tip="Allow defensive abilities."},
        {name="Off",icon=871,tip="No defensive abilities."},
    } })
    ui.toggle("Interrupt", { modes={
        {name="On",icon=6552,tip="Allow interrupts and Concussion control."},
        {name="Off",icon=6552,tip="No interrupts or optional Concussion control."},
    } })
    -- Mobility starts OFF; the location checkboxes are independent permissions.
    ui.toggle("Charge", { modes={
        {name="Off",icon=100,tip="No automatic Charge."},
        {name="On",icon=100,tip="Allow Charge in the locations enabled in options."},
    } })
    ui.toggle("Intercept", { modes={
        {name="Off",icon=20252,tip="No automatic Intercept."},
        {name="On",icon=20252,tip="Allow funded, safe selected-target combat Intercept."},
    } })
    ui.toggle("Taunt", { modes={
        {name="On",icon=355,tip="Allow configured NPC threat recovery in tank mode."},
        {name="Off",icon=355,tip="No Taunt, Mocking Blow or Challenging Shout."},
    } })
end

---------------
--- Options ---
---------------
local function options()
    local section=ui.section("Situation and stances")
    ui.dropdown(section,"Play style",{choices={"Auto","Solo","Dungeon tank","Player combat"},value=1,checkbox=false})
    ui.checkbox(section,"Tank outdoor groups",{checked=true})
    ui.checkbox(section,"Selected hostile player response",{checked=true})
    ui.checkbox(section,"Focused Rage leveling priorities",{checked=true})
    ui.checkbox(section,"Manage stances",{checked=true})
    ui.checkbox(section,"Charge outside instances",{checked=true,tip="Requires the Charge toolbar button ON."})
    ui.checkbox(section,"Charge in dungeons",{checked=false,tip="Independent dungeon/raid permission; Charge button must also be ON."})
    ui.checkbox(section,"Intercept outside instances",{checked=true,tip="Requires the Intercept toolbar button ON."})
    ui.checkbox(section,"Intercept in dungeons",{checked=false})
    ui.spinner(section,"Maximum combat rage loss",{value=5,min=0,max=25,step=5,checkbox=false})
    ui.spinner(section,"Maximum pull rage loss",{value=30,min=0,max=60,step=5,checkbox=false})
    ui.spinner(section,"Optional dance minimum HP",{value=70,min=50,max=100,step=5,checkbox=false})
    ui.checkbox(section,"Solo Execute dance",{checked=false,
        tip="Opt in: BR has no elite-classification profile helper. This uses one non-boss enemy, healthy HP, a measured short lifetime and funded low rage loss."})
    ui.checkbox(section,"Solo Overpower proc dance",{checked=false,
        tip="Opt in: requires an observed Overpower aura (1282733), short measured lifetime and low funded rage loss. Live visibility of this aura is unconfirmed; absent aura never triggers a speculative swap."})
    ui.checkbox(section,"Berserker Rage control response",{checked=true,
        tip="Use BR's all-effects control check when already in Berserker. A recognized incoming Fear can prepare Berserker before it lands. Never try to switch into Berserker after Fear has landed."})
    section=ui.section("Threat and damage")
    ui.checkbox(section,"Use Rend",{checked=true})
    ui.checkbox(section,"Use Demoralizing Shout",{checked=true})
    ui.checkbox(section,"Adaptive swing queue",{checked=true})
    ui.spinner(section,"Manual queue threshold",{value=60,min=30,max=100,step=5,checkbox=false})
    ui.spinner(section,"PvE swing rage reserve",{value=30,min=15,max=60,step=5,checkbox=false})
    ui.spinner(section,"Solo Sunder limit",{value=2,min=0,max=5,step=1,checkbox=false})
    ui.checkbox(section,"Allow boss Taunt",{checked=false})
    ui.checkbox(section,"Automatic Challenging Shout",{checked=true})
    ui.checkbox(section,"Emergency Mocking Blow dance",{checked=false})
    ui.spinner(section,"Taunt opening grace",{value=2,min=0,max=8,step=1,checkbox=false})
    section=ui.section("Player combat")
    ui.checkbox(section,"PvP Hamstring",{checked=true})
    ui.spinner(section,"PvP swing rage reserve",{value=10,min=0,max=60,step=5,checkbox=false})
    ui.spinner(section,"PvP Sunder limit",{value=2,min=0,max=5,step=1,checkbox=false})
    ui.checkbox(section,"PvP Concussion control",{checked=true})
    ui.checkbox(section,"PvP Disarm melee attacker",{checked=false,
        tip="OPT IN: BR has no enemy-class profile API. This can Disarm any selected non-casting player attacking you in melee, including a caster."})
    section=ui.section("Survival and resources")
    ui.checkbox(section,"Use Shield Block",{checked=true})
    ui.checkbox(section,"Use Bloodrage",{checked=true})
    ui.spinner(section,"Bloodrage minimum HP",{value=75,min=50,max=100,step=5,checkbox=false})
    ui.spinner(section,"Shield Wall below HP",{value=30,min=0,max=70,step=5,checkbox=false})
    ui.spinner(section,"Last Stand below HP",{value=40,min=0,max=70,step=5,checkbox=false})
    ui.checkbox(section,"Use Reckless Swings",{checked=false})
    ui.checkbox(section,"Boss countdown Retaliation",{checked=false})
    section=ui.section("Interrupts and logging")
    ui.spinner(section,"Interrupt At",{value=0,min=0,max=95,checkbox=false})
    ui.checkbox(section,"Profile markers",{checked=false,tip="Print a profile/mode line to chat every 30 sec (for reading logs)."})
    ui.text(section,"Eureka, Escape Artist and other racials are managed in BR Base Options.")
end

-------------------------
--- Your own values ---
-------------------------
local ctx, enemy
local state={}
local actionList={}
local fearCasts={5782,6213,6215,8122,8124,10888,10890,5484,17928,5246}

local function known(key) return spell[key] and spell[key].known() or false end
local function price(key) return cast.cost[key]() end
local function ready(key) return known(key) and cd[key].ready() end
local function affordable(key,keep) return power.rage.affordable(price(key),keep or 0) end
local function aura(key,u,source) return debuff[key].exists(u,source or "any") end
local function due(key,u,seconds)
    return not aura(key,u) or debuff[key].remain(u,"any") <= seconds
end
-- Crowd control damage would break (BR's long-CC list), or your own Intimidating Shout
local function protected(u)
    local kind=unit.crowdControlled(u)
    return kind=="cc" or kind=="fear" or aura("intimidatingShout",u)
end
local function valid(u)
    return u and unit.exists(u) and not unit.deadOrGhost(u) and unit.canAttack(u)
        and not protected(u) and unit.valid(u)
end
local function melee(u) return valid(u) and unit.distance(u)<=5 and unit.facing(u) end
local function onMe(u) return unit.isUnit(unit.target(u),"player") end
local function onGroup(u)
    local target=unit.target(u)
    if not target then return false end
    if unit.isUnit(target,"player") then return true end
    if not unit.inGroup() then return false end
    if unit.inRaid() then
        for i=1,unit.groupCount() do if unit.isUnit(target,"raid"..i) then return true end end
    else
        for i=1,4 do if unit.isUnit(target,"party"..i) then return true end end
    end
    return false
end
local function loose(u)
    return valid(u) and not unit.player(u) and unit.inCombat(u) and onGroup(u) and not onMe(u)
end
local function first(list,check)
    for _,u in ipairs(list) do if check(u) then return u end end
end
local function count(list,check)
    local n=0;for _,u in ipairs(list) do if check(u) then n=n+1 end end;return n
end
local function currentStance()
    -- Use active stance-bar flags first; never mistake a druid-style form index for a spell ID.
    for i=1,math.min(3,unit.formCount()) do
        local _,active,_,id=unit.formInfo(i)
        if active and (id==2457 or id==71 or id==2458) then return id end
    end
    local id=unit.getCurrentFormSpellID()
    if id==2457 or id==71 or id==2458 then return id end
end
local function retainedRage()
    -- BR's single-ID spell.rank is not talent points. Underestimate rather than invent retention.
    return known("tacticalMastery") and 10 or 0
end
local function cheapSwitch(limit) return ctx.rage<=retainedRage()+limit end
local function fundedAfterShift(key)
    return math.min(ctx.rage,retainedRage()) >= price(key)
end
local function shift(key,id)
    if not ui.checked("Manage stances") or not ctx.stance or ctx.stance==id or not known(key) then return false end
    if state.shiftAt and ctx.now-state.shiftAt<1 then return false end
    if not cast.able[key]("player") then return false end
    -- BR decides actual stance usability, control restrictions and its shared cooldown.
    if cast[key]("player") then state.shiftAt=ctx.now;return true end
    return false
end
local function canBleed(u)
    if unit.isElemental(u) or unit.bleedImmune(u) then return false end
    -- Positive types exclude Mechanical/unknown kinds without inventing a BR creatureType helper.
    return unit.humanoid(u) or unit.beast(u) or unit.demon(u) or unit.dragonkin(u) or unit.undead(u)
end
local function lives(u,seconds) return unit.livesFor(u,seconds) end
local function dying(u)
    local t=unit.ttd(u);return type(t)=="number" and t>0 and t~=999 and t<=3
end
local function canSeedArmor(u)
    local t=unit.ttd(u)
    return lives(u,6) or ((not t or t==999) and unit.hp(u)>=70)
end
local function hamstringDue(u)
    return valid(u) and ui.checked("PvP Hamstring") and known("hamstring")
        and not buff.blessingOfFreedom.exists(u,"any") and not buff.escapeArtist.exists(u,"any")
        and due("hamstring",u,2)
end
local function homeStance()
    if ctx.pvp then
        if ctx.shield and known("defensiveStance") then
            if ctx.hp<55 or ctx.attackers>=2 or buff.shieldBlock.exists()
                or (known("revenge") and cd.revenge.ready() and buff.defensiveState.exists())
                or (enemy and cast.able.revenge(enemy)) then return "defensiveStance",71 end
            local control=hamstringDue(enemy) and fundedAfterShift("hamstring")
            local finish=enemy and unit.hp(enemy)<=20 and known("execute") and fundedAfterShift("execute")
            if melee(enemy) and ctx.hp>=ui.value("Optional dance minimum HP") and cheapSwitch(ui.value("Maximum combat rage loss"))
                and (control or finish) then return "battleStance",2457 end
            if ctx.meleeAttacker and known("revenge") then return "defensiveStance",71 end
        end
        return "battleStance",2457
    end
    if known("defensiveStance") and (ctx.tank or (ctx.shield and (known("revenge") or ctx.attackers>=2 or ctx.hp<55))) then
        return "defensiveStance",71
    end
    return "battleStance",2457
end
local function pendingSwing() return cast.auto.heroicStrike() or cast.auto.cleave() end
local function allowAOE()
    if not ctx.area or ctx.unsafeArea then return false end
    return true
end
local function activeForced(u)
    return aura("taunt",u) or aura("challengingShout",u) or aura("mockingBlow",u)
        or (state.tauntGuid==unit.guid(u) and ctx.now-(state.tauntAt or 0)<3)
end
local function recoverable(u)
    return loose(u) and unit.distance(u)<=5 and (ui.checked("Allow boss Taunt") or not unit.isBoss(u))
        and not activeForced(u)
end

--------------------
--- Action Lists ---
--------------------
actionList.Defensive=function()
    if not ui.useDefensive() or not unit.inCombat() then return end
    -- Major defenses do not deliberately overlap.
    if ctx.hp<=ui.value("Shield Wall below HP") and not buff.lastStand.exists() then
        if cast.shieldWall("player") then return true end
    end
    if ctx.hp<=ui.value("Last Stand below HP") and not buff.shieldWall.exists() then
        if cast.lastStand("player") then return true end
    end
end

actionList.Control=function()
    -- The framework examines every active effect; Fear plus a stun must not request a break.
    local freesNow=cast.noControl.berserkerRage()
    local incoming=first(ctx.fight,function(u)
        if not valid(u) or not onMe(u) or not unit.casting(u) or unit.distance(u)>30 then return false end
        if melee(u) and (cast.able.shieldBash(u) or cast.able.concussionBlow(u)) then return false end
        for _,id in ipairs(fearCasts) do if unit.casting(u,id) then return true end end
        return false
    end)
    local wanted=(freesNow or incoming~=nil) and not buff.berserkerRage.exists()
    if not wanted then state.ccBlocked=nil end
    local enabled=ui.checked("Berserker Rage control response") and ui.checked("Manage stances") and ui.useDefensive()
        and known("berserkerStance") and ready("berserkerRage")
    -- Berserker Stance grants no immunity: an active Fear/incapacitate cannot be fixed by swapping.
    if freesNow and ctx.stance~=2458 then
        state.swap=nil;state.ccBlocked=true;return
    end
    if state.swap and state.swap.kind=="control" then
        if not wanted or not enabled or ctx.now-state.swap.at>4 then
            state.swap.returning=true;if wanted then state.ccBlocked=true end
        end
    elseif wanted and enabled and not state.ccBlocked and (ctx.stance==2458 or incoming~=nil) then
        state.swap={kind="control",at=ctx.now,home=ctx.home,homeID=ctx.homeID}
    end
    local swap=state.swap
    if not swap or swap.kind~="control" then return end
    if swap.returning then
        if ctx.stance==swap.homeID then state.swap=nil;return end
        if shift(swap.home,swap.homeID) then state.swap=nil;return true end
        return ctx.now-swap.at<=4
    end
    if ctx.stance~=2458 then
        if not incoming then state.swap=nil;return end
        if shift("berserkerStance",2458) then return true end
        state.swap=nil;state.ccBlocked=true;return
    end
    if ctx.gcd>0 then return true end
    if not cast.able.berserkerRage("player") then state.ccBlocked=true;swap.returning=true;return end
    if cast.berserkerRage("player") then state.ccBlocked=true;swap.returning=true;return true end
    state.ccBlocked=true;swap.returning=true
end

actionList.Interrupt=function()
    if not ui.useInterrupt() then return end
    local candidates=ctx.pvp and (enemy and {enemy} or {}) or ctx.fight
    for _,u in ipairs(candidates) do
        if melee(u) and unit.interruptable(u,ui.value("Interrupt At")) then
            if cast.shieldBash(u) then return true end
            if cast.pummel(u) then return true end
            if cast.concussionBlow(u) then return true end
        end
    end
end

actionList.Resources=function()
    -- Health-spending rage sources never assume an immediate future gain.
    if ui.checked("Use Bloodrage") and ctx.rage<20 and ctx.hp>=ui.value("Bloodrage minimum HP")
        and not buff.shieldWall.exists() and not buff.lastStand.exists()
        and (melee(enemy) or ctx.recoveryCount>=2) then
        if cast.bloodrage("player") then return true end
    end
end

actionList.Threat=function()
    if not ctx.tank or ui.mode.taunt~=1 or unit.combatTime()<ui.value("Taunt opening grace") then return end
    -- Recover one for free before committing the long area-taunt cooldown.
    for _,u in ipairs(ctx.fight) do
        if recoverable(u) and cast.able.taunt(u) then
            if cast.taunt(u) then state.tauntGuid=unit.guid(u);state.tauntAt=ctx.now;return true end
        end
    end
    -- Normal Taunt had first opportunity. Rescue two that remain when it cannot cover the group.
    if ui.checked("Automatic Challenging Shout") and unit.inGroup() and ctx.recoveryCount>=2 and allowAOE()
        and not ctx.unsafeTaunt and ui.useCDs() then
        if cast.challengingShout("player","aoe",1,10) then return true end
    end
end

actionList.PlayerControl=function()
    if not ctx.pvp or not melee(enemy) or not unit.player(enemy) then return end
    -- Off by default: the public BR API cannot distinguish weapon-dependent player classes.
    if ui.checked("PvP Disarm melee attacker") and ui.useDefensive() and ctx.stance==71
        and onMe(enemy) and not unit.casting(enemy) and not aura("disarm",enemy) and affordable("disarm",ctx.kick) then
        if cast.disarm(enemy) then return true end
    end
    if ui.checked("PvP Concussion control") and ui.useInterrupt() and not aura("concussionBlow",enemy)
        and not aura("chargeStun",enemy) and not aura("interceptStun",enemy)
        and ((unit.casting(enemy) and not cast.able.shieldBash(enemy)) or (onMe(enemy) and ctx.hp<=60)) then
        if cast.concussionBlow(enemy) then return true end
    end
end

actionList.Block=function()
    if not ui.useDefensive() or not ui.checked("Use Shield Block") or not ctx.shield or not ctx.blockAttacker
        or buff.shieldBlock.exists() or ctx.stance~=71 or state.swap then return end
    -- Reserve a live Revenge, a real interrupt and castable pack Thunder Clap before buying Block.
    local keep=ctx.kick
    if cast.able.revenge(enemy) then keep=keep+price("revenge") end
    if ctx.tank and ctx.near>=2 and allowAOE() and cast.able.thunderClap("player","aoe",1,8) then
        keep=math.max(keep,ctx.kick+price("thunderClap"))
    end
    if ctx.tank and ctx.recoveryCount>=2 and not ctx.unsafeTaunt and ui.checked("Automatic Challenging Shout") and ui.useCDs() and allowAOE() then
        keep=math.max(keep,ctx.kick+price("challengingShout"))
    end
    if ctx.rage>=price("shieldBlock")+keep then
        if cast.shieldBlock("player") then return true end
    end
end

actionList.Shout=function()
    -- Refresh the attack-power buff before ordinary damage, but keep a current proc and interrupt.
    local keep=ctx.kick+(cast.able.revenge(enemy) and price("revenge") or 0)
    if (not buff.battleShout.exists() or buff.battleShout.remain()<5) and affordable("battleShout",keep) then
        if cast.battleShout("player") then return true end
    end
end

actionList.PreCombat=function()
    if unit.inCombat() then return end
    if not valid(enemy) or not unit.readyToFight() then return actionList.Shout() end
    local inside=ctx.instance=="party" or ctx.instance=="raid"
    local permitted=ui.mode.charge==2 and ui.checked(inside and "Charge in dungeons" or "Charge outside instances")
    local distance=unit.distance(enemy)
    -- A boss-countdown Retaliation stays optional and never grants Charge permission.
    local pull=unit.pullTimer()
    if not ctx.pvp and ctx.tank and ui.checked("Boss countdown Retaliation") and unit.isBoss(enemy)
        and pull and pull>0 and pull<=5 and distance<=25 and ctx.hp>=ui.value("Optional dance minimum HP")
        and ctx.attackers==0 and cheapSwitch(ui.value("Maximum combat rage loss")) and ui.useCDs() then
        if ctx.stance~=2457 then
            if shift("battleStance",2457) then state.retal=true;return true end
        elseif pull<=2 and not state.retalSent then
            if cast.retaliation("player") then state.retal=true;state.retalSent=true;return true end
        end
    end
    if state.retal and (state.retalSent or not pull or pull<=0 or pull>5) then
        if ctx.stance~=ctx.homeID then if shift(ctx.home,ctx.homeID) then state.retal=nil;return true end
        else state.retal=nil end
    end
    if not pull or pull<=0 then state.retalSent=nil end
    -- Only the actual selected enemy can be Charged; never a dynamically chosen threat target.
    if permitted and distance>=8 and distance<=40 and ctx.hp>=ui.value("Optional dance minimum HP")
        and ctx.attackers==0 and unit.facing(enemy) and (ready("charge") or (ctx.stance==71 and ready("vanguardCharge"))) then
        if ctx.stance==71 and known("vanguardCharge") and distance<=25 then
            if cast.vanguardCharge(enemy) then return true end
        elseif cheapSwitch(ui.value("Maximum pull rage loss")) then
            if ctx.stance~=2457 then if shift("battleStance",2457) then return true end
            elseif distance<=25 then if cast.charge(enemy) then return true end end
        end
        if ctx.stance==2457 then return end -- stay ready instead of flipping back while approaching
    end
    if actionList.Shout() then return true end
    if not state.retal then if shift(ctx.home,ctx.homeID) then return true end end
end

actionList.Stances=function()
    local swap=state.swap
    if swap and swap.kind~="control" then
        if ctx.now-swap.at>4 or not valid(enemy) or (swap.guid and swap.guid~=unit.guid(enemy))
            or ctx.hp<ui.value("Optional dance minimum HP") then swap.returning=true end
        if swap.returning then
            if ctx.stance==ctx.homeID then state.swap=nil;return end
            if shift(ctx.home,ctx.homeID) then state.swap=nil;return true end
            return -- keep other actions available during a refused return
        end
        if swap.kind=="intercept" and ctx.stance==2458 then
            swap.returning=true;state.interceptAt=ctx.now
            if cast.intercept(enemy) then return true end
        elseif swap.kind=="execute" and ctx.stance==2457 then
            swap.returning=true
            if cast.execute(enemy) then return true end
        elseif swap.kind=="overpower" and ctx.stance==2457 then
            swap.returning=true
            if buff.overpower.exists() then if cast.overpower(enemy) then return true end end
        elseif swap.kind=="mocking" and ctx.stance==2457 then
            swap.returning=true
            if recoverable(enemy) then if cast.mockingBlow(enemy) then return true end end
        end
        return
    end
    if swap then return end -- control owns its own bounded transition
    local inside=ctx.instance=="party" or ctx.instance=="raid"
    local intercept=ui.mode.intercept==2 and ui.checked(inside and "Intercept in dungeons" or "Intercept outside instances")
    if intercept and valid(enemy) and unit.inCombat(enemy) and not unit.isBoss(enemy) and ready("intercept")
        and known("berserkerStance") and ctx.attackers==0 and ctx.near==0 and unit.distance(enemy)>=8 and unit.distance(enemy)<=25
        and (not ctx.tank or onGroup(enemy)) and ctx.hp>=ui.value("Optional dance minimum HP") and unit.facing(enemy)
        and not ctx.unsafeArea and not pendingSwing() and not buff.shieldWall.exists() and not buff.lastStand.exists()
        and not buff.shieldBlock.exists() and cheapSwitch(ui.value("Maximum combat rage loss"))
        and fundedAfterShift("intercept") and (not state.interceptAt or ctx.now-state.interceptAt>=5) then
        if ctx.stance==2458 then state.interceptAt=ctx.now;if cast.intercept(enemy) then return true end
        elseif shift("berserkerStance",2458) then
            state.swap={kind="intercept",at=ctx.now,guid=unit.guid(enemy)};return true
        end
    end
    -- Positive aura only. These new proc IDs are listed upstream but still need live verification.
    if not ctx.pvp and not ctx.tank and ui.checked("Solo Overpower proc dance") and ctx.stance==71
        and buff.overpower.exists() and not state.overpowerAttempted and ready("overpower") and not buff.defensiveState.exists()
        and melee(enemy) and ctx.near<=1 and not unit.isBoss(enemy) and lives(enemy,1) and unit.ttd(enemy)<=15
        and ctx.hp>=ui.value("Optional dance minimum HP") and not pendingSwing()
        and math.min(ctx.rage,retainedRage())>=price("overpower")+ctx.kick and cheapSwitch(ui.value("Maximum combat rage loss"))
        and not buff.shieldWall.exists() and not buff.lastStand.exists()
        and not (ui.useDefensive() and ui.checked("Use Shield Block") and ctx.blockAttacker
            and (buff.shieldBlock.exists() or cast.able.shieldBlock("player"))) then
        if shift("battleStance",2457) then state.overpowerAttempted=true;state.swap={kind="overpower",at=ctx.now,guid=unit.guid(enemy)};return true end
    end
    if not ctx.pvp and not ctx.tank and ui.checked("Solo Execute dance") and melee(enemy) and unit.hp(enemy)<=20
        and ctx.near<=1 and not unit.isBoss(enemy) and lives(enemy,1) and unit.ttd(enemy)<=15
        and not cast.able.revenge(enemy) and ctx.hp>=ui.value("Optional dance minimum HP") and fundedAfterShift("execute")
        and cheapSwitch(ui.value("Maximum combat rage loss")) and ready("execute") and ctx.stance~=2457
        and not buff.shieldWall.exists() and not buff.lastStand.exists() then
        if shift("battleStance",2457) then state.swap={kind="execute",at=ctx.now,guid=unit.guid(enemy)};return true end
    end
    if not ctx.pvp and ctx.tank and ui.mode.taunt==1 and ui.checked("Emergency Mocking Blow dance") and recoverable(enemy)
        and not cd.taunt.ready() and ready("mockingBlow") and ctx.near<=1 and ctx.hp>=ui.value("Optional dance minimum HP")
        and cheapSwitch(ui.value("Maximum combat rage loss")) and fundedAfterShift("mockingBlow") then
        if shift("battleStance",2457) then state.swap={kind="mocking",at=ctx.now,guid=unit.guid(enemy)};return true end
    end
    if shift(ctx.home,ctx.homeID) then return true end
end

actionList.Queue=function()
    -- A next-swing ability always belongs to the selected target, not an off-target Sunder recipient.
    if not melee(enemy) or pendingSwing() or (not ctx.pvp and dying(enemy)) then return end
    local reserve=ui.value(ctx.pvp and "PvP swing rage reserve" or "PvE swing rage reserve")
    local core=(known("revenge") and ctx.stance==71 and (not ctx.pvp or cast.able.revenge(enemy))) and price("revenge") or 0
    if ctx.shield and known("shieldSlam") then core=math.max(core,price("shieldSlam")) end
    if ctx.shield and ctx.stance==71 and ui.useDefensive() and ui.checked("Use Shield Block") and ctx.blockAttacker then
        core=core+price("shieldBlock")
    end
    reserve=math.max(reserve,core,ctx.kick)
    if not ui.checked("Adaptive swing queue") and ctx.rage<ui.value("Manual queue threshold") then return end
    if ctx.near>=2 and allowAOE() and known("cleave") and cast.able.cleave(enemy) then
        if affordable("cleave",reserve) then if cast.cleave(enemy) then return true end end
        if ctx.tank then return end -- don't substitute a cheaper Heroic when saving for pack Cleave
    end
    if affordable("heroicStrike",reserve) then if cast.heroicStrike(enemy) then return true end end
end

actionList.Combat=function()
    local victim=enemy
    if ctx.tank then
        victim=first(ctx.fight,function(u) return loose(u) and melee(u) and cast.able.sunderArmor(u) end)
            or (melee(enemy) and enemy) or first(ctx.fight,melee)
    end
    -- Core area threat has funding ahead of Block and optional queued swings.
    if ctx.tank and ctx.near>=2 and allowAOE() and ctx.rage>=price("thunderClap")+ctx.kick then
        if cast.thunderClap("player","aoe",1,8) then return true end
    end
    if not victim then return end
    if ctx.hp<=90 then if cast.victoryRush(victim) then return true end end
    if ctx.rage>=price("revenge")+ctx.kick then if cast.revenge(victim) then return true end end
    if ctx.pvp and unit.hp(victim)<=20 then if cast.execute(victim) then return true end end
    if ctx.pvp or ctx.stance==2457 then if cast.overpower(victim) then return true end end
    if ctx.shield and ctx.rage>=price("shieldSlam")+ctx.kick then if cast.shieldSlam(victim) then return true end end
    if cast.victoryRush(victim) then return true end
    if not melee(victim) then return end
    local reserve=ctx.kick
    if known("revenge") and ctx.stance==71 and (not ctx.guide or cast.able.revenge(victim)) then reserve=reserve+price("revenge") end
    if ctx.shield and known("shieldSlam") and cd.shieldSlam.remain()<1.5 then reserve=math.max(reserve,ctx.kick+price("shieldSlam")) end
    if ctx.pvp then
        -- Players heal/kite: never use NPC lifetime/ending gates or a dungeon threat target.
        if hamstringDue(victim) and affordable("hamstring",reserve) then if cast.hamstring(victim) then return true end end
        if ui.checked("Use Rend") and unit.hp(victim)>20 and canBleed(victim) and not debuff.rend.exists(victim)
            and affordable("rend",reserve) then if cast.rend(victim) then return true end end
        if ctx.near>=2 and allowAOE() and ctx.meleeAttacker and affordable("thunderClap",reserve) then
            if cast.thunderClap("player","aoe",1,8) then return true end
        end
        if ui.checked("Use Demoralizing Shout") and ctx.hp<60 and ctx.meleeAttacker and allowAOE()
            and due("demoralizingShout",victim,2) and affordable("demoralizingShout",reserve) then
            if cast.demoralizingShout("player","aoe",1,10) then return true end
        end
        if unit.hp(victim)>20 and debuff.sunderArmor.stack(victim,"any")<ui.value("PvP Sunder limit")
            and not aura("exposeArmor",victim) and affordable("sunderArmor",reserve) then
            if cast.sunderArmor(victim) then return true end
        end
        return actionList.Queue()
    end
    if ctx.secure and dying(victim) then return end -- bank rage only on NPCs that are actually dying
    if ui.checked("Use Reckless Swings") and ctx.hp>=85 and ctx.rage<25 and lives(victim,8)
        and not buff.recklessSwings.exists() and ui.useCDs() then if cast.recklessSwings("player") then return true end end
    local dangerous=ctx.tank or ctx.near>=2 or unit.isBoss(victim)
    if ctx.meleeAttacker and dangerous and due("thunderClap",victim,2) and allowAOE() and affordable("thunderClap",reserve) then
        if cast.thunderClap("player","aoe",1,8) then return true end
    end
    local urgentDemo=dangerous or ctx.hp<ui.value("Optional dance minimum HP") or ctx.guide
    if urgentDemo and ui.checked("Use Demoralizing Shout") and ctx.meleeAttacker and lives(victim,8) and allowAOE()
        and due("demoralizingShout",victim,2) and affordable("demoralizingShout",reserve) then
        if cast.demoralizingShout("player","aoe",1,10) then return true end
    end
    local stacks=debuff.sunderArmor.stack(victim,"any")
    local goal=ui.value("Solo Sunder limit")
    if ctx.guide then goal=lives(victim,15) and 5 or lives(victim,8) and 2 or 1 end
    if ctx.tank then goal=(unit.isBoss(victim) or lives(victim,20) or loose(victim)) and 5 or 1 end
    if not ctx.tank and goal>0 and stacks==0 and canSeedArmor(victim) and not aura("exposeArmor",victim) then
        local keep=cast.able.revenge(victim) and reserve or ctx.kick
        if ctx.shield and known("shieldSlam") and cd.shieldSlam.remain()<1.5 then keep=keep+price("shieldSlam") end
        if affordable("sunderArmor",keep) then if cast.sunderArmor(victim) then return true end end
    end
    if not ctx.tank and not ctx.guide and ui.checked("Use Rend") and canBleed(victim) and lives(victim,12)
        and not debuff.rend.exists(victim) and affordable("rend",reserve) then if cast.rend(victim) then return true end end
    if not urgentDemo and ui.checked("Use Demoralizing Shout") and ctx.meleeAttacker and lives(victim,8) and allowAOE()
        and due("demoralizingShout",victim,2) and affordable("demoralizingShout",reserve) then
        if cast.demoralizingShout("player","aoe",1,10) then return true end
    end
    -- Seed the engaged pack before stacking one target five times; BR still checks LOS/castability.
    if ctx.tank and ctx.near>=2 and stacks>0 and affordable("sunderArmor",reserve) then
        local spread=first(ctx.fight,function(u)
            return melee(u) and lives(u,6) and not aura("sunderArmor",u) and not aura("exposeArmor",u)
                and cast.able.sunderArmor(u)
        end)
        if spread then if cast.sunderArmor(spread) then return true end end
    end
    if goal>0 and (lives(victim,ctx.tank and 6 or 8) or canSeedArmor(victim)) and not aura("exposeArmor",victim)
        and (stacks<goal or debuff.sunderArmor.remain(victim,"any")<5) and affordable("sunderArmor",reserve) then
        if cast.sunderArmor(victim) then return true end
    end
    if not ctx.tank and ctx.guide and ctx.meleeAttacker and allowAOE() and due("thunderClap",victim,2)
        and affordable("thunderClap",reserve) then if cast.thunderClap("player","aoe",1,8) then return true end end
    if ui.checked("Use Rend") and (not ctx.tank or ctx.secure) and canBleed(victim) and lives(victim,12)
        and not debuff.rend.exists(victim) and affordable("rend",reserve) then if cast.rend(victim) then return true end end
    if ctx.tank and (not ctx.secure or ctx.rage>=30) and affordable("sunderArmor",reserve) then
        if cast.sunderArmor(victim) then return true end
    end
    return actionList.Queue()
end

----------------
--- Rotation ---
----------------
local function runRotation()
    if ui.mode.rotation==4 then return end
    local now=util.time()
    if not buff.overpower.exists() then state.overpowerAttempted=nil end
    enemy=valid("target") and "target" or nil
    local all=enemies.get(40,"player",true)
    local fight=enemies.get(40)
    ctx={now=now,instance=unit.instance(),hp=unit.hp(),rage=power.rage(),gcd=unit.gcd(),stance=currentStance(),
        shield=equiped.type("Shields"),fight=fight,near=0,attackers=0,recoveryCount=0,kick=0,secure=true}
    local hostilePlayer=enemy and unit.player(enemy)
    local style=ui.value("Play style")
    ctx.pvp=style==4 or (ui.checked("Selected hostile player response") and ctx.instance=="none" and hostilePlayer) or false
    ctx.tank=not ctx.pvp and ctx.instance~="pvp" and ctx.instance~="arena"
        and (style==3 or (style==1 and (ctx.instance=="party" or ctx.instance=="raid"
            or (ctx.instance=="none" and unit.inGroup() and ui.checked("Tank outdoor groups")))))
    ctx.guide=not ctx.pvp and ui.checked("Focused Rage leveling priorities") and known("focusedRage")
    ctx.area=ui.mode.rotation~=3 and ui.mode.rotation~=4
    for _,u in ipairs(all) do
        if unit.exists(u) and unit.canAttack(u) and unit.distance(u)<=10 then
            if protected(u) then ctx.unsafeArea=true;ctx.unsafeTaunt=true end
            if ctx.tank and unit.isBoss(u) and not ui.checked("Allow boss Taunt") then ctx.unsafeTaunt=true end
        end
    end
    for _,u in ipairs(fight) do
        if valid(u) then
            if unit.distance(u)<=8 then ctx.near=ctx.near+1 end
            if onMe(u) and unit.distance(u)<=8 then ctx.attackers=ctx.attackers+1 end
            if onMe(u) and unit.distance(u)<=5 and not unit.casting(u) then
                ctx.meleeAttacker=u;if unit.id(u)~=832 then ctx.blockAttacker=u end -- 832: no Shield Block (author's rule, reason not recorded)
            end
            if not onMe(u) and not activeForced(u) then ctx.secure=false end
            if loose(u) then
                ctx.secure=false
                if unit.distance(u)<=10 and not activeForced(u) then ctx.recoveryCount=ctx.recoveryCount+1 end
            end
            if not ctx.pvp and unit.distance(u)<=5 and unit.interruptable(u,ui.value("Interrupt At")) then ctx.kick=price("shieldBash") end
        end
    end
    if ctx.pvp and enemy and unit.interruptable(enemy,ui.value("Interrupt At")) then ctx.kick=price("shieldBash") end
    ctx.home,ctx.homeID=homeStance()
    if ui.checked("Profile markers") and (not state.markerAt or now-state.markerAt>=30 or state.wasCombat~=unit.inCombat()) then
        ui.print("WPROFILE source=Crono-BR-Forever build=2026-11-15-owner-review pvp="..tostring(ctx.pvp))
        state.markerAt=now
    end
    state.wasCombat=unit.inCombat()
    if unit.inCombat() and enemy then unit.startAttack(enemy) end
    if actionList.Defensive() then return true end
    if actionList.Control() then return true end
    if not unit.inCombat() then return actionList.PreCombat() end
    if actionList.Interrupt() then return true end
    if actionList.Resources() then return true end
    if actionList.Threat() then return true end
    if actionList.PlayerControl() then return true end
    if actionList.Block() then return true end
    if actionList.Shout() then return true end
    if actionList.Stances() then return true end
    if state.swap and not state.swap.returning and now-state.swap.at<=4 then return end
    return actionList.Combat()
end

-------------------------
--- Register Rotation ---
-------------------------
registerRotation({
    name      = "Crono Protection Forever",
    specID    = 1491, -- Warrior class-level spec: Forever ChrSpecialization, build 1.60.1.70938.
    expansion = "Forever",
    author    = "Crono",
    toggles   = toggles,
    options   = options,
    run       = runRotation,
})
