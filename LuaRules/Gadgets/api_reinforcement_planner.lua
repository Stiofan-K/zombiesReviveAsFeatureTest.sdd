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

local standardWaveKeys = {
	"spawnFrame",
	"x",
	"z",
	"unitComposition",
	"classGroups",
	"sectionGroups",
	"moveGroups",
	"waveBudget",
	"blockedSpawn",
	"nonEditable",
	"nonVisible"
}
local REINFORCE_API_PREFIX = "reinforcementPlannerWave"


-- from start_unit_setup.lua, would be good to make it a GG function
local function GetRecommendedStartPosition(teamID, n) -- allyteams can have multiple start positions, go and get the nth one.
	local x = Game.mapSizeX / 2
	local z = Game.mapSizeZ / 2

	local boxID = Spring.GetTeamRulesParam(teamID, "start_box_id")
	if boxID then
		local startposList = GG.startBoxConfig[boxID] and GG.startBoxConfig[boxID].startpoints
		if startposList then
			local maxpoints = #startposList
			local startpos = startposList[(n%maxpoints) + 1] -- recycle if you run out of points.
			x = startpos[1]
			z = startpos[2]
		end
	end

	return x, Spring.GetGroundHeight(x,z), z
end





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

	for waveParamKey, waveParamValue in pairs(wave) do
		if type(waveParamValue) == "table" then
			waveParamValue = table.toString(waveParamValue)
		end
		Spring.SetTeamRulesParam(teamID, REINFORCE_API_PREFIX .. "|" .. waveID .. "|" .. waveParamKey, waveParamValue)
	end
end

-- for Luarules handling, other gadgets can just modify the table directly and update the luaparams
local function ModifyUnitsInWave(teamID,waveID,unitDefName,unitCount)
	local waveToModify = allTeamWaves[teamID][waveID]
	if waveToModify.nonEditable then
		Spring.Echo("wave not modifyable")
		return 
	end
	local permittedUnits = GG.UnitSpawner.GetUnitDefListByGroupSectionAndMoveType(waveToModify.classGroups,waveToModify.sectionGroups,waveToModify.moveGroups)
	if not table.contains(permittedUnits,unitDefName) then
		Spring.Echo("Unit not in List, queued something listed") -- a good gui avoids this possibility, but a selfmade widget could try
		Spring.Utilities.TableEcho(permittedUnits)
		return
	end

	unitCount = math.floor(unitCount)
	
	local unitCost = UnitDefNames[unitDefName].metalCost or 200
	local availableBudget = waveToModify.waveBudget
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
		waveToModify.waveBudget = availableBudget - costOfUnits
	elseif unitCount < 0 then
		if not waveToModify.unitComposition[unitDefName] then
			Spring.Echo("attempting to remove unqueued unit")
			return
		end
		local unitCountToRemove = unitCount * -1
		local currentWaveCount = waveToModify.unitComposition[unitDefName]
		if currentWaveCount < unitCountToRemove then
			waveToModify.unitComposition[unitDefName] = 0
			waveToModify.waveBudget = availableBudget + currentWaveCount * unitCost
		else
			waveToModify.unitComposition[unitDefName] = currentWaveCount - unitCountToRemove
			waveToModify.waveBudget = availableBudget + unitCountToRemove * unitCost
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
			teamID = teamID,
			waveID = waveID,
			spawnFrame = params.spawnFrame or 1,
			x = params.x or mapSizeX/2,
			z = params.z or mapSizeZ/2,
			unitComposition = params.unitComposition or nil,
			classGroups = params.classGroups or nil,
			sectionGroups = params.sectionGroups or {"baseGame","extraUnits"},
			moveGroups = params.moveGroups or nil,
			waveBudget = params.waveBudget or params.budget or 0,
			blockedSpawn = params.blockedSpawn or nil,
			nonEditable = params.nonEditable or nil,
			nonVisible = params.nonVisible or nil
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
		-- TODO not placin
		Spring.Echo("wave")
		--Spring.Echo(teamID)
		--Spring.Echo(waveID)
		Spring.Echo(spawnX)
		Spring.Echo(spawnZ)

		allTeamWaves[teamID][waveID].x = spawnX
		allTeamWaves[teamID][waveID].z = spawnZ

		UpdateWaveLuaRulesParams(allTeamWaves[teamID][waveID])
	end
end

local function GetTeamSpawnBlocked(teamID)
	--TODO GG functions to setup and remove a blocking spawn
	return false
end


local function HandleWaveSpawn(wave)
	--More stuff if need be
	--ReadWaveLuaRulesParams(wave.teamID,wave.waveID)
	wave.blockedSpawn = true
	wave.nonEditable = true
	GG.UnitSpawner.CompositionSpawner(wave.unitComposition,wave.x,wave.z,wave.teamID)
	UpdateWaveLuaRulesParams(wave)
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
				nonEditable = true,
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
	test.nonEditable = false
	ModifyUnitsInWave(GaiaTeamID,1,"cloakriot",3)
	Spring.Utilities.TableEcho(test)
end

--TODO expand to include other variables too.
function gadget:RecvLuaMsg(message, playerID)
	local messageTable = Spring.Utilities.ExplodeString('|', message)
	if messageTable[1] ~= REINFORCE_API_PREFIX then
		return
	end
	local name,active,spectator,teamID,allyTeamID = Spring.GetPlayerInfo(playerID)
	local waveID = tonumber(messageTable[2])
	local unitDefName = messageTable[3]
	local unitCount = tonumber(messageTable[4])

	ModifyUnitsInWave(teamID,waveID,unitDefName,unitCount)
	return true
end

function gadget:Initialize()
	--InitTestFuncs()
end

function gadget:GamePreLoad()

end

function gadget:GameStart()
	--GameStartTestFuncs()
	SetStartPosForInitWaves() --TODO check if this works
end

function gadget:GameFrame(frame)
	CheckTeamsForWaveSpawn(frame)

	--if frame == 600 then
	--	DelayedTestFuncs()
	--end
end

GG.ReinforcementPlanner = {
	AddWave = AddWave
}
