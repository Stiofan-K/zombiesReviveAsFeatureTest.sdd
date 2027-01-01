function widget:GetInfo()
	return {
		name = "Reinforcement Wave Manager",
		desc = "View reinforcement waves and edit eligible unit compositions",
		author = "Copilot", 
		--TODO rewrite when I understand chili better, this seems incredibly bloated and someone with gui design knowledge would know better how to do it than me asking copilot
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1001,
		handler = true,
		enabled = true,
	}
end

local PREFIX = "reinforcementPlannerWave"
local UPDATE_RATE = 0.5
local GAME_FRAMES_PER_SECOND = 30
local COMPOSITION_BUTTON_SIZE = 68
local UNIT_BUTTON_SIZE = 72
local SIDEBAR_WIDTH = 230
local MAIN_CONTENT_X = 250
local CLASS_GROUP_PAGER_RESERVE = 160
local classGroupings, _, taggedUnitDefNames = VFS.Include("LuaRules/Configs/unit_class_groupings.lua")

local waves = {}
local wavesByTeam = {}
local visibleTeamIDs = {}
local hasEditableWave = false
local selectedWaveIndex = 1
local selectedViewTeamID
local selectedClassGroup = 1
local teamTabPanel
local teamTabButtons = {}
local teamTabSignature
local waveSidebar
local waveSidebarRows = {}
local waveSidebarSignature
local compositionOffset = 0
local unitOffset = 0
local updateTimer = 0
local mainWindow
local waveStatus
local arrivalLabel
local budgetLabel
local compositionHeader
local compositionEmptyLabel
local classGroupPicker
local compositionButtons = {}
local optionButtons = {}
local compositionPageLabel
local optionPageLabel
local compositionPrevious
local compositionNext
local optionPrevious
local optionNext
local lastWindowWidth
local lastWindowHeight
local classGroupPickerItemsSignature
local updatingControls = false

local function RulesParam(teamID, waveID, key)
	return Spring.GetTeamRulesParam(teamID, PREFIX .. "|" .. waveID .. "|" .. key)
end

local function IsRulesParamTrue(teamID, waveID, key)
	local value = RulesParam(teamID, waveID, key)
	return value == true or tonumber(value) == 1
end

local function DeserializeTable(value)
	if type(value) ~= "string" then
		return nil, "expected serialized table"
	end

	local chunk, errorMessage
	if setfenv then
		chunk, errorMessage = loadstring("return " .. value)
		if chunk then
			setfenv(chunk, {})
		end
	else
		chunk, errorMessage = load("return " .. value, "wave rules param", "t", {})
	end
	if not chunk then
		return nil, errorMessage
	end

	local success, result = pcall(chunk)
	if not success then
		return nil, result
	end
	if type(result) ~= "table" then
		return nil, "serialized value is not a table"
	end
	return result
end

local function ReadTableParam(teamID, waveID, key)
	local value = RulesParam(teamID, waveID, key)
	if value == nil then
		return nil
	end
	return DeserializeTable(value)
end

local function GroupMatches(tags, groups)
	if not groups then
		return true
	end
	for _, tag in pairs(tags or {}) do
		for _, group in pairs(groups) do
			if tag == group then
				return true
			end
		end
	end
	return false
end

local function IsUnitAllowed(unitTags, classGroups, sectionGroups, moveGroups)
	if classGroups and not GroupMatches(unitTags.classTags, classGroups) then
		return false
	end
	if sectionGroups and not GroupMatches(unitTags.sectionTags, sectionGroups) then
		return false
	end
	return not moveGroups or unitTags.movementTags[1] == "air" or
		GroupMatches(unitTags.movementTags, moveGroups)
end

local function ReadWave(teamID, waveID, playerTeamID, spectator, gaiaTeamID)
	local dataErrors = {}
	local _, _, _, hasAI = Spring.GetTeamInfo(teamID, false)
	local composition, compositionError = ReadTableParam(teamID, waveID, "unitComposition")
	local classGroups, classGroupsError = ReadTableParam(teamID, waveID, "classGroups")
	local sectionGroups, sectionGroupsError = ReadTableParam(teamID, waveID, "sectionGroups")
	local moveGroups, moveGroupsError = ReadTableParam(teamID, waveID, "moveGroups")
	if compositionError then
		table.insert(dataErrors, "composition: " .. tostring(compositionError))
	end
	if classGroupsError then
		table.insert(dataErrors, "class groups: " .. tostring(classGroupsError))
	end
	if sectionGroupsError then
		table.insert(dataErrors, "section groups: " .. tostring(sectionGroupsError))
	end
	if moveGroupsError then
		table.insert(dataErrors, "movement groups: " .. tostring(moveGroupsError))
	end

	local wave = {
		teamID = teamID,
		waveID = waveID,
		spawnFrame = tonumber(RulesParam(teamID, waveID, "spawnFrame")) or 0,
		arrived = IsRulesParamTrue(teamID, waveID, "blockedSpawn"),
		remainingBudget = tonumber(RulesParam(teamID, waveID, "budget")),
		editable = IsRulesParamTrue(teamID, waveID, "playerEditable"),
		visible = not IsRulesParamTrue(teamID, waveID, "nonVisible"),
		composition = {},
		classGroups = {},
		dataError = #dataErrors > 0 and table.concat(dataErrors, "; ") or nil,
	}
	wave.canEdit = wave.editable and not wave.dataError and
		((spectator and (teamID == gaiaTeamID or hasAI)) or
			(not spectator and teamID == playerTeamID and teamID ~= gaiaTeamID))

	for unitName, unitCount in pairs(composition or {}) do
		if type(unitName) == "string" and tonumber(unitCount) and tonumber(unitCount) > 0 then
			table.insert(wave.composition, { name = unitName, count = tonumber(unitCount) })
		end
	end
	table.sort(wave.composition, function(left, right) return left.name < right.name end)

	if not wave.dataError then
		for groupName, groupUnits in pairs(classGroupings) do
			local group = { name = groupName, units = {} }
			for _, unitName in ipairs(groupUnits) do
				local unitTags = taggedUnitDefNames[unitName]
				if unitTags and IsUnitAllowed(unitTags, classGroups, sectionGroups, moveGroups) then
					table.insert(group.units, unitName)
				end
			end
			if #group.units > 0 then
				table.sort(group.units)
				table.insert(wave.classGroups, group)
			end
		end
		table.sort(wave.classGroups, function(left, right) return left.name < right.name end)
	end
	return wave
end

local function RefreshWaves()
	local _, _, spectator, playerTeamID = Spring.GetPlayerInfo(Spring.GetMyPlayerID(), false)
	local gaiaTeamID = Spring.GetGaiaTeamID()
	local teamIDs = Spring.GetTeamList()
	local hasGaia = false
	for _, teamID in ipairs(teamIDs) do
		if teamID == gaiaTeamID then
			hasGaia = true
			break
		end
	end
	if gaiaTeamID and not hasGaia then
		table.insert(teamIDs, gaiaTeamID)
	end
	table.sort(teamIDs)

	local refreshed = {}
	for _, teamID in ipairs(teamIDs) do
		local waveID = 1
		while RulesParam(teamID, waveID, "spawnFrame") ~= nil do
			local wave = ReadWave(teamID, waveID, playerTeamID, spectator, gaiaTeamID)
			if wave.visible then
				table.insert(refreshed, wave)
			end
			waveID = waveID + 1
		end
	end
	local groupedWaves = {}
	local refreshedTeamIDs = {}
	hasEditableWave = false
	for _, wave in ipairs(refreshed) do
		if not groupedWaves[wave.teamID] then
			groupedWaves[wave.teamID] = {}
			table.insert(refreshedTeamIDs, wave.teamID)
		end
		table.insert(groupedWaves[wave.teamID], wave)
		if wave.canEdit then
			hasEditableWave = true
		end
	end
	table.sort(refreshedTeamIDs)
	wavesByTeam = groupedWaves
	visibleTeamIDs = refreshedTeamIDs

	local selectedTeamAvailable = false
	for _, teamID in ipairs(visibleTeamIDs) do
		if teamID == selectedViewTeamID then
			selectedTeamAvailable = true
			break
		end
	end
	if not selectedTeamAvailable then
		selectedViewTeamID = nil
		for _, teamID in ipairs(visibleTeamIDs) do
			if teamID == playerTeamID then
				selectedViewTeamID = teamID
				break
			end
		end
		if not selectedViewTeamID then
			selectedViewTeamID = visibleTeamIDs[1]
		end
	end
	waves = selectedViewTeamID and wavesByTeam[selectedViewTeamID] or {}
	selectedWaveIndex = math.min(selectedWaveIndex, math.max(1, #waves))
	local selectedWave = waves[selectedWaveIndex]
	if selectedWave then
		selectedClassGroup = math.min(selectedClassGroup, math.max(1, #selectedWave.classGroups))
	end
end

local function SendCompositionChange(wave, unitDefName, amount)
	if wave and wave.canEdit then
		Spring.SendLuaRulesMsg(PREFIX .. "|" .. wave.teamID .. "|" ..
			wave.waveID .. "|" .. "unitComposition".."|" .. unitDefName .. "|" .. amount)
	end
end

local function GetClickAmount()
	local _, ctrl, _, shift = Spring.GetModKeyState()
	if ctrl and shift then
		return 20
	elseif shift then
		return 10
	elseif ctrl then
		return 5
	end
	return 1
end

local function CreateUnitButton(parent, x, y, item, wave, isComposition)
	local unitDef = item and UnitDefNames[item.name]
	local label = WG.Chili.Label:New{
		x = 2,
		right = 2,
		y = isComposition and UNIT_BUTTON_SIZE - 21 or UNIT_BUTTON_SIZE - 32,
		height = 12,
		align = "center",
		autosize = false,
		objectOverrideFont = WG.GetFont(10),
		caption = item and (isComposition and ("x" .. item.count) or
			string.sub(unitDef and (unitDef.humanName or item.name) or item.name, 1, 11)) or "",
	}
	local children = { label }
	local image
	local costIcon
	local costLabel
	if unitDef then
		local imageSize = isComposition and 42 or 36
		image = WG.Chili.Image:New{
			x = (UNIT_BUTTON_SIZE - imageSize) / 2,
			y = 3,
			width = imageSize,
			height = imageSize,
			file = "#" .. unitDef.id,
			file2 = WG.GetBuildIconFrame(UnitDefs[unitDef.id]),
			keepAspect = false,
		}
		table.insert(children, 1, image)
		if not isComposition then
			costIcon = WG.Chili.Image:New{
				x = 10,
				y = UNIT_BUTTON_SIZE - 17,
				width = 12,
				height = 12,
				file = "LuaUI/Images/metalplus.png",
			}
			costLabel = WG.Chili.Label:New{
				x = 24,
				right = 2,
				y = UNIT_BUTTON_SIZE - 18,
				height = 14,
				align = "left",
				autosize = false,
				objectOverrideFont = WG.GetFont(10),
				caption = tostring(math.floor(unitDef.metalCost or unitDef.cost or 0)),
			}
			table.insert(children, costIcon)
			table.insert(children, costLabel)
		end
	end

	local button = WG.Chili.Button:New{
		x = x,
		y = y,
		width = UNIT_BUTTON_SIZE,
		height = UNIT_BUTTON_SIZE,
		padding = {2, 2, 2, 2},
		noFont = true,
		caption = "",
		enabled = wave and wave.canEdit or false,
		tooltip = unitDef and ((unitDef.humanName or item.name) ..
			" - " .. tostring(math.floor(unitDef.metalCost or unitDef.cost or 0)) .. " metal" ..
			"\nClick: 1  Ctrl: 5  Shift: 10  Ctrl+Shift: 20") or "",
		children = children,
		parent = parent,
		OnClick = { function()
			if item and wave then
				local amount = GetClickAmount()
				SendCompositionChange(wave, item.name, isComposition and -amount or amount)
			end
		end },
	}
	if not unitDef then
		button:Hide()
	end
	return {
		button = button,
		image = image,
		label = label,
		costLabel = costLabel,
		unitName = item and item.name,
	}
end

local function CreateTextButton(parent, caption, y, right)
	return WG.Chili.Button:New{
		right = right,
		y = y,
		width = 28,
		height = 22,
		caption = caption,
		parent = parent,
	}
end

local function CurrentWave()
	return waves[selectedWaveIndex]
end

local function CurrentClassGroup()
	local wave = CurrentWave()
	return wave and wave.classGroups[selectedClassGroup]
end

local function GetPageSize(windowWidth, windowHeight, buttonSize)
	local columns = math.max(1, math.min(10, math.floor((windowWidth - 34) / buttonSize)))
	local rows = math.max(1, math.min(5, math.floor((windowHeight - 250) / (buttonSize + 8))))
	return columns, rows, columns * rows
end

local function GetMainContentWidth()
	return math.max(1, mainWindow.width - MAIN_CONTENT_X - 20)
end

local function GetWaveCompositionSummary(wave)
	local entries = {}
	for _, unit in ipairs(wave.composition) do
		local unitDef = UnitDefNames[unit.name]
		local name = unitDef and (unitDef.humanName or unit.name) or unit.name
		table.insert(entries, name .. " x" .. unit.count)
	end
	local summary = table.concat(entries, ", ")
	if summary == "" then
		return "Composition: empty"
	end
	if #summary > 58 then
		summary = string.sub(summary, 1, 55) .. "..."
	end
	return summary
end

local UpdateChiliControls

local function RebuildTeamTabs()
	local parts = {}
	for _, teamID in ipairs(visibleTeamIDs) do
		table.insert(parts, tostring(teamID))
	end
	local signature = table.concat(parts, "|")
	if signature ~= teamTabSignature then
		teamTabSignature = signature
		teamTabPanel:ClearChildren()
		teamTabButtons = {}
		for index, teamID in ipairs(visibleTeamIDs) do
			local tabTeamID = teamID
			local caption = teamID == Spring.GetGaiaTeamID() and "Gaia" or ("Team " .. teamID)
			local button = WG.Chili.Button:New{
				x = (index - 1) * 78,
				y = 0,
				width = 76,
				height = 22,
				caption = caption,
				parent = teamTabPanel,
				OnClick = { function()
					if selectedViewTeamID ~= tabTeamID then
						selectedViewTeamID = tabTeamID
						waves = wavesByTeam[tabTeamID] or {}
						selectedWaveIndex = 1
						selectedClassGroup = 1
						compositionOffset = 0
						unitOffset = 0
						UpdateChiliControls(true)
					end
				end },
			}
			teamTabButtons[teamID] = button
		end
		teamTabPanel:Invalidate()
		teamTabPanel:UpdateLayout()
	end
	if #visibleTeamIDs > 1 then
		teamTabPanel:Show()
	else
		teamTabPanel:Hide()
	end
	for teamID, button in pairs(teamTabButtons) do
		button.backgroundColor = teamID == selectedViewTeamID and
			{0.20, 0.34, 0.42, 0.98} or {0.12, 0.15, 0.18, 0.95}
		button:Invalidate()
	end
end

local function RebuildWaveSidebar()
	waveSidebar:ClearChildren()
	waveSidebarRows = {}
	local y = 0
	for index, wave in ipairs(waves) do
		local rowIndex = index
		local title = WG.Chili.Label:New{
			x = 5,
			right = 5,
			y = 3,
			height = 18,
			autosize = false,
			objectOverrideFont = WG.GetFont(12),
		}
		local budget = WG.Chili.Label:New{
			x = 5,
			right = 5,
			y = 23,
			height = 16,
			autosize = false,
			objectOverrideFont = WG.GetFont(10),
		}
		local composition = WG.Chili.Label:New{
			x = 5,
			right = 5,
			y = 42,
			height = 36,
			autosize = false,
			objectOverrideFont = WG.GetFont(10),
		}
		local row = {
			title = title,
			budget = budget,
			composition = composition,
		}
		row.button = WG.Chili.Button:New{
			x = 0,
			y = y,
			right = 0,
			height = 84,
			padding = {4, 3, 4, 3},
			caption = "",
			noFont = true,
			parent = waveSidebar,
			OnClick = { function()
				selectedWaveIndex = rowIndex
				selectedClassGroup = 1
				compositionOffset = 0
				unitOffset = 0
				UpdateChiliControls(true)
			end },
			children = { title, budget, composition },
		}
		waveSidebarRows[index] = row
		y = y + 88
	end
	if #waves == 0 then
		WG.Chili.Label:New{
			x = 6,
			y = 6,
			right = 6,
			height = 24,
			caption = "No visible waves",
			objectOverrideFont = WG.GetFont(),
			parent = waveSidebar,
		}
	end
	waveSidebar:Invalidate()
	waveSidebar:UpdateLayout()
end

local function UpdatePictureButton(slot, item, wave, isComposition)
	local button = slot.button
	if not item then
		button:Hide()
		return slot
	end
	local unitDef = UnitDefNames[item.name]
	if not unitDef then
		button:Hide()
		return slot
	end

	if slot.unitName ~= item.name then
		local x, y = button.x, button.y
		button:Dispose()
		slot = CreateUnitButton(mainWindow, x, y, item, wave, isComposition)
	end
	slot.button:Show()
	slot.button.enabled = wave.canEdit
	slot.button.tooltip = (unitDef.humanName or item.name) ..
		" - " .. tostring(math.floor(unitDef.metalCost or unitDef.cost or 0)) .. " metal" ..
		"\nClick: 1  Ctrl: 5  Shift: 10  Ctrl+Shift: 20"
	slot.button.OnClick = { function()
	local amount = GetClickAmount()
	SendCompositionChange(wave, item.name, isComposition and -amount or amount)
	end }
	slot.label:SetCaption(isComposition and ("x" .. item.count) or
		string.sub(unitDef.humanName or item.name, 1, 11))
	if slot.costLabel then
		slot.costLabel:SetCaption(tostring(math.floor(unitDef.metalCost or unitDef.cost or 0)))
	end
	slot.button:Invalidate()
	return slot
end

UpdateChiliControls = function(forcePickerSelection)
	if not mainWindow or not teamTabPanel or not waveSidebar or not waveStatus or not arrivalLabel or
		not budgetLabel or not compositionHeader or not classGroupPicker then
		return
	end
	selectedWaveIndex = math.min(selectedWaveIndex, math.max(1, #waves))
	local wave = CurrentWave()
	RebuildTeamTabs()
	local sidebarParts = {}
	for _, sidebarWave in ipairs(waves) do
		table.insert(sidebarParts, sidebarWave.teamID .. ":" .. sidebarWave.waveID)
	end
	local sidebarSignature = table.concat(sidebarParts, "|")
	if sidebarSignature ~= waveSidebarSignature then
		waveSidebarSignature = sidebarSignature
		RebuildWaveSidebar()
	end
	for index, sidebarWave in ipairs(waves) do
		local row = waveSidebarRows[index]
		row.title:SetCaption("Wave " .. sidebarWave.waveID)
		row.budget:SetCaption(sidebarWave.remainingBudget ~= nil and
			("Remaining budget: " .. string.format("%d", math.floor(sidebarWave.remainingBudget))) or
			"Remaining budget: n/a")
		row.composition:SetCaption(GetWaveCompositionSummary(sidebarWave))
		row.button.backgroundColor = index == selectedWaveIndex and
			{0.20, 0.34, 0.42, 0.98} or {0.12, 0.15, 0.18, 0.95}
		row.button:Invalidate()
	end

	local groupItems = {}
	if wave then
		for _, group in ipairs(wave.classGroups) do
			table.insert(groupItems, group.name)
		end
	end
	local classGroupSignature = (wave and (wave.teamID .. ":" .. wave.waveID .. ":") or "") ..
		table.concat(groupItems, "\1")
	if classGroupSignature ~= classGroupPickerItemsSignature then
		classGroupPicker.items = #groupItems > 0 and groupItems or { "No eligible groups" }
		classGroupPickerItemsSignature = classGroupSignature
		forcePickerSelection = true
	end
	if #groupItems > 0 then
		selectedClassGroup = math.max(1, math.min(selectedClassGroup, #groupItems))
	else
		selectedClassGroup = 1
	end
	if forcePickerSelection then
		updatingControls = true
		classGroupPicker:Select(selectedClassGroup)
		updatingControls = false
	end

	if wave then
		local status = wave.canEdit and "Editable" or (wave.editable and "Read only" or "Locked")
		if wave.dataError then
			status = "Wave data error: " .. wave.dataError
		end
		compositionHeader:SetCaption(wave.canEdit and
			"Wave composition, click to refund" or "Wave composition")
		waveStatus:SetCaption(status)
		budgetLabel:SetCaption(wave.remainingBudget and
			("Remaining budget: " .. string.format("%d", math.floor(wave.remainingBudget))) or
			"Remaining budget: unavailable")
		if wave.arrived then
			arrivalLabel:SetCaption("Arrival: spawned")
		else
			local framesRemaining = wave.spawnFrame - Spring.GetGameFrame()
			if framesRemaining > 0 then
				local secondsRemaining = math.ceil(framesRemaining / GAME_FRAMES_PER_SECOND)
				arrivalLabel:SetCaption("Arrival in " .. string.format("%02d:%02d",
					math.floor(secondsRemaining / 60), secondsRemaining % 60))
			else
				arrivalLabel:SetCaption("Arrival: due")
			end
		end
	else
		compositionHeader:SetCaption("Wave composition")
		waveStatus:SetCaption("No visible waves")
		budgetLabel:SetCaption("")
		arrivalLabel:SetCaption("")
	end

	local mainWidth = GetMainContentWidth()
	local height = mainWindow.height
	local pickerWidth = math.max(110,
		math.min(240, mainWindow.width - (MAIN_CONTENT_X + 104) - CLASS_GROUP_PAGER_RESERVE))
	if classGroupPicker.width ~= pickerWidth then
		classGroupPicker.width = pickerWidth
		classGroupPicker:Invalidate()
	end
	local compositionColumns, _, compositionPageSize = GetPageSize(mainWidth, 300, COMPOSITION_BUTTON_SIZE)
	local _, _, optionPageSize = GetPageSize(mainWidth, height, UNIT_BUTTON_SIZE)
	compositionPageSize = compositionColumns
	compositionOffset = math.floor(compositionOffset / compositionPageSize) * compositionPageSize
	local composition = wave and wave.composition or {}
	if #composition == 0 then
		compositionEmptyLabel:Show()
	else
		compositionEmptyLabel:Hide()
	end
	local compositionPages = math.max(1, math.ceil(#composition / compositionPageSize))
	local compositionPage = math.floor(compositionOffset / compositionPageSize) + 1
	compositionPageLabel:SetCaption(compositionPage .. " / " .. compositionPages)
	compositionPrevious.enabled = compositionPage > 1
	compositionNext.enabled = compositionPage < compositionPages
	compositionPrevious:Invalidate()
	compositionNext:Invalidate()

	for slotIndex, slot in ipairs(compositionButtons) do
		local position = compositionOffset + slotIndex
		local item = wave and composition[position]
		slot.button.x = MAIN_CONTENT_X + 12 + (slotIndex - 1) * COMPOSITION_BUTTON_SIZE
		compositionButtons[slotIndex] = UpdatePictureButton(
			slot, position <= compositionOffset + compositionPageSize and item or nil, wave, true
		)
	end

	local classGroup = CurrentClassGroup()
	local options = classGroup and classGroup.units or {}
	local optionColumns = select(1, GetPageSize(mainWidth, height, UNIT_BUTTON_SIZE))
	local optionPages = math.max(1, math.ceil(#options / optionPageSize))
	unitOffset = math.min(unitOffset, (optionPages - 1) * optionPageSize)
	unitOffset = math.floor(unitOffset / optionPageSize) * optionPageSize
	local optionPage = math.floor(unitOffset / optionPageSize) + 1
	optionPageLabel:SetCaption(optionPage .. " / " .. optionPages)
	optionPrevious.enabled = optionPage > 1
	optionNext.enabled = optionPage < optionPages
	optionPrevious:Invalidate()
	optionNext:Invalidate()

	for slotIndex, slot in ipairs(optionButtons) do
		local position = unitOffset + slotIndex
		local unitName = position <= unitOffset + optionPageSize and options[position]
		local item = unitName and { name = unitName } or nil
		local column = (slotIndex - 1) % optionColumns
		local row = math.floor((slotIndex - 1) / optionColumns)
		slot.button.x = MAIN_CONTENT_X + 12 + column * UNIT_BUTTON_SIZE
		slot.button.y = 236 + row * (UNIT_BUTTON_SIZE + 8)
		optionButtons[slotIndex] = UpdatePictureButton(slot, item, wave, false)
	end

	lastWindowWidth = mainWindow.width
	lastWindowHeight = height
end

local function CreateWindow()
	updatingControls = true
	mainWindow = WG.Chili.Window:New{
		classname = "main_window_small_tall",
		name = "ReinforcementWaveManagerWindow",
		x = 50,
		y = 150,
		width = 780,
		height = 650,
		minWidth = 620,
		minHeight = 450,
		padding = {16, 8, 16, 8},
		dockable = true,
		dockableSavePositionOnly = true,
		draggable = true,
		resizable = true,
		tweakResizable = true,
		parent = WG.Chili.Screen0,
	}

	WG.Chili.Label:New{
		x = 0,
		right = 0,
		y = 0,
		height = 35,
		caption = "Reinforcement Waves",
		valign = "center",
		align = "center",
		autosize = false,
		objectOverrideFont = WG.GetFont(16),
		parent = mainWindow,
	}
	teamTabPanel = WG.Chili.ScrollPanel:New{
		x = 8,
		y = 40,
		width = SIDEBAR_WIDTH,
		height = 36,
		horizontalScrollbar = true,
		verticalScrollbar = false,
		parent = mainWindow,
	}
	waveSidebar = WG.Chili.ScrollPanel:New{
		x = 8,
		y = 82,
		width = SIDEBAR_WIDTH,
		bottom = 8,
		horizontalScrollbar = false,
		parent = mainWindow,
	}
	waveStatus = WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 12,
		right = 10,
		y = 40,
		height = 22,
		align = "left",
		autosize = false,
		objectOverrideFont = WG.GetFont(),
		parent = mainWindow,
	}

	compositionHeader = WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 12,
		y = 92,
		width = 240,
		height = 22,
		caption = "Wave composition",
		objectOverrideFont = WG.GetFont(14),
		parent = mainWindow,
	}
	compositionPrevious = CreateTextButton(mainWindow, "<", 92, 70)
	compositionPageLabel = WG.Chili.Label:New{
		right = 40,
		y = 92,
		width = 28,
		height = 22,
		align = "center",
		autosize = false,
		parent = mainWindow,
	}
	compositionNext = CreateTextButton(mainWindow, ">", 92, 10)

	local initialWave = CurrentWave()
	local initialComposition = initialWave and initialWave.composition or {}
	for index = 1, 10 do
		compositionButtons[index] = CreateUnitButton(
			mainWindow, MAIN_CONTENT_X + 12 + (index - 1) * COMPOSITION_BUTTON_SIZE, 118,
			initialComposition[index], initialWave, true
		)
	end
	compositionEmptyLabel = WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 12,
		y = 142,
		width = 220,
		height = 20,
		caption = "No units in this wave",
		objectOverrideFont = WG.GetFont(),
		parent = mainWindow,
	}

	WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 12,
		y = 194,
		width = 92,
		height = 22,
		caption = "Add units",
		objectOverrideFont = WG.GetFont(14),
		parent = mainWindow,
	}
	classGroupPicker = WG.Chili.ComboBox:New{
		x = MAIN_CONTENT_X + 104,
		y = 194,
		width = math.max(110, math.min(240,
			mainWindow.width - (MAIN_CONTENT_X + 104) - CLASS_GROUP_PAGER_RESERVE)),
		height = 22,
		items = {"No eligible groups"},
		objectOverrideFont = WG.GetFont(),
		parent = mainWindow,
		OnSelect = { function(_, index)
			if updatingControls then
				return
			end
			local wave = CurrentWave()
			if not wave or not wave.classGroups[index] then
				return
			end
			selectedClassGroup = index
			unitOffset = 0
			UpdateChiliControls(true)
		end },
	}
	optionPrevious = CreateTextButton(mainWindow, "<", 194, 70)
	optionPageLabel = WG.Chili.Label:New{
		right = 40,
		y = 194,
		width = 28,
		height = 22,
		align = "center",
		autosize = false,
		parent = mainWindow,
	}
	optionNext = CreateTextButton(mainWindow, ">", 194, 10)

	local initialClassGroup = CurrentClassGroup()
	local initialOptions = initialClassGroup and initialClassGroup.units or {}
	for index = 1, 50 do
		local column = (index - 1) % 10
		local row = math.floor((index - 1) / 10)
		local unitName = initialOptions[index]
		local item = unitName and { name = unitName } or nil
		optionButtons[index] = CreateUnitButton(
			mainWindow, MAIN_CONTENT_X + 12 + column * UNIT_BUTTON_SIZE, 236 + row * (UNIT_BUTTON_SIZE + 8),
			item, initialWave, false
		)
	end
	compositionPrevious.OnClick = { function()
		compositionOffset = math.max(0, compositionOffset -
			GetPageSize(GetMainContentWidth(), 300, COMPOSITION_BUTTON_SIZE))
		UpdateChiliControls()
	end }
	compositionNext.OnClick = { function()
		local pageSize = select(1, GetPageSize(GetMainContentWidth(), 300, COMPOSITION_BUTTON_SIZE))
		compositionOffset = compositionOffset + pageSize
		UpdateChiliControls()
	end }
	optionPrevious.OnClick = { function()
		local _, _, pageSize = GetPageSize(GetMainContentWidth(), mainWindow.height, UNIT_BUTTON_SIZE)
		unitOffset = math.max(0, unitOffset - pageSize)
		UpdateChiliControls()
	end }
	optionNext.OnClick = { function()
		local _, _, pageSize = GetPageSize(GetMainContentWidth(), mainWindow.height, UNIT_BUTTON_SIZE)
		unitOffset = unitOffset + pageSize
		UpdateChiliControls()
	end }
	WG.Chili.Button:New{
		right = 10,
		y = 5,
		width = 24,
		height = 24,
		caption = "x",
		tooltip = "Hide wave manager",
		parent = mainWindow,
		OnClick = { function()
			mainWindow:Hide()
		end },
	}
	arrivalLabel = WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 190,
		right = 50,
		y = 66,
		height = 18,
		width = 100,
		align = "left",
		autosize = false,
		objectOverrideFont = WG.GetFont(),
		parent = mainWindow,
	}
	budgetLabel = WG.Chili.Label:New{
		x = MAIN_CONTENT_X + 12,
		width = 250,
		y = 66,
		height = 18,
		align = "left",
		autosize = false,
		objectOverrideFont = WG.GetFont(),
		parent = mainWindow,
	}
	updatingControls = false
end

local function ToggleWindow()
	if not mainWindow or not hasEditableWave then
		return
	end
	if mainWindow.visible then
		mainWindow:Hide()
	else
		mainWindow:Show()
		mainWindow:BringToFront()
	end
end

local function SetupTopbarButton()
	if not WG.GlobalCommandBar then
		Spring.Echo("Reinforcement Wave Manager: global command bar is unavailable")
		return false
	end
	if WG.reinforcement_wave_manager_button then
		WG.reinforcement_wave_manager_button.OnClick = {ToggleWindow}
		WG.reinforcement_wave_manager_button.tooltip = "Reinforcement waves"
		WG.reinforcement_wave_manager_button:Invalidate()
	else
		WG.reinforcement_wave_manager_button = WG.GlobalCommandBar.AddCommand(
			"LuaUI/Images/metalplus.png", "", ToggleWindow
		)
		WG.reinforcement_wave_manager_button.tooltip = "Reinforcement waves"
		WG.reinforcement_wave_manager_button:Invalidate()
	end
	WG.reinforcement_wave_manager_button:Hide()
	return true
end

local function UpdateAvailability(wasAvailable)
	if hasEditableWave then
		if WG.reinforcement_wave_manager_button then
			WG.reinforcement_wave_manager_button:Show()
		end
		if not wasAvailable then
			mainWindow:Show()
			mainWindow:BringToFront()
		end
	else
		if WG.reinforcement_wave_manager_button then
			WG.reinforcement_wave_manager_button:Hide()
		end
		mainWindow:Hide()
	end
end

function widget:Initialize()
	if not WG.Chili then
		Spring.Echo("Reinforcement Wave Manager requires Chili")
		return
	end
	RefreshWaves()
	CreateWindow()
	UpdateChiliControls()
	SetupTopbarButton()
	UpdateAvailability(false)
end

function widget:Update(deltaTime)
	if not mainWindow then
		return
	end
	updateTimer = updateTimer + deltaTime
	if updateTimer >= UPDATE_RATE then
		updateTimer = 0
		local wasAvailable = hasEditableWave
		RefreshWaves()
		UpdateChiliControls()
		if not WG.reinforcement_wave_manager_button and WG.GlobalCommandBar then
			SetupTopbarButton()
		end
		UpdateAvailability(wasAvailable)
	end
	if mainWindow.width ~= lastWindowWidth or mainWindow.height ~= lastWindowHeight then
		UpdateChiliControls()
	end
end

function widget:Shutdown()
	if mainWindow then
		mainWindow:Dispose()
		mainWindow = nil
	end
	if WG.reinforcement_wave_manager_button then
		WG.reinforcement_wave_manager_button:Hide()
	end
end
