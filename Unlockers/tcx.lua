---@diagnostic disable: param-type-mismatch, undefined-global, cannot-call
--------------------------------------------------------------------------------------------------------------------------------
-- TCX 解锁器适配器（同时兼容 TCX-Omni 与 TCX-Retail）
-- 严格遵循 Unlockers/README.md 适配器契约与 docs/LuaAPI_Reference.md 规范
-- 在 TCX 多文件 TOC 模式下，加载器向每个文件注入 (Omni, addonTable) 两个上下文参数
--------------------------------------------------------------------------------------------------------------------------------

local Omni, br = ...
if type(br) ~= "table" then return end

-- 兼容通过 TOC 参数注入或全局环境挂载的 TCX-Omni 实例
if type(Omni) ~= "table" or type(Omni.Objects) ~= "function" then
	if type(_G.tcx) == "table" and type(_G.tcx.Objects) == "function" then
		Omni = _G.tcx
	elseif type(_G.Omni) == "table" and type(_G.Omni.Objects) == "function" then
		Omni = _G.Omni
	else
		Omni = nil
	end
end

------------------------------------------------------------------------------------------------
-- 顶层 Secret Value 解包器与事件回调保护器 (br.unlockers.protect)
-- 必须在文件加载时立即设置，确保所有后续创建的 OnEvent / OnUpdate / C_Timer 回调收到事件参数
-- （例如 12.x Midnight 中 UNIT_AURA 的 updateInfo.addedAuras）前先彻底清除 Secret 标记
------------------------------------------------------------------------------------------------
local unpackFn = _G.unpack or table.unpack
local isSecret = _G.issecretvalue
local canAccess = _G.canaccessvalue
local rawUnwrap = Omni and Omni.Unwrap
local hasSecrets = Omni ~= nil and (isSecret ~= nil or canAccess ~= nil) and type(rawUnwrap) == "function"

local function unwrapValue(v)
	if not hasSecrets or v == nil then return v end
	-- 第一优先级：若变量自身带有 secret 标记（包括标量及被标为 secret 类型的表），直接由 C++ 层递归清除标记
	if isSecret and isSecret(v) then
		return rawUnwrap(v)
	end
	-- 第二优先级：若外层是普通纯数据表（排除带 [0] 句柄的 UI Frame 与带元表实例），深度清理表内嵌套的 secret 字段
	if type(v) == "table" and rawget(v, 0) == nil and getmetatable(v) == nil then
		return rawUnwrap(v)
	end
	return v
end

local function unwrapResults(...)
	if not hasSecrets then return ... end
	local n = select("#", ...)
	if n == 0 then return end
	if n == 1 then
		local a = ...
		return unwrapValue(a)
	end
	local a, b2, c, d = ...
	if n == 2 then return unwrapValue(a), unwrapValue(b2) end
	if n == 3 then return unwrapValue(a), unwrapValue(b2), unwrapValue(c) end
	if n == 4 then return unwrapValue(a), unwrapValue(b2), unwrapValue(c), unwrapValue(d) end
	local res = { ... }
	for i = 1, n do
		res[i] = unwrapValue(res[i])
	end
	return unpackFn(res, 1, n)
end

if hasSecrets then
	br.unlockers = br.unlockers or {}
	br.unlockers.protect = function(runProtected, fn, ...)
		return runProtected(fn, unwrapResults(...))
	end
end

------------------------------------------------------------------------------------------------
-- 顶层受保护事件安全注册器 (解决 12.x Midnight 中注册 COMBAT_LOG_EVENT_UNFILTERED 触发 ADDON_ACTION_FORBIDDEN)
-- 严格按照 TCX 官方标准模式：通过 Omni.RunScript 在纯净特权缓冲区内先创建局部 Frame 并立即完成 RegisterEvent
-- （在 RegisterEvent 完成前绝不读取任何外部 _G 变量以避免吸入插件 Taint），再通过 OnEvent 回调转发至 BR。
------------------------------------------------------------------------------------------------
if Omni and type(Omni.RunScript) == "function" and type(_G.CreateFrame) == "function" then
	local rawCreateFrame = _G.CreateFrame
	local secureEvents = {
		["COMBAT_LOG_EVENT_UNFILTERED"] = true,
	}
	local subscribersByEvent = {}

	local function ensureSecureEventRegistered(eventName)
		local subs = subscribersByEvent[eventName]
		if subs then return subs end
		subs = {}
		subscribersByEvent[eventName] = subs

		local dispatchKey = "__BR_TCX_OnEvent_" .. eventName
		_G[dispatchKey] = function(ev, ...)
			for frame in pairs(subs) do
				local handler = frame.GetScript and frame:GetScript("OnEvent")
				if type(handler) == "function" then
					handler(frame, ev, ...)
				end
			end
		end

		local scriptStr = string.format([[
local frame = CreateFrame("Frame")
frame:RegisterEvent(%q)
frame:SetScript("OnEvent", function(self, event, ...)
	local cb = _G[%q]
	if cb then
		cb(event, ...)
	end
end)
]], eventName, dispatchKey)
		Omni.RunScript(scriptStr)

		return subs
	end

	local function wrapFrameSecureEvents(frame)
		if type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function" then
			return frame
		end
		local rawRegisterEvent = frame.RegisterEvent
		local rawUnregisterEvent = frame.UnregisterEvent
		local rawUnregisterAllEvents = frame.UnregisterAllEvents

		frame.RegisterEvent = function(self, event, ...)
			if secureEvents[event] then
				local subs = ensureSecureEventRegistered(event)
				subs[self] = true
				return true
			end
			return rawRegisterEvent(self, event, ...)
		end

		if type(rawUnregisterEvent) == "function" then
			frame.UnregisterEvent = function(self, event, ...)
				local subs = subscribersByEvent[event]
				if subs and subs[self] then
					subs[self] = nil
					return true
				end
				return rawUnregisterEvent(self, event, ...)
			end
		end

		if type(rawUnregisterAllEvents) == "function" then
			frame.UnregisterAllEvents = function(self, ...)
				for _, subs in pairs(subscribersByEvent) do
					subs[self] = nil
				end
				return rawUnregisterAllEvents(self, ...)
			end
		end

		return frame
	end

	br.unlockers = br.unlockers or {}
	if br.unlockers.functions then
		br.unlockers.functions.CreateFrame = function(...)
			return wrapFrameSecureEvents(rawCreateFrame(...))
		end
	end
end

-- 无单位参数的受保护原生动作函数清单（通过 Omni.Unlock 安全执行）
local protectedSimpleList = {
	"AcceptProposal",
	"AscendStop",
	"CancelShapeshiftForm",
	"CastPetAction",
	"CastShapeshiftForm",
	"ClearTarget",
	"CloseLoot",
	"ConfirmLootSlot",
	"DeleteCursorItem",
	"DestroyTotem",
	"JumpOrAscendStart",
	"LootSlot",
	"MouselookStart",
	"MouselookStop",
	"MoveBackwardStart",
	"MoveBackwardStop",
	"PetAssistMode",
	"PetDefensiveAssistMode",
	"PetDefensiveMode",
	"PetDismiss",
	"PetFollow",
	"PetPassiveMode",
	"PetStopAttack",
	"RunMacroText",
	"SpellStopCasting",
	"SpellStopTargeting",
	"StartAttack",
	"StopAttack",
	"TogglePetAutocast",
}

-- 第 1 个参数为单位引用的原生查询函数清单（支持传入原生 Token 或对象 GUID）
local singleUnitQueryList = {
	"GetRaidTargetIndex",
	"GetUnitEmpowerStageDuration",
	"GetUnitSpeed",
	"UnitAffectingCombat",
	"UnitAura",
	"UnitAttackPower",
	"UnitAttackSpeed",
	"UnitBuff",
	"UnitCastingInfo",
	"UnitChannelInfo",
	"UnitClass",
	"UnitClassification",
	"UnitCreatureType",
	"UnitDamage",
	"UnitDebuff",
	"UnitGroupRolesAssigned",
	"UnitGetTotalAbsorbs",
	"UnitGetTotalHealAbsorbs",
	"UnitHasVehicleUI",
	"UnitHealth",
	"UnitHealthMax",
	"UnitInParty",
	"UnitInPhase",
	"UnitInRaid",
	"UnitInRange",
	"UnitInVehicle",
	"UnitIsBattlePet",
	"UnitIsCharmed",
	"UnitIsConnected",
	"UnitIsDead",
	"UnitIsDeadOrGhost",
	"UnitIsGhost",
	"UnitIsOtherPlayersPet",
	"UnitIsPVP",
	"UnitIsQuestBoss",
	"UnitIsTapDenied",
	"UnitIsTrivial",
	"UnitIsVisible",
	"UnitLevel",
	"UnitName",
	"UnitOnTaxi",
	"UnitPhaseReason",
	"UnitPower",
	"UnitPowerMax",
	"UnitPowerType",
	"UnitRace",
	"UnitRangedDamage",
	"UnitSpellHaste",
	"UnitStat",
}

-- 前 2 个参数为单位引用的原生查询函数清单（第 2 个单位参数允许为可选 nil）
local dualUnitQueryList = {
	"UnitCanAssist",
	"UnitCanAttack",
	"UnitDetailedThreatSituation",
	"UnitGetIncomingHeals",
	"UnitIsEnemy",
	"UnitIsFriend",
	"UnitReaction",
	"UnitThreatSituation",
}

-- 无单位参数但在启用 Secret Value 的客户端（11.x+/12.x/Forever）上可能返回加密标记的全局状态查询函数
local plainGlobalQueryList = {
	"GetActionInfo",
	"GetBonusBarOffset",
	"GetCallPetSpellInfo",
	"GetCritChance",
	"GetGlyphSocketInfo",
	"GetInstanceInfo",
	"GetInventoryItemCooldown",
	"GetInventoryItemID",
	"GetInventoryItemLink",
	"GetItemCooldown",
	"GetItemCount",
	"GetItemInfo",
	"GetItemSpell",
	"GetLootSlotInfo",
	"GetLootSlotLink",
	"GetLootSourceInfo",
	"GetMirrorTimerInfo",
	"GetNetStats",
	"GetNumGroupMembers",
	"GetNumLootItems",
	"GetNumShapeshiftForms",
	"GetPetActionCooldown",
	"GetPetActionInfo",
	"GetPetExperience",
	"GetPetHappiness",
	"GetPowerRegen",
	"GetPowerRegenForPowerType",
	"GetRaidRosterInfo",
	"GetRuneCooldown",
	"GetRuneType",
	"GetShapeshiftForm",
	"GetShapeshiftFormInfo",
	"GetSpecialization",
	"GetSpecializationInfo",
	"GetSpecializationInfoForSpecID",
	"GetSpellBaseCooldown",
	"GetSpellCharges",
	"GetSpellCooldown",
	"GetSpellInfo",
	"GetSpellSubtext",
	"GetTime",
	"GetTotemInfo",
	"GetWeaponEnchantInfo",
	"InCombatLockdown",
	"IsAutoRepeatSpell",
	"IsCurrentSpell",
	"IsDualWielding",
	"IsEquippedItem",
	"IsEquippedItemType",
	"IsFalling",
	"IsFlying",
	"IsHarmfulSpell",
	"IsHelpfulSpell",
	"IsInGroup",
	"IsInInstance",
	"IsInRaid",
	"IsMounted",
	"IsOutdoors",
	"IsPassiveSpell",
	"IsPetAttackActive",
	"IsPlayerSpell",
	"IsResting",
	"IsSpellKnown",
	"IsStealthed",
	"IsSwimming",
	"IsUsableItem",
	"IsUsableSpell",
	"PlayerHasToy",
}

-- 预先缓存客户端原生全局函数引用，防止后续被其他插件 Hook 污染
local nativeGlobals = {}
for _, list in ipairs({ protectedSimpleList, singleUnitQueryList, dualUnitQueryList, plainGlobalQueryList }) do
	for _, name in ipairs(list) do
		if type(_G[name]) == "function" then nativeGlobals[name] = _G[name] end
	end
end

-- 规范化文件路径：将反斜杠统一为正斜杠，并去除末尾多余斜杠以适配 TCX 文件系统 API
local function normalizePath(path)
	if type(path) ~= "string" then return "" end
	local norm = path:gsub("\\", "/"):gsub("/+", "/")
	if #norm > 1 and norm:sub(-1) == "/" and not norm:match("^%a:/$") then
		norm = norm:sub(1, -2)
	end
	return norm
end

-- 自动检查并部署 UI 所需的 Media 材质与字体资源到魔兽客户端 Interface/AddOns/Media 目录
local mediaSynced = false
local announcedLoaded = false
local function ensureMediaAssets(addonRoot)
	if mediaSynced or not Omni then return end
	mediaSynced = true
	if not (Omni.GetWowDirectory and Omni.DirectoryExists and Omni.CreateDirectory and Omni.ListFiles and Omni.ReadFile and Omni.WriteFile) then
		return
	end
	local realWowDir = Omni.GetWowDirectory()
	if type(realWowDir) ~= "string" or realWowDir == "" then return end
	realWowDir = normalizePath(realWowDir)

	local targetMediaDir = realWowDir .. "/Interface/AddOns/Media"
	local markerFile = targetMediaDir .. "/DiesalGUIcons16x256x128.tga"
	if Omni.FileExists and Omni.FileExists(markerFile) then
		return
	end

	local sourceMediaDir = addonRoot .. "/3rd Party Files/Media"
	if not Omni.DirectoryExists(sourceMediaDir) then
		return
	end

	local files = Omni.ListFiles(sourceMediaDir)
	if type(files) ~= "table" or #files == 0 then
		return
	end

	Omni.CreateDirectory(targetMediaDir)
	local copiedCount = 0
	for _, entry in ipairs(files) do
		if type(entry) == "string" then
			local fileName = entry:match("([^/\\]+)$") or entry
			local dstPath = targetMediaDir .. "/" .. fileName
			if not (Omni.FileExists and Omni.FileExists(dstPath)) then
				local content = Omni.ReadFile(sourceMediaDir .. "/" .. fileName)
				if type(content) == "string" and Omni.WriteFile(dstPath, content, false) then
					copiedCount = copiedCount + 1
				end
			end
		end
	end

	if copiedCount > 0 and br.game and br.game.print then
		br.game.print("[TCX] 已自动同步 " .. tostring(copiedCount) .. " 个 UI 材质/字体文件至 Interface/AddOns/Media（首次安装若图标未显示请执行 /reload）")
	end
end

-- 注册 TCX 解锁器适配器（置于最高优先级）
br.unlockers:registerAdapter("TCX", function(unlockers)
	if Omni == nil then return false end

	local b = br.game
	local strfind = string.find
	local strsplit = _G.strsplit
	local bitBor = (_G.bit and _G.bit.bor) or (b.bit and b.bit.bor)

	------------------------------------------------------------------------------------------------
	-- 1. 12.x Midnight 抗 Taint 特权调用器
	-- 对已知在 Taint 栈下会在 C++ 层直接抛异常的光环 API 直接走 Omni.Unlock；
	-- 其余 API 若在战斗中触发 Taint 限制，自动无缝晋升为 Omni.Unlock（外层保存入参，避免内层 `...` 遮蔽）
	------------------------------------------------------------------------------------------------
	local promotedToUnlock = {
		["C_UnitAuras.GetAuraDataByIndex"]          = true,
		["C_UnitAuras.GetBuffDataByIndex"]          = true,
		["C_UnitAuras.GetDebuffDataByIndex"]        = true,
		["C_UnitAuras.GetAuraDataBySpellName"]      = true,
		["C_UnitAuras.GetPlayerAuraBySpellID"]      = true,
		["C_UnitAuras.GetAuraDataByAuraInstanceID"] = true,
		["C_UnitAuras.GetAuraDataBySlot"]           = true,
		["C_UnitAuras.GetAuraSlots"]                = true,
		["AuraUtil.FindAuraByName"]                 = true,
		["UnitAura"]                                = true,
		["UnitBuff"]                                = true,
		["UnitDebuff"]                              = true,
	}

	local function makeSafeCaller(fullName, rawFn)
		if not hasSecrets then return rawFn end
		local forceUnlock = promotedToUnlock[fullName] == true
		local function handleUnlockResult(ok2, ...)
			if ok2 then
				forceUnlock = true
				promotedToUnlock[fullName] = true
				return unwrapResults(...)
			end
			return nil
		end
		return function(...)
			if forceUnlock then
				return unwrapResults(Omni.Unlock(fullName, ...))
			end
			local argc = select("#", ...)
			local a1, a2, a3, a4 = ...
			local extraArgs = argc > 4 and { ... } or nil
			local function handleTryResult(ok, ...)
				if ok then
					return unwrapResults(...)
				end
				if argc == 0 then
					return handleUnlockResult(pcall(Omni.Unlock, fullName))
				elseif argc == 1 then
					return handleUnlockResult(pcall(Omni.Unlock, fullName, a1))
				elseif argc == 2 then
					return handleUnlockResult(pcall(Omni.Unlock, fullName, a1, a2))
				elseif argc == 3 then
					return handleUnlockResult(pcall(Omni.Unlock, fullName, a1, a2, a3))
				elseif argc == 4 then
					return handleUnlockResult(pcall(Omni.Unlock, fullName, a1, a2, a3, a4))
				else
					return handleUnlockResult(pcall(Omni.Unlock, fullName, unpackFn(extraArgs, 1, argc)))
				end
			end
			return handleTryResult(pcall(rawFn, ...))
		end
	end

	------------------------------------------------------------------------------------------------
	-- 2. 单位标识与多态 UnitToken 零污染解析器
	-- BR 内部统一使用对象的 GUID 字符串作为对象唯一引用（满足 == 比较与跨帧表键值安全性）
	-- 原生 WoW UnitToken（如 "player", "target", "party1", "nameplate3"）均不含连字符 "-"
	------------------------------------------------------------------------------------------------
	local function isNativeToken(unit)
		return type(unit) == "string" and strfind(unit, "-", 1, true) == nil
	end

	local function getUnitGUID(unit)
		if unit == nil then return nil end
		if isNativeToken(unit) then
			if _G.UnitGUID then
				return unwrapValue(_G.UnitGUID(unit))
			end
			return Omni.ObjectGUID(unit)
		end
		if type(unit) == "userdata" then
			return Omni.ObjectGUID(unit)
		end
		if type(unit) == "string" and Omni.Object(unit) ~= nil then
			return unit
		end
		return nil
	end

	-- 将单个对象引用（原生 Token / GUID / 指针）安全转换为原生 API 可接受的 Token 并在调用后恢复真实 mouseover
	local function callWithSingleUnit(fn, unit, ...)
		if unit == nil then
			return unwrapResults(fn(nil, ...))
		end
		if isNativeToken(unit) then
			return unwrapResults(fn(unit, ...))
		end
		if Omni.Object(unit) == nil then
			return nil
		end
		local prevMouseover = Omni.ObjectGUID("mouseover")
		local unitGuid = type(unit) == "string" and unit or Omni.ObjectGUID(unit)
		local token = Omni.ObjectToken(unit)
		if not token then
			return nil
		end
		local restoreMouseover = (token == "mouseover" and unitGuid ~= prevMouseover)
		if not restoreMouseover then
			return unwrapResults(fn(token, ...))
		end
		local function finish(...)
			Omni.SetMouseover(prevMouseover)
			return unwrapResults(...)
		end
		return finish(fn(token, ...))
	end

	-- 第 2 个参数为单位引用的调用包装（如 IsSpellInRange(spell, unit)）
	local function callWithSecondUnit(fn, arg1, unit, ...)
		if unit == nil or isNativeToken(unit) then
			return unwrapResults(fn(arg1, unit, ...))
		end
		if Omni.Object(unit) == nil then
			return nil
		end
		local prevMouseover = Omni.ObjectGUID("mouseover")
		local unitGuid = type(unit) == "string" and unit or Omni.ObjectGUID(unit)
		local token = Omni.ObjectToken(unit)
		if not token then
			return nil
		end
		local restoreMouseover = (token == "mouseover" and unitGuid ~= prevMouseover)
		if not restoreMouseover then
			return unwrapResults(fn(arg1, token, ...))
		end
		local function finish(...)
			Omni.SetMouseover(prevMouseover)
			return unwrapResults(...)
		end
		return finish(fn(arg1, token, ...))
	end

	-- 双单位参数调用包装（如 UnitCanAttack(u1, u2), UnitThreatSituation(u1 [, u2])）
	-- 精确保留单参数调用（如 UnitThreatSituation("player")）的参数个数，避免末尾填充 nil 触发 C++ 参数校验错误
	local function callWithDualUnits(fn, ...)
		local argc = select("#", ...)
		if argc <= 1 then
			return callWithSingleUnit(fn, ...)
		end
		local u1, u2 = ...
		local native1 = (u1 == nil or isNativeToken(u1))
		local native2 = (u2 == nil or isNativeToken(u2))
		if native1 and native2 then
			return unwrapResults(fn(...))
		end

		local prevMouseover = Omni.ObjectGUID("mouseover")
		local changedMouseover = false

		local t1 = u1
		if not native1 then
			if Omni.Object(u1) == nil then return nil end
			local g1 = type(u1) == "string" and u1 or Omni.ObjectGUID(u1)
			t1 = Omni.ObjectToken(u1)
			if not t1 then return nil end
			if t1 == "mouseover" and g1 ~= prevMouseover then
				changedMouseover = true
			end
		end

		local t2 = u2
		if not native2 then
			if Omni.Object(u2) == nil then
				if changedMouseover then Omni.SetMouseover(prevMouseover) end
				return nil
			end
			local g2 = type(u2) == "string" and u2 or Omni.ObjectGUID(u2)
			t2 = Omni.ObjectToken(u2)
			if not t2 then
				if changedMouseover then Omni.SetMouseover(prevMouseover) end
				return nil
			end
			if t2 == "mouseover" and g2 ~= prevMouseover then
				changedMouseover = true
			end
		end

		if not changedMouseover then
			if argc == 2 then
				return unwrapResults(fn(t1, t2))
			end
			return unwrapResults(fn(t1, t2, select(3, ...)))
		end
		local function finish(...)
			Omni.SetMouseover(prevMouseover)
			return unwrapResults(...)
		end
		if argc == 2 then
			return finish(fn(t1, t2))
		end
		return finish(fn(t1, t2, select(3, ...)))
	end

	-- 通过 Omni.Unlock 执行带可选单位参数的受保护动作（保持 nil 参数时的精确参数个数）
	local function unlockWithOptionalUnit(fnName, arg1, unit)
		if unit == nil then
			return Omni.Unlock(fnName, arg1)
		end
		if isNativeToken(unit) then
			return Omni.Unlock(fnName, arg1, unit)
		end
		if Omni.Object(unit) == nil then
			return
		end
		local prevMouseover = Omni.ObjectGUID("mouseover")
		local unitGuid = type(unit) == "string" and unit or Omni.ObjectGUID(unit)
		local token = Omni.ObjectToken(unit)
		if not token then return end
		local restoreMouseover = (token == "mouseover" and unitGuid ~= prevMouseover)
		if not restoreMouseover then
			return Omni.Unlock(fnName, arg1, token)
		end
		local function finish(...)
			Omni.SetMouseover(prevMouseover)
			return ...
		end
		return finish(Omni.Unlock(fnName, arg1, token))
	end

	------------------------------------------------------------------------------------------------
	-- 3. 对象管理器 (Object Manager)
	------------------------------------------------------------------------------------------------
	local om = {}
	b.GetObjectCount = function()
		-- 单次快照：确保 GetObjectWithIndex 与本次返回数量严格一致
		local list = Omni.Objects()
		for i = #om, 1, -1 do om[i] = nil end
		if type(list) == "table" then
			for i = 1, #list do
				local guid = Omni.ObjectGUID(list[i])
				if type(guid) == "string" and guid ~= "" then
					om[#om + 1] = guid
				end
			end
		end
		return #om
	end

	b.GetObjectWithIndex = function(index)
		return om[index]
	end

	b.GetObjectWithGUID = function(guid)
		if type(guid) ~= "string" or guid == "" then return nil end
		if Omni.Object(guid) ~= nil then return guid end
		return nil
	end

	b.ObjectPointer = function(object)
		if object == nil then return nil end
		local ptr = type(object) == "userdata" and object or Omni.Object(object)
		if ptr == nil then return nil end
		return Omni.ObjectGUID(ptr)
	end

	b.ObjectExists = function(object)
		if object == nil then return false end
		if type(object) == "userdata" then
			return Omni.ObjectGUID(object) ~= nil
		end
		return Omni.Object(object) ~= nil
	end

	b.ObjectIsUnit = function(object)
		if object == nil then return false end
		return Omni.ObjectType(object) == 5
	end

	b.ObjectIsGameObject = function(object)
		if object == nil then return false end
		local objType = Omni.ObjectType(object)
		return objType == 8 or objType == 11
	end

	b.ObjectID = function(object)
		if object == nil then return nil end
		if Omni.ObjectId then
			local id = Omni.ObjectId(object)
			if type(id) == "number" and id > 0 then
				return id
			end
		end
		local guid = getUnitGUID(object) or (Omni.ObjectGUID and Omni.ObjectGUID(object))
		if type(guid) == "string" and strsplit then
			local _, _, _, _, _, entryId = strsplit("-", guid)
			return tonumber(entryId)
		end
		return nil
	end

	b.ObjectName = function(object)
		if object == nil then return nil end
		return Omni.ObjectName(object)
	end

	------------------------------------------------------------------------------------------------
	-- 4. 空间坐标、朝向、视线检测与单位底层属性 (Positions & Unit Fields)
	------------------------------------------------------------------------------------------------
	b.ObjectPosition = function(object)
		if object == nil then return nil end
		local x, y, z = Omni.ObjectPosition(object)
		if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
			return nil
		end
		-- 交通工具（船、飞艇、电梯等）局部坐标自动还原为世界绝对坐标
		if Omni.ObjectTransport then
			local transport = Omni.ObjectTransport(object)
			if transport then
				local tx, ty, tz = Omni.ObjectPosition(transport)
				local yaw = Omni.ObjectRotation(transport) or 0
				if type(tx) == "number" then
					local c, s = math.cos(yaw), math.sin(yaw)
					return tx + (x * c - y * s), ty + (x * s + y * c), tz + z
				end
			end
		end
		return x, y, z
	end

	b.ObjectFacing = function(object)
		if object == nil then return nil end
		local facing = Omni.ObjectRotation(object)
		if type(facing) ~= "number" then return nil end
		if Omni.ObjectTransport then
			local transport = Omni.ObjectTransport(object)
			if transport then
				local tf = Omni.ObjectRotation(transport)
				if type(tf) == "number" then
					facing = (facing + tf) % (2 * math.pi)
				end
			end
		end
		return facing
	end

	b.UnitTarget = function(unit)
		if unit == nil then return nil end
		local targetGuid = Omni.ObjectTargetGuid(unit)
		if type(targetGuid) ~= "string" or targetGuid == "" then return nil end
		if Omni.Object(targetGuid) == nil then return nil end
		return targetGuid
	end

	b.UnitCreator = function(unit)
		if unit == nil then return nil end
		local creator = Omni.ObjectCreator(unit)
		if not creator then return nil end
		return Omni.ObjectGUID(creator)
	end

	b.UnitBoundingRadius = function(unit)
		if unit == nil then return nil end
		local r = Omni.ObjectBoundingRadius(unit)
		return type(r) == "number" and r or nil
	end

	b.UnitCombatReach = function(unit)
		if unit == nil then return nil end
		local r = Omni.ObjectCombatReach(unit)
		return type(r) == "number" and r or nil
	end

	b.UnitFlags = function(unit)
		if unit == nil or not Omni.ObjectUnitFlags then return nil end
		local flags = Omni.ObjectUnitFlags(unit)
		return type(flags) == "number" and flags or nil
	end

	b.ObjectDynamicFlags = function(object)
		if object == nil then return nil end
		if Omni.ObjectDynamicFlags then
			local flags = Omni.ObjectDynamicFlags(object)
			if type(flags) == "number" then return flags end
		end
		if Omni.ObjectFlags then
			local f1, _, _, _, _, _, dynFlags = Omni.ObjectFlags(object)
			if b.ObjectIsGameObject(object) then
				return type(f1) == "number" and f1 or nil
			end
			return type(dynFlags) == "number" and dynFlags or nil
		end
		return nil
	end

	if Omni.ObjectHeight then
		b.ObjectHeight = function(object)
			if object == nil then return nil end
			local h = Omni.ObjectHeight(object)
			return type(h) == "number" and h or nil
		end
	end

	if Omni.CameraPosition then
		b.GetCameraPosition = function()
			return Omni.CameraPosition()
		end
	end

	-- 射线碰撞检测：BR 约定未发生碰撞时必须返回 nil，兼容 TCX 无遮挡返回终点坐标或 (0,0,0) 的情况
	b.TraceLine = function(sx, sy, sz, ex, ey, ez, flags)
		if not (sx and sy and sz and ex and ey and ez) then return nil end
		local hx, hy, hz
		if flags ~= nil then
			hx, hy, hz = Omni.TraceLine(sx, sy, sz, ex, ey, ez, flags)
		else
			hx, hy, hz = Omni.TraceLine(sx, sy, sz, ex, ey, ez)
		end
		if type(hx) ~= "number" or type(hy) ~= "number" or type(hz) ~= "number" then
			return nil
		end
		if math.abs(hx) < 0.001 and math.abs(hy) < 0.001 and math.abs(hz) < 0.001 then
			if (ex * ex + ey * ey + ez * ez) > 1.0 then
				return nil
			end
		end
		local dx, dy, dz = hx - ex, hy - ey, hz - ez
		if (dx * dx + dy * dy + dz * dz) < 0.001 then
			return nil
		end
		return hx, hy, hz
	end

	------------------------------------------------------------------------------------------------
	-- 5. 地面指向性技能与屏幕坐标投影 (Ground Spells & Screen)
	------------------------------------------------------------------------------------------------
	b.IsAoEPending = function()
		return _G.SpellIsTargeting and unwrapValue(_G.SpellIsTargeting()) or false
	end

	b.CancelPendingSpell = function()
		return Omni.Unlock("SpellStopTargeting")
	end

	b.ClickPosition = function(x, y, z)
		if not (x and y and z) then return false end
		return Omni.ClickPosition(x, y, z)
	end

	b.GetMousePosition = function()
		if _G.GetCursorPosition then
			return unwrapResults(_G.GetCursorPosition())
		end
		return 0, 0
	end

	-- 将 GetMousePosition 返回的左下角原点像素坐标转换为 TCX NDC 坐标 [-1, 1]（左上角为 -1,-1）
	local defaultGroundFlags = bitBor and bitBor(0x1, 0x10, 0x100) or 0x111
	b.ScreenToWorld = function(x, y, flags)
		if type(x) ~= "number" or type(y) ~= "number" then return nil end
		local uiParent = _G.UIParent
		if not uiParent then return nil end
		local scale = uiParent:GetEffectiveScale()
		local screenW = uiParent:GetWidth() * scale
		local screenH = uiParent:GetHeight() * scale
		if screenW <= 0 or screenH <= 0 then return nil end
		local ndcX = (x / screenW) * 2 - 1
		local ndcY = 1 - (y / screenH) * 2
		local wx, wy, wz = Omni.ScreenToWorld(ndcX, ndcY, flags or defaultGroundFlags)
		if type(wx) ~= "number" then return nil end
		return wx, wy, wz
	end

	-- 将 TCX WorldToScreen 返回的 NDC 坐标 [-1, 1] 转换为 BR 期望的 UIParent 左上角偏移（sy 向下为负）
	if Omni.WorldToScreen then
		b.WorldToScreen = function(x, y, z)
			if not (x and y and z) then return nil end
			local ndcX, ndcY = Omni.WorldToScreen(x, y, z)
			if type(ndcX) ~= "number" or type(ndcY) ~= "number" then return nil end
			local uiParent = _G.UIParent
			if not uiParent then return nil end
			local scale = uiParent:GetScale()
			local width = uiParent:GetWidth() * scale
			local height = uiParent:GetHeight() * scale
			local sx = (ndcX + 1) * 0.5 * width
			local sy = -(ndcY + 1) * 0.5 * height
			return sx, sy
		end
	end

	------------------------------------------------------------------------------------------------
	-- 6. 受保护动作与交互控制 (Actions & Protected Calls)
	-- 注意：现代客户端（Retail 11.x+/12.x、Forever、Titan）可能从普通 _G 隐藏部分受保护函数，
	-- 但仍可通过 Omni.Unlock 在底层特权环境中调用，因此必须无条件挂载到 br.game 防止 nil 调用报错
	------------------------------------------------------------------------------------------------
	for _, name in ipairs(protectedSimpleList) do
		local fnName = name
		if nativeGlobals[fnName] ~= nil then
			b[fnName] = function(...)
				return Omni.Unlock(fnName, ...)
			end
		else
			b[fnName] = function(...)
				local ok, r1, r2, r3, r4 = pcall(Omni.Unlock, fnName, ...)
				if ok then return r1, r2, r3, r4 end
			end
		end
	end

	-- RunMacroText 专享兼容：现代客户端已将其从全局移至特权环境中的 C_Macro.RunMacroText(text, button)
	b.RunMacroText = function(macroText, button)
		if type(macroText) ~= "string" or macroText == "" then return end
		if nativeGlobals.RunMacroText ~= nil then
			return Omni.Unlock("RunMacroText", macroText, button)
		end
		local ok, res = pcall(Omni.Unlock, "C_Macro.RunMacroText", macroText, button or "button")
		if ok then return res end
		local ok2, res2 = pcall(Omni.Unlock, "RunMacroText", macroText, button)
		if ok2 then return res2 end
		-- 针对 /console CVar 指令的兜底处理
		local cvar, val = macroText:match("^%s*/console%s+(%S+)%s+(.+)$")
		if cvar and val then
			pcall(Omni.Unlock, "C_CVar.SetCVar", cvar, val)
		end
	end

	b.CastSpellByName = function(spellName, unit)
		if spellName == nil then return end
		return unlockWithOptionalUnit("CastSpellByName", spellName, unit)
	end

	b.CastSpellByID = function(spellID, unit)
		if spellID == nil then return end
		return unlockWithOptionalUnit("CastSpellByID", spellID, unit)
	end

	b.PetAttack = function(unit)
		if unit == nil then return Omni.Unlock("PetAttack") end
		return callWithSingleUnit(function(tok) return Omni.Unlock("PetAttack", tok) end, unit)
	end

	b.UseItemByName = function(itemName, unit)
		if itemName == nil then return end
		if type(_G.UseItemByName) == "function" then
			return unlockWithOptionalUnit("UseItemByName", itemName, unit)
		end
		local ok, res = pcall(unlockWithOptionalUnit, "C_Item.UseItemByName", itemName, unit)
		if ok then return res end
		local ok2, res2 = pcall(unlockWithOptionalUnit, "UseItemByName", itemName, unit)
		if ok2 then return res2 end
	end

	b.UseContainerItem = function(bag, slot, unit)
		local fnName = type(_G.UseContainerItem) == "function" and "UseContainerItem" or "C_Container.UseContainerItem"
		if unit == nil then
			local ok, res = pcall(Omni.Unlock, fnName, bag, slot)
			if ok then return res end
			return
		end
		return callWithSingleUnit(function(tok)
			local ok, res = pcall(Omni.Unlock, fnName, bag, slot, tok)
			if ok then return res end
		end, unit)
	end

	if _G.GetComboPoints then
		b.GetComboPoints = function(unit, target)
			return callWithDualUnits(function(t1, t2)
				return Omni.Unlock("GetComboPoints", t1 or "player", t2 or "target")
			end, unit or "player", target or "target")
		end
	end

	b.TargetUnit = function(unit)
		if unit == nil then return end
		if Omni.SetTargetObject and Omni.Object(unit) ~= nil then
			return Omni.SetTargetObject(unit)
		end
		if isNativeToken(unit) then
			return Omni.Unlock("TargetUnit", unit)
		end
	end

	b.ObjectInteract = function(object)
		if object == nil then return false end
		return Omni.RightClickObject(object)
	end
	b.InteractUnit = b.ObjectInteract

	if Omni.FaceDirection then
		b.FaceDirection = function(radians, sendPacket)
			if type(radians) ~= "number" then return end
			return Omni.FaceDirection(radians, sendPacket ~= false)
		end
	end

	------------------------------------------------------------------------------------------------
	-- 7. 原生单位函数、光环命名空间与战斗日志的多态封装
	------------------------------------------------------------------------------------------------
	for _, name in ipairs(singleUnitQueryList) do
		local fn = nativeGlobals[name]
		if fn then
			local safeFn = makeSafeCaller(name, fn)
			b[name] = function(unit, ...)
				return callWithSingleUnit(safeFn, unit, ...)
			end
		end
	end

	for _, name in ipairs(dualUnitQueryList) do
		local fn = nativeGlobals[name]
		if fn then
			local safeFn = makeSafeCaller(name, fn)
			b[name] = function(...)
				return callWithDualUnits(safeFn, ...)
			end
		end
	end

	-- 高频无副作用特化函数（避免不必要的 mouseover 切换开销）
	b.UnitGUID = function(unit)
		return getUnitGUID(unit)
	end

	b.UnitExists = function(unit)
		if unit == nil then return false end
		if isNativeToken(unit) and _G.UnitExists then
			return unwrapValue(_G.UnitExists(unit)) and true or false
		end
		if type(unit) == "userdata" then
			return Omni.ObjectGUID(unit) ~= nil
		end
		return Omni.Object(unit) ~= nil
	end

	b.UnitIsPlayer = function(unit)
		if unit == nil then return false end
		if not isNativeToken(unit) and Omni.Object(unit) ~= nil then
			local t = Omni.ObjectType(unit)
			return t == 6 or t == 7
		end
		if nativeGlobals.UnitIsPlayer then
			return callWithSingleUnit(nativeGlobals.UnitIsPlayer, unit) and true or false
		end
		return false
	end

	b.UnitIsUnit = function(u1, u2)
		if u1 == nil or u2 == nil then return false end
		if isNativeToken(u1) and isNativeToken(u2) and _G.UnitIsUnit then
			return unwrapValue(_G.UnitIsUnit(u1, u2)) and true or false
		end
		local g1 = getUnitGUID(u1)
		local g2 = getUnitGUID(u2)
		return g1 ~= nil and g1 == g2
	end

	-- 尸体/对象可拾取高精度检测（优先使用 TCX 12.0.5+ 底层 Descriptor DynamicFlags 直读）
	b.CanLootUnit = function(unitOrGuid)
		if unitOrGuid == nil then return false end
		if Omni.ObjectLootable and Omni.Object(unitOrGuid) ~= nil then
			return Omni.ObjectLootable(unitOrGuid) and true or false
		end
		if _G.CanLootUnit then
			local guid = getUnitGUID(unitOrGuid) or (type(unitOrGuid) == "string" and unitOrGuid) or nil
			if guid then
				return unwrapValue(_G.CanLootUnit(guid)) and true or false
			end
		end
		return false
	end

	if _G.IsSpellInRange then
		local safeIsSpellInRange = makeSafeCaller("IsSpellInRange", _G.IsSpellInRange)
		b.IsSpellInRange = function(spell, unit)
			return callWithSecondUnit(safeIsSpellInRange, spell, unit)
		end
	end

	if type(_G.AuraUtil) == "table" then
		local rawAuraUtil = _G.AuraUtil
		local safeFindAura = rawAuraUtil.FindAuraByName and makeSafeCaller("AuraUtil.FindAuraByName", rawAuraUtil.FindAuraByName) or nil
		b.AuraUtil = setmetatable({
			FindAuraByName = safeFindAura and function(auraName, unit, ...)
				return callWithSecondUnit(safeFindAura, auraName, unit, ...)
			end or nil,
		}, { __index = rawAuraUtil })
	end

	-- C_UnitAuras 命名空间代理：支持多态对象参数，并通过 Omni.Unlock 彻底绕过 12.x Taint 访问封锁与 Secret 标记
	if type(_G.C_UnitAuras) == "table" then
		local rawCUA = _G.C_UnitAuras
		local cuaOverrides = {}
		for _, method in ipairs({ "GetAuraDataByIndex", "GetBuffDataByIndex", "GetDebuffDataByIndex", "GetAuraDataBySpellName", "GetAuraDataByAuraInstanceID", "GetAuraDataBySlot", "GetAuraSlots" }) do
			local fn = rawCUA[method]
			if type(fn) == "function" then
				local safeFn = makeSafeCaller("C_UnitAuras." .. method, fn)
				cuaOverrides[method] = function(unit, ...)
					return callWithSingleUnit(safeFn, unit, ...)
				end
			end
		end
		b.C_UnitAuras = setmetatable(cuaOverrides, {
			__index = function(t, k)
				local fn = rawCUA[k]
				if type(fn) ~= "function" then return fn end
				local wrapped = makeSafeCaller("C_UnitAuras." .. tostring(k), fn)
				rawset(t, k, wrapped)
				return wrapped
			end,
		})
	end

	-- C_Spell 命名空间代理：处理 IsSpellInRange 多态单位参数并对所有方法挂载抗 Taint 安全解包
	if type(_G.C_Spell) == "table" then
		local rawCS = _G.C_Spell
		local csOverrides = {}
		if type(rawCS.IsSpellInRange) == "function" then
			local safeFn = makeSafeCaller("C_Spell.IsSpellInRange", rawCS.IsSpellInRange)
			csOverrides.IsSpellInRange = function(spell, unit)
				return callWithSecondUnit(safeFn, spell, unit)
			end
		end
		b.C_Spell = setmetatable(csOverrides, {
			__index = function(t, k)
				local fn = rawCS[k]
				if type(fn) ~= "function" then return fn end
				local wrapped = makeSafeCaller("C_Spell." .. tostring(k), fn)
				rawset(t, k, wrapped)
				return wrapped
			end,
		})
	end

	-- C_QuestLog 命名空间代理：处理 UnitIsRelatedToActiveQuest 多态单位参数
	if type(_G.C_QuestLog) == "table" then
		local rawCQL = _G.C_QuestLog
		local cqlOverrides = {}
		if type(rawCQL.UnitIsRelatedToActiveQuest) == "function" then
			local safeFn = makeSafeCaller("C_QuestLog.UnitIsRelatedToActiveQuest", rawCQL.UnitIsRelatedToActiveQuest)
			cqlOverrides.UnitIsRelatedToActiveQuest = function(unit)
				return callWithSingleUnit(safeFn, unit)
			end
		end
		b.C_QuestLog = setmetatable(cqlOverrides, {
			__index = function(t, k)
				local fn = rawCQL[k]
				if type(fn) ~= "function" then return fn end
				local wrapped = makeSafeCaller("C_QuestLog." .. tostring(k), fn)
				rawset(t, k, wrapped)
				return wrapped
			end,
		})
	end

	-- C_Map 命名空间代理：处理 GetBestMapForUnit 多态单位参数
	if type(_G.C_Map) == "table" then
		local rawCM = _G.C_Map
		local cmOverrides = {}
		if type(rawCM.GetBestMapForUnit) == "function" then
			local safeFn = makeSafeCaller("C_Map.GetBestMapForUnit", rawCM.GetBestMapForUnit)
			cmOverrides.GetBestMapForUnit = function(unit)
				return callWithSingleUnit(safeFn, unit)
			end
		end
		b.C_Map = setmetatable(cmOverrides, {
			__index = function(t, k)
				local fn = rawCM[k]
				if type(fn) ~= "function" then return fn end
				local wrapped = makeSafeCaller("C_Map." .. tostring(k), fn)
				rawset(t, k, wrapped)
				return wrapped
			end,
		})
	end

	-- 跨版本已迁移或缺失的全局查询函数安全兜底（防止 BR 无防护直接调用引发 nil 报错）
	if nativeGlobals.PlayerHasToy == nil then
		b.PlayerHasToy = function() return false end
	end

	if nativeGlobals.GetSpellBaseCooldown == nil then
		b.GetSpellBaseCooldown = function(spellID)
			if _G.C_Spell and type(_G.C_Spell.GetSpellBaseCooldown) == "function" then
				return unwrapResults(_G.C_Spell.GetSpellBaseCooldown(spellID))
			end
			return 0, 0
		end
	end

	if nativeGlobals.IsSpellKnown == nil then
		b.IsSpellKnown = function(spellID, isPet)
			if spellID == nil then return false end
			if _G.C_SpellBook and type(_G.C_SpellBook.IsSpellKnown) == "function" then
				local bank = isPet
					and (_G.Enum and _G.Enum.SpellBookSpellBank and _G.Enum.SpellBookSpellBank.Pet or 1)
					or (_G.Enum and _G.Enum.SpellBookSpellBank and _G.Enum.SpellBookSpellBank.Player or 0)
				return unwrapValue(_G.C_SpellBook.IsSpellKnown(spellID, bank)) and true or false
			end
			return false
		end
	end

	if nativeGlobals.IsPlayerSpell == nil then
		b.IsPlayerSpell = function(spellID)
			if spellID == nil then return false end
			if type(_G.IsSpellKnownOrOverridesKnown) == "function" then
				return unwrapValue(_G.IsSpellKnownOrOverridesKnown(spellID)) and true or false
			end
			if _G.C_SpellBook and type(_G.C_SpellBook.IsSpellKnown) == "function" then
				local bank = _G.Enum and _G.Enum.SpellBookSpellBank and _G.Enum.SpellBookSpellBank.Player or 0
				return unwrapValue(_G.C_SpellBook.IsSpellKnown(spellID, bank)) and true or false
			end
			return false
		end
	end

	-- 多语言客户端专精名称规范化：
	-- BR 的 Bootstrap:resolveSpec() 与 Spells:loadSpecSpells() 直接使用 GetSpecializationInfoForSpecID(specID)
	-- 的第 2 个返回值拼接磁盘路径 Expansions/<Flavour>/<CLASS>/<SpecName>.lua（如 Feral.lua）；
	-- 在中文等非英语客户端中原生 API 返回本地化名称（如 "野性"），会导致专精法术/Buff 表加载失败。
	local origGetSpecInfoByID = _G.GetSpecializationInfoForSpecID
		or (_G.C_SpecializationInfo and _G.C_SpecializationInfo.GetSpecializationInfoForSpecID)
	if type(origGetSpecInfoByID) == "function" then
		local fnPath = type(_G.GetSpecializationInfoForSpecID) == "function"
			and "GetSpecializationInfoForSpecID"
			or "C_SpecializationInfo.GetSpecializationInfoForSpecID"
		local rawGetSpecInfoByID = makeSafeCaller(fnPath, origGetSpecInfoByID)
		local specIdToEnglishKey = nil
		local function resolveEnglishSpecKey(specID)
			if type(specID) ~= "number" then return nil end
			if not specIdToEnglishKey and br.lists and type(br.lists.spec) == "table" then
				specIdToEnglishKey = {}
				for _, classSpecs in pairs(br.lists.spec) do
					if type(classSpecs) == "table" then
						for engKey, id in pairs(classSpecs) do
							if type(id) == "number" and type(engKey) == "string" then
								specIdToEnglishKey[id] = engKey
							end
						end
					end
				end
			end
			return specIdToEnglishKey and specIdToEnglishKey[specID] or nil
		end

		b.GetSpecializationInfoForSpecID = function(specID, ...)
			local id, name, description, icon, role, classFile, className = rawGetSpecInfoByID(specID, ...)
			local engKey = resolveEnglishSpecKey(id or specID)
			if engKey then
				name = engKey
			end
			return id, name, description, icon, role, classFile, className
		end
	end

	-- C_Container 兼容：现代客户端将按 itemID 查询冷却的 GetItemCooldown 移至 C_Item.GetItemCooldown
	if type(_G.C_Container) == "table" then
		local rawCC = _G.C_Container
		local ccOverrides = {}
		if rawCC.GetItemCooldown == nil and _G.C_Item and type(_G.C_Item.GetItemCooldown) == "function" then
			local itemCD = _G.C_Item.GetItemCooldown
			ccOverrides.GetItemCooldown = function(itemID)
				return unwrapResults(itemCD(itemID))
			end
		end
		if next(ccOverrides) ~= nil or hasSecrets then
			b.C_Container = setmetatable(ccOverrides, {
				__index = function(t, k)
					local fn = rawCC[k]
					if type(fn) ~= "function" then return fn end
					local wrapped = makeSafeCaller("C_Container." .. tostring(k), fn)
					rawset(t, k, wrapped)
					return wrapped
				end,
			})
		end
	end

	-- 在含有 Secret Value 的客户端上，对全局数据查询函数及其余 C_* 命名空间统一挂载抗 Taint 自动解包代理
	if hasSecrets then
		for _, name in ipairs(plainGlobalQueryList) do
			local fn = nativeGlobals[name]
			if fn and rawget(unlockers.functions, name) == nil then
				b[name] = makeSafeCaller(name, fn)
			end
		end
		for _, nsName in ipairs({
			"C_ActionBar", "C_ChallengeMode", "C_ClassTalents", "C_Container",
			"C_Item", "C_LossOfControl", "C_SpecializationInfo", "C_SpellBook",
			"C_TaskQuest", "C_TooltipInfo", "C_Traits",
		}) do
			local rawNS = _G[nsName]
			if type(rawNS) == "table" and rawget(unlockers.functions, nsName) == nil then
				b[nsName] = setmetatable({}, {
					__index = function(t, k)
						local fn = rawNS[k]
						if type(fn) ~= "function" then return fn end
						local wrapped = makeSafeCaller(nsName .. "." .. tostring(k), fn)
						rawset(t, k, wrapped)
						return wrapped
					end,
				})
			end
		end
	end

	-- 战斗日志底层内存直读（突破 12.x / Forever 原版战斗日志事件保护限制）
	if type(Omni.GetCurrentEventInfo) == "function" then
		b.CombatLogGetCurrentEventInfo = function()
			return unwrapResults(Omni.GetCurrentEventInfo())
		end
	elseif type(_G.CombatLogGetCurrentEventInfo) == "function" then
		local rawCombatLog = _G.CombatLogGetCurrentEventInfo
		b.CombatLogGetCurrentEventInfo = function()
			return unwrapResults(rawCombatLog())
		end
	end

	------------------------------------------------------------------------------------------------
	-- 8. 文件系统接口 (File System)
	-- 注意：BR 通过 GetWoWDirectory() .. sep .. "BadRotations" 拼接插件目录；
	-- 此处返回相对于 TCX-Omni 运行目录的 "scripts"（不能返回魔兽客户端 _retail_ 目录）
	------------------------------------------------------------------------------------------------
	local addonName = (br.loader and br.loader.addonName) or "BadRotations"
	local scriptsRoot = "scripts"
	if Omni.FileExists and not Omni.FileExists(scriptsRoot .. "/" .. addonName .. "/" .. addonName .. ".toc") then
		local listDirs = Omni.ListDirectories or Omni.ListFolders
		if type(listDirs) == "function" then
			local subDirs = listDirs("scripts")
			if type(subDirs) == "table" then
				for _, sub in ipairs(subDirs) do
					if type(sub) == "string" and sub ~= "." and sub ~= ".." then
						local candidate = "scripts/" .. (sub:match("([^/\\]+)$") or sub)
						if Omni.FileExists(candidate .. "/" .. addonName .. "/" .. addonName .. ".toc") then
							scriptsRoot = candidate
							break
						end
					end
				end
			end
		end
	end
	local addonRoot = scriptsRoot .. "/" .. addonName

	b.GetWoWDirectory = function()
		return scriptsRoot
	end

	b.ReadFile = function(path)
		if type(path) ~= "string" or path == "" then return nil end
		local norm = normalizePath(path)
		if Omni.FileExists and not Omni.FileExists(norm) then
			return nil
		end
		local data = Omni.ReadFile(norm)
		-- TCX ReadFile 失败返回 false，按 BR 契约统一转换为 nil
		if type(data) ~= "string" then
			return nil
		end
		return data
	end

	b.WriteFile = function(path, data, append)
		if type(path) ~= "string" or path == "" then return false end
		local norm = normalizePath(path)
		local isAppend = append and true or false
		if isAppend and Omni.FileExists and not Omni.FileExists(norm) then
			isAppend = false
		end
		return Omni.WriteFile(norm, tostring(data or ""), isAppend)
	end

	b.CreateDirectory = function(path)
		if type(path) ~= "string" or path == "" then return false end
		return Omni.CreateDirectory(normalizePath(path))
	end

	b.DirectoryExists = function(path)
		if type(path) ~= "string" or path == "" then return false end
		return Omni.DirectoryExists(normalizePath(path)) and true or false
	end

	b.GetDirectoryFiles = function(folder)
		if type(folder) ~= "string" or folder == "" then return {} end
		local norm = normalizePath(folder)
		if Omni.DirectoryExists and not Omni.DirectoryExists(norm) then
			return {}
		end
		local files = Omni.ListFiles(norm)
		local names = {}
		if type(files) == "table" then
			for _, entry in ipairs(files) do
				if type(entry) == "string" then
					local fileName = entry:match("([^/\\]+)$") or entry
					if fileName:match("%.lua$") then
						names[#names + 1] = fileName
					end
				end
			end
		end
		return names
	end

	-- 自动检测并同步 UI 材质与字体至魔兽客户端 Interface/AddOns/Media
	pcall(ensureMediaAssets, addonRoot)

	unlockers.nativeAppend = true
	unlockers.raw = Omni
	if not announcedLoaded then
		announcedLoaded = true
		b.print("TCX 解锁器已加载")
	end
	return true
end)
