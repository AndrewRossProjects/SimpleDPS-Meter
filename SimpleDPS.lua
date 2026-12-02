local SimpleDPS = {
	FORMAT_CHANGED = "SimpleDPS_Format_Change",
	BEHAVIOR_CHANGED = "SimpleDPS_Behavior_Change",
	
	RESET_IMMEDIATELY = 1,
	RESET_DEFERRED = 2,
	RESET_LAZY = 3,
	
	name = "SimpleDPS",
	
	inCombat = false,
	inDebug = false,

	Initialize = function (self)	
		self.config = ZO_SavedVars:NewAccountWide("SimpleDPSSavedVariables", 1, nil, {
			damageFormat = "DPS (Percentage)",
			resetBehavior = self.RESET_DEFERRED,
			showPreviousFight = true,
			autoHideEnabled = false,
			windowAlpha = 1,
			windowScale = 1,
			backgroundColor = "FF000000",
			staticTextColor = "FFFF0000",
			activeTextColor = "FFFFFFFF",
			inactiveTextColor = "FF00FF00",
			debug = false
		})

		self.inDebug = self.config.debug

		if self.inDebug then
			self.fights = {}
		end

		self:SetAlpha()		
		self:RestorePosition()
		self:setFormatFunction()
		self.ConfigUI:setWindowScale(self.config.windowScale)
		self.ConfigUI:setStaticTextColor(self.config.staticTextColor)
		self.ConfigUI:setActiveTextColor(self.config.activeTextColor)
		self.ConfigUI:setInactiveTextColor(self.config.inactiveTextColor)
		
		if not self.config.showPreviousFight then
			self:hidePreviousFight()
		end
		
		self.combatLoopId = self.name .. "Recalculate"
		self.combatEventCallbackId = self.name .. "CombatEvent"
		self.resetCallbackId = self.name .. "ResetMeter"
		self.hudCallbackId = self.name .. "AddToHud"
	  
		if not self.config.autoHideEnabled then
			self:AddToHud()
		end
	  
		if IsUnitInCombat("player") then
			self:registerCombat()
		elseif self.config.autoHideEnabled then
			self:hideMeter()
		end
		
		EVENT_MANAGER:RegisterForEvent(self.name, EVENT_PLAYER_COMBAT_STATE, function(eventCode, playerInCombat) self:OnCombatStateChange(eventCode, playerInCombat) end)

		local resultFilters = {ACTION_RESULT_DOT_TICK, ACTION_RESULT_DOT_TICK_CRITICAL, ACTION_RESULT_DAMAGE, ACTION_RESULT_DAMAGE_SHIELDED, ACTION_RESULT_BLOCKED_DAMAGE, ACTION_RESULT_CRITICAL_DAMAGE, ACTION_RESULT_PRECISE_DAMAGE, ACTION_RESULT_WRECKING_DAMAGE}
		local targetFilters = {COMBAT_UNIT_TYPE_NONE, COMBAT_UNIT_TYPE_OTHER, COMBAT_UNIT_TYPE_TARGET_DUMMY}

		local registerFilteredEvent = function (id, callback, ...)
			if not EVENT_MANAGER:RegisterForEvent(id, EVENT_COMBAT_EVENT, callback) then
				self:registerMessage("Callback failed to register: %s", id)
			end
			if not EVENT_MANAGER:AddFilterForEvent(id, EVENT_COMBAT_EVENT, ...) then
				self:registerMessage("Filter rejected: %s", id)
			end
			self:registerMessage("Registered callback: %s", id)
		end

		local onDamageEvent = function (...) self:OnDamageEvent(...) end

		for _, result in ipairs(resultFilters) do
			for _, target in ipairs(targetFilters) do
				registerFilteredEvent(self.combatEventCallbackId .. '_R' .. result .. '_T' .. target, onDamageEvent,
					REGISTER_FILTER_TARGET_COMBAT_UNIT_TYPE, target, REGISTER_FILTER_COMBAT_RESULT, result)
			end
		end

		-- Debug only: an independent listener (result filter only) that tallies every damage event by
		-- source and target unit, including damage the meter ignores. It mirrors the meter's counting
		-- rules, so its "counted" totals can be checked against the Player : Group line.
		if self.inDebug then
			local countedTargets = {}
			for _, target in ipairs(targetFilters) do countedTargets[target] = true end

			local onDebugEvent = function (...)
				local sourceType, _, targetType, hitValue = select(8, ...)
				local targetUnitId = select(16, ...)
				local isPlayer = sourceType == COMBAT_UNIT_TYPE_PLAYER or sourceType == COMBAT_UNIT_TYPE_PLAYER_PET
				local counted = countedTargets[targetType] == true and hitValue > 0
					and (isPlayer or (sourceType ~= COMBAT_UNIT_TYPE_TARGET_DUMMY and targetUnitId ~= 0))
				self:trackDamageEvent(counted, ...)
			end

			for _, result in ipairs(resultFilters) do
				registerFilteredEvent(self.combatEventCallbackId .. 'Debug_R' .. result, onDebugEvent,
					REGISTER_FILTER_COMBAT_RESULT, result)
			end
		end

		SLASH_COMMANDS["/simpledps"] = function() SimpleDPS.ConfigUI:openMenu() end
		SLASH_COMMANDS["/simpledpsdebug"] = function()
			SimpleDPS.config.debug = not SimpleDPS.config.debug
			d("SimpleDPS debug " .. (SimpleDPS.config.debug and "on" or "off") .. " - /reloadui to apply")
		end
		
		self:registerMessage("%s Initialized", self.name)
	end,

	OnAddOnLoaded = function (self, _, addonName)
		if addonName == self.name then
			EVENT_MANAGER:UnregisterForEvent(self.name, EVENT_ADD_ON_LOADED)
			EVENT_MANAGER:RegisterForEvent(self.name .. "Activated", EVENT_PLAYER_ACTIVATED, function()
				EVENT_MANAGER:UnregisterForEvent(self.name .. "Activated", EVENT_PLAYER_ACTIVATED)
				self:flushMessages()
			end)
			self:Initialize()
		end
	end,
	
	AddToHud = function (self)
		self:registerMessage("Adding HUD fragment")
		if ZO_HUDFadeSceneFragment and HUD_SCENE and HUD_UI_SCENE then
			self.hudFragment = ZO_SimpleSceneFragment:New(SimpleDPSIndicator, nil, 0)
			HUD_SCENE:AddFragment(self.hudFragment)
			HUD_UI_SCENE:AddFragment(self.hudFragment)			
			EVENT_MANAGER:UnregisterForUpdate(self.hudCallbackId)
			self:registerMessage("HUD fragment added")
		else
			EVENT_MANAGER:RegisterForUpdate(self.hudCallbackId, 5000, function() self:AddToHud() end)
		end
	end,
	
	RemoveFromHud = function (self)
		self:registerMessage("Removing HUD fragment")
		if ZO_HUDFadeSceneFragment and HUD_SCENE and HUD_UI_SCENE then
			HUD_SCENE:RemoveFragment(self.hudFragment)
			HUD_UI_SCENE:RemoveFragment(self.hudFragment)		
			self:registerMessage("HUD fragment removed")
		end
	end,
	
	SetAlpha = function (self)
		SimpleDPSIndicator:SetAlpha(self.config.windowAlpha)
		self.ConfigUI:setBackgroundColor(self.config.backgroundColor)
	end,

	OnCombatStateChange = function (self, eventCode, playerInCombat)
		self:registerMessage("Combat state change: %s  %i", tostring(playerInCombat), eventCode)
		if playerInCombat == self.inCombat then
			return
		end
		
		if not playerInCombat then
			self:registerMessage("Leaving combat")
			self:unregisterCombat()
		else
			self:registerMessage("Entering combat")
			self:registerCombat()
		end
	end,

	OnDamageEvent = function(self, eventCode, result, isError, abilityName, abilityGraphic, actionSlotType, sourceName, sourceType, targetName, targetType, hitValue, powerType, damageType, log, sourceUnitId, targetUnitId)
		if hitValue <= 0 then return end

		if sourceType == COMBAT_UNIT_TYPE_PLAYER or sourceType == COMBAT_UNIT_TYPE_PLAYER_PET then
			self:OnPlayerCombatEvent(hitValue)
		elseif sourceType ~= COMBAT_UNIT_TYPE_TARGET_DUMMY and targetUnitId ~= 0 then
			-- Group members (reported as NONE with unit id 0), companions, NPC allies. ESO hides the
			-- target id (0) when other players hit mobs unrelated to us, so those are never counted.
			self:OnGroupCombatEvent(hitValue)
		end
	end,

	OnGroupCombatEvent = function(self, hitValue)
		if self.inCombat then
			self.currentFight.groupDamage = self.currentFight.groupDamage + hitValue
		end
	end,

	OnPlayerCombatEvent = function(self, hitValue)
		if not self.inCombat then
			self:registerMessage("Filter matched, but not in Combat. Trying to register... %s", tostring(IsUnitInCombat("player")))
			self:registerCombat()

			if not self.inCombat then
				self:registerMessage("Attempt to register combat failed. Storing hit")
				self.storedHit = { hitValue = hitValue, timestamp = os.time() }
				return
			end
		end

		if not self.currentFight.effectiveStart then self.currentFight.effectiveStart = GetGameTimeMilliseconds() end
		self.currentFight.damage = self.currentFight.damage + hitValue
		self.currentFight.effectiveFinish = GetGameTimeMilliseconds()
	end,

	calculate = function (self, postmark)
		local currentFight = self.currentFight
		local duration = math.max(postmark - (currentFight.effectiveStart or currentFight.start), 1000)
		
		currentFight.dps = (currentFight.damage / duration) * 1000		
		return currentFight
	end,

	recalculate = function (self)
		self:displayDamage(self:calculate(GetGameTimeMilliseconds()))
		self:synchronizeCombat()
	end,

	calculateEnd = function (self)		
		self:calculate(self.currentFight.effectiveFinish or self.currentFight.finish)
		local damageString = self:generateDamageString(self.currentFight)
		SimpleDPSIndicatorDpsLabelValue:SetText(damageString)
	end,

	resetDpsMeter = function (self)
		SimpleDPSIndicatorDpsLabelValue:SetText("--")
		SimpleDPSIndicatorDpsLabelValue:SetColor(ZO_ColorDef.FromARGBHexadecimal(self.config.activeTextColor):UnpackRGBA())
		local previousDamageString = self:generateDamageString(self.previousFight)
		
		if previousDamageString then
			SimpleDPSIndicatorLastDpsLabelValue:SetText(previousDamageString)
		end
	end,
	
	synchronizeCombat = function (self)
		local actual = IsUnitInCombat("player")
		
		if actual ~= self.inCombat then
			self:registerMessage("Trying to synchronize combat: %s", tostring(actual))
		
			if actual then
				self:registerMessage("Unsynchronized; Registering")
				self:registerCombat()
			else
				self:registerMessage("Unsynchronized; Unregistering")
				self:unregisterCombat()
			end
		end
	end,

	registerCombat = function (self)
		if self.inCombat then
			return self:registerMessage("Cannot register combat; Already in combat -- %s", tostring(self.inCombat))
		elseif not IsUnitInCombat("player") then
			return self:registerMessage("Cannot register combat; Player not in combat")
		end
		
		self.inCombat = true
		self.currentFight = {damage=0, groupDamage=0, dps=0}
		self.currentFight.start = GetGameTimeMilliseconds()
		self:resetDpsMeter()
		EVENT_MANAGER:RegisterForUpdate(self.combatLoopId, 1000, function() self:recalculate() end)		
		if self.config.autoHideEnabled then self:showMeter() end
		
		if self.storedHit and os.time() - self.storedHit.timestamp < 3 then
			self:registerMessage("Registering stored hit")
			self.currentFight.damage = self.currentFight.damage + self.storedHit.hitValue
		end
		
		if self.inDebug then
			self.fightId = os.date("%X")
			self.fights[self.fightId] = self.currentFight
			self:registerMessage("Combat registered: %s", self.fightId)
		end	
	end,

	unregisterCombat = function (self)
		if not self.inCombat then 
			return self:registerMessage("Cannot unregister combat! Already exited") 
		elseif IsUnitInCombat("player") then
			return self:registerMessage("Cannot unregister combat! Player still in combat")
		end
		
		self.inCombat = false
		EVENT_MANAGER:UnregisterForUpdate(self.combatLoopId)
		
		if self.currentFight then
			self.currentFight.finish = GetGameTimeMilliseconds()
			
			if self.currentFight.damage > 1 then 
				self.previousFight = self.currentFight 
				self:calculateEnd()
			end
			
			if self.inDebug then 
				self:registerMessage("Combat unregistered: %s . Length: %d s", self.fightId, (self.currentFight.finish - self.currentFight.start) / 1000)
				self.fightId = nil 
				self:printGroupComparison(self.currentFight) 
				self:printDamageEvents(self.currentFight)
			end
			
			if self.config.resetBehavior == self.RESET_IMMEDIATELY or self.currentFight.damage < 2 then
				self:resetDpsMeter()
			else
				SimpleDPSIndicatorDpsLabelValue:SetColor(ZO_ColorDef.FromARGBHexadecimal(self.config.inactiveTextColor):UnpackRGBA())
			end
		end
		
		self.currentFight = nil
		
		EVENT_MANAGER:RegisterForUpdate(self.resetCallbackId, 10000, function() self:softReset() end)			
	end,
	
	softReset = function (self)
		if not self.inCombat then
			if self.config.autoHideEnabled then
				self:hideMeter()
			end
			
			if self.config.resetBehavior == self.RESET_DEFERRED then self:resetDpsMeter() end
		end
		
		EVENT_MANAGER:UnregisterForUpdate(self.resetCallbackId)
	end,

	registerMessage = function (self, fmt, ...)
		if not self.inDebug then return end

		local msg = select("#", ...) > 0 and string.format(fmt, ...) or fmt

		if self.chatReady then
			d(msg)
		else
			self.pendingMessages = self.pendingMessages or {}
			table.insert(self.pendingMessages, msg)
		end
	end,

	flushMessages = function (self)
		self.chatReady = true

		for _, msg in ipairs(self.pendingMessages or {}) do
			d(msg)
		end

		self.pendingMessages = nil
	end,

	CONFIG_BUTTON_HIDE_DELAY = 1500,

	ShowConfigButton = function (self)
		EVENT_MANAGER:UnregisterForUpdate(self.name .. "HideConfigButton")
		SimpleDPSIndicatorConfigButton:SetHidden(false)
	end,

	-- One-shot: after CONFIG_BUTTON_HIDE_DELAY ms, hide the button unless the cursor is back over
	-- the window or the button (which overhangs the window's corner). Rescheduling restarts the timer.
	ScheduleConfigButtonHide = function (self)
		local id = self.name .. "HideConfigButton"
		EVENT_MANAGER:UnregisterForUpdate(id)
		EVENT_MANAGER:RegisterForUpdate(id, self.CONFIG_BUTTON_HIDE_DELAY, function()
			EVENT_MANAGER:UnregisterForUpdate(id)
			if MouseIsOver(SimpleDPSIndicator) or MouseIsOver(SimpleDPSIndicatorConfigButton) then return end
			SimpleDPSIndicatorConfigButton:SetHidden(true)
		end)
	end,

	OnIndicatorMoveStop = function (self, control)
		self.config.left = SimpleDPSIndicator:GetLeft()
		self.config.top = SimpleDPSIndicator:GetTop()
	end,

	RestorePosition = function (self)
		local left = self.config.left
		local top = self.config.top
		
		if left and top then
			SimpleDPSIndicator:ClearAnchors()
			SimpleDPSIndicator:SetAnchor(TOPLEFT, GuiRoot, TOPLEFT, left, top)
		end
	end,

	displayDamage = function (self, fight)	
		SimpleDPSIndicatorDpsLabelValue:SetText(
			self:generateDamageString(fight)
		)
	end,
	
	displayDpsString = function (self, str)
		SimpleDPSIndicatorDpsLabelValue:SetText(str)
	end,
	
	displayPreviousDps = function (self)
		if not self.previousFight then return end
		
		SimpleDPSIndicatorLastDpsLabelValue:SetText(self:generateDamageString(self.previousFight))
	end,

	generateDamageString = function (self, fight)
		if not fight then return end
		
		return self.formatFunction(fight)
	end,

	printGroupComparison = function (self, currentFight)
		local totalDamage = currentFight.damage + currentFight.groupDamage
		local playerPercentage = (currentFight.damage / totalDamage) * 100
		local groupPercentage = (currentFight.groupDamage / totalDamage) * 100
		
		self:registerMessage("Player : Group   %i : %i   %02.2f%% : %02.2f%%   (total: %s)", currentFight.damage, currentFight.groupDamage, playerPercentage, groupPercentage, self.damageFormat:unitize(totalDamage))
		self:registerMessage("Fight length %i s. Group DPS: %s", (currentFight.finish - currentFight.start) / 1000, self.damageFormat:unitize(totalDamage / math.max(currentFight.finish - currentFight.start, 1) * 1000))
	end,
	
	-- Debug only. ESO often sends empty unit names, so units are keyed by id and names are remembered
	-- (session-wide) from whichever event carries them, as source or as target.
	trackDamageEvent = function (self, counted, _, _, _, _, _, _, sourceName, sourceType, targetName, targetType, hitValue, _, _, _, sourceUnitId, targetUnitId)
		local unitNames = self.unitNames
		if not unitNames then
			unitNames = {}
			self.unitNames = unitNames
		end
		if sourceName and sourceName ~= "" then unitNames[sourceUnitId] = sourceName end
		if targetName and targetName ~= "" then unitNames[targetUnitId] = targetName end

		local fight = self.currentFight
		if not fight then return end

		local events = fight.damageEvents
		if not events then
			events = {}
			fight.damageEvents = events
		end

		local key = sourceType .. ":" .. sourceUnitId .. ">" .. targetType .. ":" .. targetUnitId
		local entry = events[key]
		if not entry then
			entry = { sourceType = sourceType, sourceUnitId = sourceUnitId, targetType = targetType, targetUnitId = targetUnitId, damage = 0, hits = 0, counted = 0, countedHits = 0 }
			events[key] = entry
		end

		entry.damage = entry.damage + hitValue
		entry.hits = entry.hits + 1
		if counted then
			entry.counted = entry.counted + hitValue
			entry.countedHits = entry.countedHits + 1
		end
	end,

	unitTypeName = function (self, unitType)
		if not self.UNIT_TYPE_NAMES then
			local names = {}
			for _, constant in ipairs({
				"COMBAT_UNIT_TYPE_NONE", "COMBAT_UNIT_TYPE_PLAYER", "COMBAT_UNIT_TYPE_PLAYER_PET",
				"COMBAT_UNIT_TYPE_PLAYER_COMPANION", "COMBAT_UNIT_TYPE_COMPANION", "COMBAT_UNIT_TYPE_GROUP",
				"COMBAT_UNIT_TYPE_TARGET_DUMMY", "COMBAT_UNIT_TYPE_OTHER",
			}) do
				local value = _G[constant]
				if value ~= nil then names[value] = (constant:gsub("^COMBAT_UNIT_TYPE_", "")) end
			end
			self.UNIT_TYPE_NAMES = names
		end

		return self.UNIT_TYPE_NAMES[unitType] or ("UNKNOWN(" .. tostring(unitType) .. ")")
	end,

	unitLabel = function (self, unitType, unitId)
		local rawName = self.unitNames and self.unitNames[unitId]
		if not rawName and unitType == COMBAT_UNIT_TYPE_PLAYER then rawName = GetUnitName("player") end
		local name = rawName and zo_strformat(SI_UNIT_NAME, rawName) or "(no name)"
		return string.format("[%s] %s #%s", self:unitTypeName(unitType), name, tostring(unitId))
	end,

	printDamageEvents = function (self, fight)
		if not fight.damageEvents then
			return self:registerMessage("Damage events: none recorded")
		end

		local list, total = {}, 0
		for _, entry in pairs(fight.damageEvents) do
			table.insert(list, entry)
			total = total + entry.damage
		end
		table.sort(list, function (a, b) return a.damage > b.damage end)

		self:registerMessage("Damage events (%d), source -> target:", #list)
		for _, entry in ipairs(list) do
			local countedNote
			-- Zero-damage hits (e.g. fully absorbed) are never counted, so judge by damage when there is some.
			if entry.countedHits == entry.hits or (entry.damage > 0 and entry.counted == entry.damage) then
				countedNote = "counted"
			elseif entry.countedHits == 0 then
				countedNote = "NOT counted"
			else
				countedNote = "counted " .. self.damageFormat:unitize(entry.counted)
			end
			self:registerMessage("  %s -> %s: %s (%d hits, %.1f%%) %s",
				self:unitLabel(entry.sourceType, entry.sourceUnitId), self:unitLabel(entry.targetType, entry.targetUnitId),
				self.damageFormat:unitize(entry.damage), entry.hits, (entry.damage / math.max(total, 1)) * 100, countedNote)
		end
	end,

	showMeter = function (self)
		SimpleDPSIndicator:SetHidden(false)
		self:AddToHud()
	end,
	
	hideMeter = function( self)
		self:RemoveFromHud()
		SimpleDPSIndicator:SetHidden(true)		
	end,
	
	showPreviousFight = function (self)
		SimpleDPSIndicator:SetHeight(self.config.windowScale * 60)
		SimpleDPSIndicatorDps:ClearAnchors()		
		SimpleDPSIndicatorDps:SetAnchor(BOTTOM, SimpleDPSIndicator, CENTER)		
		SimpleDPSIndicatorLastDps:SetHidden(false)
	end,
	
	hidePreviousFight = function (self)
		SimpleDPSIndicator:SetHeight(self.config.windowScale * 35)
		SimpleDPSIndicatorLastDps:SetHidden(true)
		SimpleDPSIndicatorDps:ClearAnchors()		
		SimpleDPSIndicatorDps:SetAnchor(CENTER, SimpleDPSIndicator, CENTER)
	end,
	
	setWidth = function (self, scaleFactor)
		local scale = scaleFactor or self.config.windowScale
		local i = 1
		
		for s in string.gfind(self.config.damageFormat, " ") do
			i = i + 1
		end
		
		local damage = 67 * i
		local container = 71 + 2 + damage
		local parent = container + 18
		
		damage = scale * damage
		container = scale * container
		parent = scale * parent
		
		SimpleDPSIndicator:SetWidth(parent)
		SimpleDPSIndicatorDps:SetWidth(container)
		SimpleDPSIndicatorLastDps:SetWidth(container)
		SimpleDPSIndicatorDpsLabelValue:SetWidth(damage)
		SimpleDPSIndicatorLastDpsLabelValue:SetWidth(damage)
	end,
	
	setFormatFunction = function (self)
		self.formatFunction = self.damageFormat.FORMAT_DISPLAY_MAP[self.config.damageFormat]
	end,
	
	damageFormat = {
		FORMAT_DISPLAY_MAP = {
			["DPS"] = function(fight) return SimpleDPS.damageFormat:dps(fight) end,
			["Percentage"] = function(fight) return SimpleDPS.damageFormat:percentage(fight) end,
			["DPS (Percentage)"] = function(fight) return SimpleDPS.damageFormat:dpsPercentage(fight) end,
			["Percentage (DPS)"] = function(fight) return SimpleDPS.damageFormat:percentageDps(fight) end,
			["Total"] = function (fight) return SimpleDPS.damageFormat:total(fight) end,
			["Total (DPS)"] = function (fight) return SimpleDPS.damageFormat:totalDps(fight) end,
			["DPS (Total)"] = function (fight) return SimpleDPS.damageFormat:dpsTotal(fight) end,
			["Total (Percentage)"] = function (fight) return SimpleDPS.damageFormat:totalPercentage(fight) end,
			["Percentage (Total)"] = function (fight) return SimpleDPS.damageFormat:percentageTotal(fight) end,
			["Total (DPS) Percentage"] = function (fight) return SimpleDPS.damageFormat:totalDpsPercentage(fight) end,
			["Total (Percentage) DPS"] = function (fight) return SimpleDPS.damageFormat:totalPercentageDps(fight) end,
			["Percentage (DPS) Total"] = function (fight) return SimpleDPS.damageFormat:percentageDpsTotal(fight) end,
			["Percentage (Total) DPS"] = function (fight) return SimpleDPS.damageFormat:percentageTotalDps(fight) end,
			["DPS (Total) Percentage"] = function (fight) return SimpleDPS.damageFormat:dpsTotalPercentage(fight) end,
			["DPS (Percentage) Total"] = function (fight) return SimpleDPS.damageFormat:dpsPercentageTotal(fight) end,
		},
	
	
		DENOMINATOR_LABEL_TABLE = { "", "k", "m", "b" },
		DENOMINATOR_TABLE = { 1, 10^3, 10^6, 10^9 },
		
		dps = function (self, fight)
			return self:unitize(fight.dps)
		end,
		
		percentage = function (self, fight)
			return string.format("%d%%", (fight.damage / math.max(fight.damage + fight.groupDamage, 1)) * 100)
		end,
		
		total = function (self, fight)
			return self:unitize(fight.damage)
		end,
		
		unitize = function (self, raw)
			if not raw then return end
			
			local i = 1
			
			while i < 5 and raw > (self.DENOMINATOR_TABLE[i + 1] or 10^12) do
				i = i + 1
			end

			return string.format("%.2f %s", raw / self.DENOMINATOR_TABLE[i], self.DENOMINATOR_LABEL_TABLE[i]) 
		end,
		
		percentageDps = function (self, fight)
			return string.format("%s (%s)", self:percentage(fight), self:dps(fight))
		end,
		
		dpsPercentage = function (self, fight)
			return string.format("%s (%s)", self:dps(fight), self:percentage(fight))
		end,
		
		totalDps = function (self, fight)
			return string.format("%s (%s)", self:total(fight), self:dps(fight))
		end,
		
		dpsTotal = function (self, fight)
			return string.format("%s (%s)", self:dps(fight), self:total(fight))
		end,
		
		totalPercentage = function (self, fight)
			return string.format("%s (%s)", self:total(fight), self:percentage(fight))
		end,
		
		percentageTotal = function (self, fight)
			return string.format("%s (%s)", self:percentage(fight), self:total(fight))
		end,
		
		totalDpsPercentage = function (self, fight)
			return string.format("%s %s", self:totalDps(fight), self:percentage(fight))
		end,
		
		totalPercentageDps = function (self, fight)
			return string.format("%s %s", self:totalPercentage(fight), self:dps(fight))
		end,
		
		percentageDpsTotal = function (self, fight)
			return string.format("%s %s", self:percentageDps(fight), self:total(fight))
		end,
		
		percentageTotalDps = function (self, fight)
			return string.format("%s %s", self:percentageTotal(fight), self:dps(fight))
		end,
		
		dpsTotalPercentage = function (self, fight)
			return string.format("%s %s", self:dpsTotal(fight), self:percentage(fight))
		end,
		
		dpsPercentageTotal = function (self, fight)
			return string.format("%s %s", self:dpsPercentage(fight), self:total(fight))
		end,
	}
}

_G.SimpleDPS = SimpleDPS

EVENT_MANAGER:RegisterForEvent(SimpleDPS.name, EVENT_ADD_ON_LOADED, function(event, addonName) SimpleDPS:OnAddOnLoaded(event, addonName) end)