--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
if not gadgetHandler:IsSyncedCode() then
	return
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------


function gadget:GetInfo()
	return {
		name      = "Reinforcement Planner2",
		desc      = "Implements reinforcement data for reinforcement planner gui",
		author    = "Stiofan",
		date      = "2026",
		license   = "GNU GPL, v2 or later",
		layer     = 0,
		enabled   = true,
	}
end

local GaiaTeamID = Spring.GetGaiaTeamID()
local allyTeams = Spring.GetAllyTeamList()
local mapSizeX, mapSizeZ = Game.mapSizeX, Game.mapSizeZ
local classGroupings, sectionGroupings, defaultTaggedUnitDefNames , taggedUnitDefIDs = VFS.Include("LuaRules/Configs/unit_class_groupings.lua")


local allTeamWaves = {} -- waves are stored per team for easier modification etc.

local initWavesWaitingOnStartPos = {} -- contains teamID and waveID to be assigned

local DEFAULT_MOBILE_CLASSES = {"assault","raider","skirm","riot","artillery","striderDemi","striderMedium","striderHeavy","antiHeavy","antiAir","aerialAA","bomberLight","bomberHeavy","scout","constructor","bomb","gunship","support","transport"}

local standardWaveKeys = {
	"spawnFrame",
	"x",
	"z",
	"unitComposition",
	"classGroups",
	"sectionGroups",
	"moveGroups",
	"budget",
	"blockedSpawn",
	"playerEditable",
	"spectatorEditable",
	"nonVisible"
}
local REINFORCE_API_PREFIX = "reinforcementPlannerWave"

local function ReadWaveLuaRulesParams(teamID,waveID)
	for index, value in ipairs(standardWaveKeys) do
		local thisValue = Spring.GetTeamRulesParam(teamID, REINFORCE_API_PREFIX .. "|" .. waveID .. "|" .. value)
		Spring.Echo(value)
		Spring.Echo(thisValue)
	end
end

local function UpdateWaveLuaRulesParams(wave)
	local wave = table.copy(wave)
	local teamID = wave.teamID
	local waveID = wave.waveID
	wave.teamID = nil
	wave.waveID = nil

	for index, waveKey in ipairs(standardWaveKeys) do
		local waveParamValue = wave[waveKey]
		if type(waveParamValue) == "table" then
			waveParamValue = table.toString(waveParamValue)
		end
		Spring.SetTeamRulesParam(teamID, REINFORCE_API_PREFIX .. "|" .. waveID .. "|" .. waveKey, waveParamValue)
	end
end

-- for Luarules handling, other gadgets can just modify the table directly and update the luaparams
local function ModifyUnitsInWave(teamID,waveID,unitDefName,unitCount)
	local teamWaves = allTeamWaves[teamID]
	local waveToModify = teamWaves and teamWaves[waveID]
	if not waveToModify then
		return
	end
	if not waveToModify.playerEditable and not waveToModify.spectatorEditable then
		Spring.Echo("wave not modifyable")-- premissions are handled before
		return 
	end
	waveToModify.unitComposition = waveToModify.unitComposition or {}
	local permittedUnits = GG.UnitSpawner.GetUnitDefListByClassGroupGroupSectionAndMoveType(waveToModify.classGroups,waveToModify.sectionGroups,waveToModify.moveGroups)
	if not permittedUnits or not table.contains(permittedUnits,unitDefName) then
		Spring.Echo("Unit not in List, queued something listed") -- a good gui avoids this possibility, but a selfmade widget could try
		Spring.Utilities.TableEcho(permittedUnits)
		return
	end

	unitCount = math.floor(unitCount)
	
	local unitCost = UnitDefNames[unitDefName].metalCost or 200
	local availableBudget = waveToModify.budget
	if unitCount > 0 then
		local costOfUnits = unitCount * unitCost
		while costOfUnits >= availableBudget do
			unitCount = unitCount - 1
			costOfUnits = unitCount * unitCost
		end
		if unitCount <= 0 then
			Spring.Echo("Reinforce too expensive to add.")
			return
		end

		if waveToModify.unitComposition[unitDefName] then
			waveToModify.unitComposition[unitDefName] = waveToModify.unitComposition[unitDefName] + unitCount
		else
			waveToModify.unitComposition[unitDefName] = unitCount
		end
		waveToModify.budget = availableBudget - costOfUnits
	elseif unitCount < 0 then
		if not waveToModify.unitComposition[unitDefName] then
			Spring.Echo("attempting to remove unqueued unit")
			return
		end
		local unitCountToRemove = unitCount * -1
		local currentWaveCount = waveToModify.unitComposition[unitDefName]
		if currentWaveCount < unitCountToRemove then
			waveToModify.unitComposition[unitDefName] = 0
			waveToModify.budget = availableBudget + currentWaveCount * unitCost
		else
			waveToModify.unitComposition[unitDefName] = currentWaveCount - unitCountToRemove
			waveToModify.budget = availableBudget + unitCountToRemove * unitCost
		end
	else
		-- 0
		Spring.Echo("adding 0 units does nothings")
		return
	end

	allTeamWaves[teamID][waveID] = waveToModify
	UpdateWaveLuaRulesParams(waveToModify)
end

local function AddWave(params)
	local teamID = params.teamID or GaiaTeamID

	if not allTeamWaves[teamID] then
		allTeamWaves[teamID] = {}
	end
	local waveID = #allTeamWaves[teamID] or 0
	waveID = waveID + 1 --offset 

	-- default waves spawn on the team spawnpos
	if teamID ~= GaiaTeamID and not params.x and not params.z then
		local frame = Spring.GetGameFrame()
		if  frame <= 0 then	
			-- we are pregame so there is no startpos yet
			table.insert(initWavesWaitingOnStartPos, {teamID = teamID, waveID = waveID})
		else
			local spawnX,spawnY,spawnZ = Spring.GetTeamStartPosition(teamID)
			params.x = spawnX or nil
			params.z = spawnZ or nil
		end
	end

	table.insert(allTeamWaves[teamID],
		{
			--TODO add editable by who tag?
			teamID = teamID,
			waveID = waveID,
			spawnFrame = params.spawnFrame or 1,
			x = params.x or mapSizeX/2,
			z = params.z or mapSizeZ/2,
			unitComposition = params.unitComposition or nil,
			classGroups = params.classGroups or DEFAULT_MOBILE_CLASSES,
			sectionGroups = params.sectionGroups or {"baseGame","extraUnits"},
			moveGroups = params.moveGroups or nil,
			budget = params.waveBudget or params.budget or 0,
			blockedSpawn = params.blockedSpawn or nil,
			nonVisible = params.nonVisible or nil,
			playerEditable = params.playerEditable or true,
			spectatorEditable = params.spectatorEditable or nil,
			preSpawnCallback = params.preSpawnCallback or nil,
			postSpawnCallback = params.postSpawnCallback or nil,
		}
	)

	UpdateWaveLuaRulesParams(allTeamWaves[teamID][waveID])
	return allTeamWaves[teamID][waveID]
end

-- nil x and z defaults to start position, but for waves created early there is none yet
local function SetStartPosForInitWaves()
	for index, value in ipairs(initWavesWaitingOnStartPos) do
		local teamID = value.teamID
		local waveID = value.waveID
		local spawnX,spawnY,spawnZ = Spring.GetTeamStartPosition(teamID)
		--TODO not placing leads to center ish spawn. Should be fixed if moss orbit pr is merged?
		--Spring.Echo("wave")
		--Spring.Echo(teamID)
		--Spring.Echo(waveID)
		--Spring.Echo(spawnX)
		--Spring.Echo(spawnZ)

		allTeamWaves[teamID][waveID].x = spawnX
		allTeamWaves[teamID][waveID].z = spawnZ

		UpdateWaveLuaRulesParams(allTeamWaves[teamID][waveID])
	end
end

local function GetTeamSpawnBlocked(teamID)
	--TODO GG functions to setup and remove blocking a spawn
	return false
end

local function HandleWaveSpawn(wave)
	--More stuff if need be
	--ReadWaveLuaRulesParams(wave.teamID,wave.waveID)
	if wave.preSpawnCallback and type(wave.preSpawnCallback) == "function" then
		wave.preSpawnCallback(wave) -- contains all info though needs to be unpacked, check Add Wave to see all params
	end
	wave.blockedSpawn = true
	wave.playerEditable = false
	local waveUnits = nil
	if wave.unitComposition then
		waveUnits = GG.UnitSpawner.CompositionSpawner(wave.unitComposition,wave.x,wave.z,wave.teamID)
	end
	-- excess budget of editable waves are passed to a later wave if available, else put into storage.
	-- maybe dropping a metal reclaim cache is more fitting?
	local thisTeamID, thisWaveID, thisSpawnFrame, thisBudget = wave.teamID, wave.waveID, wave.spawnFrame, wave.budget

	local soonestEditableNextWave = nil
	for index, teamWave in ipairs(allTeamWaves[thisTeamID]) do
		if teamWave.spawnFrame > thisSpawnFrame and teamWave.playerEditable and
			(not soonestEditableNextWave or soonestEditableNextWave.spawnFrame > teamWave.spawnFrame) then
			soonestEditableNextWave = teamWave
		end
	end
	--Spring.Utilities.TableEcho(soonestEditableNextWave)
	if soonestEditableNextWave then
		soonestEditableNextWave.budget = soonestEditableNextWave.budget + thisBudget
		UpdateWaveLuaRulesParams(soonestEditableNextWave)
	else
		-- If there is no wave to excess too, it is put into local storage
		local currentMetal, storage = Spring.GetTeamResources(thisTeamID,"metal")
		currentMetal = currentMetal + thisBudget
		Spring.SetTeamResource(thisTeamID,"m",currentMetal)
	end
	wave.budget = 0
	UpdateWaveLuaRulesParams(wave)
	if wave.postSpawnCallback and type(wave.postSpawnCallback) == "function" then
	 	wave.postSpawnCallback(wave,waveUnits)
	end
end

local function CheckTeamsForWaveSpawn(frame)
	for teamID, wavesOfTeam in pairs(allTeamWaves) do
		if not GetTeamSpawnBlocked(teamID) then
			for index, wave in ipairs(wavesOfTeam) do
				if not wave.blockedSpawn and frame >= wave.spawnFrame then
					HandleWaveSpawn(wave)
				end
			end
		end
	end
end

local function SetWave(teamID,waveID,wave)
	allTeamWaves[teamID][waveID] = wave
	UpdateWaveLuaRulesParams(allTeamWaves[teamID][waveID])
end

local function GetWave(teamID,waveID)
	return allTeamWaves[teamID][waveID]
end

local function GetWaves()
	return allTeamWaves
end



--TODO remove test funs?
local function InitTestFuncs()
	for index, allyTeamID in ipairs(Spring.GetAllyTeamList()) do
	local teamlist = Spring.GetTeamList(allyTeamID)
		for index, value in ipairs(teamlist) do
			AddWave({
				teamID = value,
				spawnFrame = 200,
				unitComposition = {vehassault = 3, cloakskirm = 3},
				budget = 1000,
			})
			AddWave({
				teamID = value,
				spawnFrame = 1000,
				unitComposition = {striderdante = 3},
				budget = 0,
				playerEditable = true,
			})
			AddWave({
				teamID = value,
				spawnFrame = 500,
				unitComposition = {striderdante = 3},
				budget = 1000,
			})
		end
	end
end


local function GameStartTestFuncs()
	AddWave({
		teamID = GaiaTeamID,
		spawnFrame = 300,
		unitComposition = {vehassault = 3, cloakskirm = 3},
		budget = 1000,
	})
	Spring.Echo("testfuncs ran")
end

local function DelayedTestFuncs()
	local test = allTeamWaves[GaiaTeamID][1]
	test.spawnFrame = 1000
	test.blockedSpawn = false
	test.playerEditable = false
	ModifyUnitsInWave(GaiaTeamID,1,"cloakriot",3)
	Spring.Utilities.TableEcho(test)
end

--TODO expand to include other variables too?
function gadget:RecvLuaMsg(message, playerID)
	local messageTable = Spring.Utilities.ExplodeString('|', message)
	if messageTable[1] ~= REINFORCE_API_PREFIX then
		return
	end
	local name,active,spectator,senderPlayerTeamID, senderAllyTeamID = Spring.GetPlayerInfo(playerID, false)
	local targetTeamID = tonumber(messageTable[2])
	local waveID = tonumber(messageTable[3])
	local inputType = messageTable[4]
	if not targetTeamID or not waveID or not inputType then
		return true
	end
	local targetTeamID, leaderPlayerID, isDead, hasAi, side, targetAllyTeamID = Spring.GetTeamInfo(targetTeamID)

	-- TODO maybe should be more customisable
	local canEditTeam = spectator and (targetTeamID == GaiaTeamID or hasAi) or
		(not spectator and targetTeamID == senderPlayerTeamID)
	if not canEditTeam then
		return true
	end
	if inputType == "unitComposition" then
		local unitDefName = messageTable[5]
		local unitCount = tonumber(messageTable[6])
		if not unitDefName or unitCount == 0 then
			return true
		end
		ModifyUnitsInWave(targetTeamID,waveID,unitDefName,unitCount)
	end
	
	return true
end

function gadget:Initialize()
	--InitTestFuncs()
end

function gadget:GameStart()
	--GameStartTestFuncs()
	SetStartPosForInitWaves()
end

function gadget:GameFrame(frame)
	CheckTeamsForWaveSpawn(frame)

	--if frame == 600 then
	--	DelayedTestFuncs()
	--end
end

GG.ReinforcementPlanner = {
	AddWave = AddWave,
	GetWave = GetWave,
	SetWave = SetWave,
	GetWaves = GetWaves,
}
