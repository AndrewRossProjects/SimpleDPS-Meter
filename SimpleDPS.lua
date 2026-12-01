SimpleDPS = {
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
		local filter = function(_, _, _, _, _, _, _, _, _, targetType, hitValue)
			if targetType == COMBAT_UNIT_TYPE_TARGET_DUMMY or targetType == COMBAT_UNIT_TYPE_NONE then
				return hitValue <= 0
			end

			return true
		end

		local registerCombatCallback = function (result, source, call)
			local id = self.combatEventCallbackId .. '_R' .. result  .. '_S'.. source
			local wrappedCall
			if self.inDebug then
				wrappedCall = function (...)
					if filter(...) then self:registerMessage("Filtering call for %s", id) return end
					self:registerMessage("Calling: %s", id)
					call(self, ...)
				end
			else
				wrappedCall = function (...)
					if filter(...) then return end
					call(self, ...)
				end
			end

			if not EVENT_MANAGER:RegisterForEvent(id, EVENT_COMBAT_EVENT, wrappedCall) then
				self:registerMessage("Callback failed to register: %s", id)
			end
			if not EVENT_MANAGER:AddFilterForEvent(id, EVENT_COMBAT_EVENT, REGISTER_FILTER_SOURCE_COMBAT_UNIT_TYPE, source, REGISTER_FILTER_COMBAT_RESULT, result) then
				self:registerMessage("Filter rejected: %s", id)
			end

			self:registerMessage("Registered callback: %s", id)
		end

		for i, result in ipairs(resultFilters) do
			for source, call in pairs({[COMBAT_UNIT_TYPE_GROUP]=self.OnGroupCombatEvent,[COMBAT_UNIT_TYPE_PLAYER]=self.OnPlayerCombatEvent,[COMBAT_UNIT_TYPE_PLAYER_PET]=self.OnPlayerCombatEvent}) do
				registerCombatCallback(result, source, call)
			end
		end

		SLASH_COMMANDS["/simpledps"] = function() SimpleDPS.ConfigUI:openMenu() end
		SLASH_COMMANDS["/simpledpsdebug"] = function()
			SimpleDPS.config.debug = not SimpleDPS.config.debug
			d("SimpleDPS debug " .. (SimpleDPS.config.debug and "on" or "off") .. " - /reloadui to apply")
		end
		
		if self.inDebug then
			self.fights = {}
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

	OnGroupCombatEvent = function(self, _, _, _, _, _, _, _, _, _, _, hitValue)
		if self.inCombat then
			self.currentFight.groupDamage = self.currentFight.groupDamage + hitValue
		end
	end,

	OnPlayerCombatEvent = function(self, _, _, _, _, _, _, _, _, _, _, hitValue)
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
		self:registerMessage("Fight length %i s. Group DPS: %s", (currentFight.finish - currentFight.start) / 1000, self.damageFormat:unitize(totalDamage / (currentFight.finish - currentFight.start)))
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

EVENT_MANAGER:RegisterForEvent(SimpleDPS.name, EVENT_ADD_ON_LOADED, function(event, addonName) SimpleDPS:OnAddOnLoaded(event, addonName) end)