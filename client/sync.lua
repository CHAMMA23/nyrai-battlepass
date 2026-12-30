local ui = exports.ui

local playerState = LocalPlayer.state

---@type BattlepassClientPlayer?
local playerData = nil
---@type BattlepassClientMissions?
local playerMissions = nil
---@type BattlepassClientLevel[]?
local clientLevels = nil

local dailyRefreshTime = 0
local weeklyRefreshTime = 0

---@param data BattlepassClientMissions
local function sendBattlepassPlayerMissions(data)
    local currentTime = GetGameTimer()

    data.daily.refreshTimeSeconds = (dailyRefreshTime - currentTime) // 1000
    data.weekly.refreshTimeSeconds = (weeklyRefreshTime - currentTime) // 1000

    ui:setBattlepassPlayerMissions(data)
end

---@param data BattlepassClientPlayer
RegisterNetEvent('battlepass:setPlayerData', function(data)
    playerData = data

    if playerState.uisReady then
        ui:setBattlepassPlayerData(playerData)
    end
end)

---@param data BattlepassClientMissions
RegisterNetEvent('battlepass:setPlayerMissions', function(data)
    playerMissions = data

    local currentTime = GetGameTimer()

    dailyRefreshTime = currentTime + playerMissions.daily.refreshTimeSeconds * 1000
    weeklyRefreshTime = currentTime + playerMissions.weekly.refreshTimeSeconds * 1000

    if playerState.uisReady then
        sendBattlepassPlayerMissions(playerMissions)
    end
end)

RegisterNetEvent('battlepass:setLevels', function(data)
    clientLevels = data

    if playerState.uisReady then
        ui:setBattlepassLevels(clientLevels)
    end
end)

AddEventHandler('uis:onReady', function()
    if playerData then
        ui:setBattlepassPlayerData(playerData)
    end

    if playerMissions then
        sendBattlepassPlayerMissions(playerMissions)
    end

    if clientLevels then
        ui:setBattlepassLevels(clientLevels)
    end
end)
