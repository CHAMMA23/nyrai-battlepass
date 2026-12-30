-- NYRA-I battle pass: XP, levels, missions and rewards. Everything is decided server side.
local config = require 'config.server'
local core = exports.core
local Guard = require '@core.modules.guard'

local SEASON = config.season or 1
local MAX_LEVEL = config.maxLevel or 50
local XP_PER_LEVEL = config.xpPerLevel or 1000

local passes = {} -- [src] = { identifier, level, xp, premium, claimed = {} }
local busy = {}

---------------------------------------------------------------------------
-- Persistence
---------------------------------------------------------------------------

local function load(identifier)
    MySQL.insert.await([[INSERT INTO battlepass (identifier, season, level, xp, is_premium, claimed) VALUES (?, ?, 0, 0, 0, '{}')
        ON DUPLICATE KEY UPDATE identifier = identifier]], { identifier, SEASON })
    local row = MySQL.single.await('SELECT level, xp, is_premium, claimed FROM battlepass WHERE identifier = ? AND season = ?', { identifier, SEASON }) or {}
    local claimed = {}
    if row.claimed and row.claimed ~= '' then
        local ok, decoded = pcall(json.decode, row.claimed)
        claimed = ok and type(decoded) == 'table' and decoded or {}
    end
    return { identifier = identifier, level = tonumber(row.level) or 0, xp = tonumber(row.xp) or 0, premium = tonumber(row.is_premium) == 1, claimed = claimed }
end

local function save(pass)
    MySQL.update.await('UPDATE battlepass SET level = ?, xp = ?, is_premium = ?, claimed = ? WHERE identifier = ? AND season = ?', {
        pass.level, pass.xp, pass.premium and 1 or 0, json.encode(pass.claimed), pass.identifier, SEASON,
    })
end

local function passOf(src)
    if passes[src] then return passes[src] end
    local player = core:GetPlayer(src)
    if not player then return nil end
    passes[src] = load(player.identifier)
    return passes[src]
end

---------------------------------------------------------------------------
-- Rewards
---------------------------------------------------------------------------

local function rewardItem(reward)
    if type(reward) ~= 'string' then return nil end
    local cardId = reward:match('^callingcard:(.+)$')
    if cardId then
        return { label = 'Calling Card', itemId = reward, category = 'callingcards', image = ('callingcards/%s.webp'):format(cardId), rarity = 'rare' }
    end
    local ok, item = pcall(function() return exports.shop:GetItemById(reward) end)
    if not ok or not item then
        ok, item = pcall(function() return exports.shop:GetWeaponSkinById(reward) end)
    end
    if ok and type(item) == 'table' then
        return { label = item.name or item.label or reward, itemId = reward, category = item.category or 'weapons', image = item.image, rarity = item.rarity or 'common', description = item.description, tags = item.tags }
    end
    return nil
end

local function coinsItem(amount)
    return { label = ('%s Coins'):format(amount), itemId = 'coins', category = 'coins', image = 'coins', amount = amount, rarity = 'common' }
end

local function trackItems(track, level)
    local items = {}
    local coins = track == 'premium' and (config.premiumCoins or 0) or (config.basicCoins or 0)
    local reward = config.rewards and config.rewards[track] and config.rewards[track][level]
    local item = reward and rewardItem(reward)
    if item then items[#items + 1] = item end
    if coins > 0 then items[#items + 1] = coinsItem(coins) end
    return items, reward, coins
end

local function grantReward(src, reward)
    if not reward then return true end
    local cardId = reward:match('^callingcard:(.+)$')
    if cardId then
        local ok, granted = pcall(function() return exports.callingcards:UnlockCard(src, cardId) end)
        return ok and granted == true
    end
    local ok, granted = pcall(function() return exports.shop:GrantItem(src, reward) end)
    if ok and granted then return true end
    if reward:sub(1, 7) == 'WEAPON_' then
        -- Not a catalog item: fall back to a session weapon so the claim is never lost.
        core:GiveWeapon(src, reward, 250)
        return true
    end
    return false
end

---------------------------------------------------------------------------
-- Missions
---------------------------------------------------------------------------

local function periodKey(period)
    if period == 'weekly' then
        local now = os.time()
        local wday = tonumber(os.date('!%w', now)) -- 0 = Sunday
        local monday = now - ((wday + 6) % 7) * 86400
        return 'w' .. os.date('!%Y%m%d', monday)
    end
    return 'd' .. os.date('!%Y%m%d')
end

local function secondsUntilReset(period)
    local now = os.time()
    local t = os.date('!*t', now)
    local untilMidnight = 86400 - (t.hour * 3600 + t.min * 60 + t.sec)
    if period ~= 'weekly' then return untilMidnight end
    local wday = tonumber(os.date('!%w', now))
    local daysToMonday = (8 - wday) % 7
    if daysToMonday == 0 then daysToMonday = 7 end
    return untilMidnight + (daysToMonday - 1) * 86400
end

local function missionKey(mission)
    return ('%s:%s'):format(mission.id, periodKey(mission.period))
end

local function missionRows(identifier)
    local keys = {}
    for _, mission in ipairs(config.missions or {}) do keys[#keys + 1] = missionKey(mission) end
    if #keys == 0 then return {} end
    local rows = MySQL.query.await('SELECT mission_id, progress, completed FROM battlepass_missions WHERE identifier = ? AND mission_id IN (?)', { identifier, keys }) or {}
    local map = {}
    for _, row in ipairs(rows) do map[row.mission_id] = row end
    return map
end

local function missionsPayload(identifier)
    local rows = missionRows(identifier)
    local data = {
        daily = { refreshTimeSeconds = secondsUntilReset('daily'), quests = {} },
        weekly = { refreshTimeSeconds = secondsUntilReset('weekly'), quests = {} },
    }
    for _, mission in ipairs(config.missions or {}) do
        local row = rows[missionKey(mission)]
        local bucket = data[mission.period == 'weekly' and 'weekly' or 'daily']
        bucket.quests[#bucket.quests + 1] = {
            id = mission.id, description = mission.description, target = mission.target, givenXp = mission.givenXp,
            progress = math.min(mission.target, row and tonumber(row.progress) or 0), completed = row and tonumber(row.completed) == 1 or false,
        }
    end
    return data
end

---------------------------------------------------------------------------
-- Sync
---------------------------------------------------------------------------

local function levelsPayload(pass)
    local levels = {}
    for level = 1, MAX_LEVEL do
        local basicItems = trackItems('basic', level)
        local premiumItems = trackItems('premium', level)
        levels[#levels + 1] = {
            level = level, upgradePrice = config.upgradePrice or 250,
            basicItems = basicItems, premiumItems = premiumItems,
            basicClaimed = pass.claimed['basic_' .. level] == true,
            premiumClaimed = pass.claimed['premium_' .. level] == true,
        }
    end
    return levels
end

local function pushPlayer(src, pass)
    TriggerClientEvent('battlepass:setPlayerData', src, {
        level = pass.level, currentXp = pass.xp, nextLevelXp = XP_PER_LEVEL, hasPremium = pass.premium, maxLevel = MAX_LEVEL,
    })
end

local function pushAll(src)
    local pass = passOf(src)
    if not pass then return end
    pushPlayer(src, pass)
    TriggerClientEvent('battlepass:setLevels', src, levelsPayload(pass))
    TriggerClientEvent('battlepass:setPlayerMissions', src, missionsPayload(pass.identifier))
end

---------------------------------------------------------------------------
-- XP and progress
---------------------------------------------------------------------------

local function addXp(src, amount)
    local pass = passOf(src)
    amount = math.floor(tonumber(amount) or 0)
    if not pass or amount <= 0 or pass.level >= MAX_LEVEL then return false end
    pass.xp = pass.xp + amount
    local leveled = false
    while pass.xp >= XP_PER_LEVEL and pass.level < MAX_LEVEL do
        pass.xp = pass.xp - XP_PER_LEVEL
        pass.level = pass.level + 1
        leveled = true
    end
    if pass.level >= MAX_LEVEL then pass.xp = 0 end
    save(pass)
    pushPlayer(src, pass)
    if leveled then
        TriggerClientEvent('uis:notify', src, { type = 'success', text = ('Battle pass level %s reached!'):format(pass.level) })
    end
    return true
end

local function progressMissions(src, metrics)
    local pass = passOf(src)
    if not pass then return end
    local bonus = 0
    for _, mission in ipairs(config.missions or {}) do
        local amount = math.floor(tonumber(metrics[mission.metric]) or 0)
        if amount > 0 then
            local key = missionKey(mission)
            MySQL.insert.await([[INSERT INTO battlepass_missions (identifier, mission_id, progress, completed) VALUES (?, ?, LEAST(?, ?), 0)
                ON DUPLICATE KEY UPDATE progress = IF(completed = 1, progress, LEAST(progress + VALUES(progress), ?))]], {
                pass.identifier, key, amount, mission.target, mission.target,
            })
            local changed = MySQL.update.await('UPDATE battlepass_missions SET completed = 1 WHERE identifier = ? AND mission_id = ? AND completed = 0 AND progress >= ?', {
                pass.identifier, key, mission.target,
            })
            if (changed or 0) > 0 then
                bonus = bonus + (mission.givenXp or 0)
                TriggerClientEvent('uis:notify', src, { type = 'success', text = ('Mission complete: %s (+%s XP)'):format(mission.description, mission.givenXp or 0) })
            end
        end
    end
    if bonus > 0 then addXp(src, bonus) end
    TriggerClientEvent('battlepass:setPlayerMissions', src, missionsPayload(pass.identifier))
end

--- Called once per finished match for each player.
local function addMatchProgress(src, result)
    if not src or GetPlayerPing(src) <= 0 then return end
    result = type(result) == 'table' and result or {}
    local kills = math.max(0, math.floor(tonumber(result.kills) or 0))
    local won = result.won == true
    addXp(src, (config.xpPerMatch or 0) + (won and (config.xpPerWin or 0) or 0) + kills * (config.xpPerKill or 0))
    progressMissions(src, { matches = 1, kills = kills, wins = won and 1 or 0 })
end

exports('AddXp', addXp)
exports('AddMatchProgress', addMatchProgress)

AddEventHandler('core:server:matchRecorded', function(_, match)
    for _, p in ipairs(type(match) == 'table' and match.players or {}) do
        local player = type(p) == 'table' and p.identifier and core:GetPlayerByIdentifier(p.identifier)
        if player then addMatchProgress(player.source, { kills = p.kills, won = p.won == true }) end
    end
end)

---------------------------------------------------------------------------
-- Callbacks
---------------------------------------------------------------------------

local function locked(src, fn)
    if busy[src] then return false, 'Please wait' end
    busy[src] = true
    local ok, a, b = pcall(fn)
    busy[src] = nil
    if not ok then
        print(('^1[battlepass] %s^7'):format(a))
        return false, 'Something went wrong'
    end
    return a, b
end

lib.callback.register('battlepass:server:purchasePass', function(source)
    return locked(source, function()
        local pass = passOf(source)
        if not pass then return false, 'Player not found' end
        if pass.premium then return false, 'You already own the premium pass' end
        if not core:RemoveCoins(source, config.premiumPrice or 2000, 'Battle pass purchase') then return false, 'Not enough coins' end
        pass.premium = true
        save(pass)
        pushAll(source)
        return true
    end)
end)

lib.callback.register('battlepass:server:upgradeLevel', function(source, targetLevel)
    return locked(source, function()
        local pass = passOf(source)
        targetLevel = Guard.toInt(targetLevel, 1, MAX_LEVEL)
        if not pass or not targetLevel then return false, 'Invalid level' end
        if targetLevel > MAX_LEVEL then return false, 'Invalid level' end
        local levels = targetLevel - pass.level
        if levels <= 0 then return false, 'You already reached this level' end
        local cost = levels * (config.upgradePrice or 250)
        if not core:RemoveCoins(source, cost, ('Battle pass levels %s-%s'):format(pass.level + 1, targetLevel)) then return false, 'Not enough coins' end
        pass.level, pass.xp = targetLevel, targetLevel >= MAX_LEVEL and 0 or pass.xp
        save(pass)
        pushAll(source)
        return true
    end)
end)

lib.callback.register('battlepass:server:claimReward', function(source, data)
    return locked(source, function()
        data = type(data) == 'table' and data or {}
        local pass = passOf(source)
        local level = Guard.toInt(data.level, 1, MAX_LEVEL)
        local track = data.track == 'premium' and 'premium' or (data.track == 'basic' and 'basic' or nil)
        if not pass or not level or not track or level < 1 or level > MAX_LEVEL then return false, 'Invalid reward' end
        if pass.level < level then return false, 'Level not reached' end
        if track == 'premium' and not pass.premium then return false, 'Requires the premium pass' end
        local key = ('%s_%s'):format(track, level)
        if pass.claimed[key] then return false, 'Already claimed' end
        local _, reward, coins = trackItems(track, level)
        pass.claimed[key] = true
        save(pass)
        if not grantReward(source, reward) then
            pass.claimed[key] = nil
            save(pass)
            return false, 'This reward is not available right now'
        end
        if coins > 0 then core:AddCoins(source, coins, ('Battle pass %s level %s'):format(track, level)) end
        TriggerClientEvent('battlepass:setLevels', source, levelsPayload(pass))
        return true
    end)
end)

lib.callback.register('battlepass:server:giftPass', function(source, targetUserId)
    return locked(source, function()
        local sender = core:GetPlayer(source)
        targetUserId = Guard.toInt(targetUserId, 1, 2147483647)
        if not sender or not targetUserId then return false, 'Player not found' end
        if targetUserId == sender.userId then return false, 'You cannot gift yourself' end
        local row = MySQL.single.await('SELECT identifier, username FROM users WHERE id = ?', { targetUserId })
        if not row then return false, 'Player not found' end
        local targetOnline = core:GetPlayerByIdentifier(row.identifier)
        local targetPass = targetOnline and passOf(targetOnline.source) or load(row.identifier)
        if targetPass.premium then return false, ('%s already owns the premium pass'):format(row.username) end
        if not core:RemoveCoins(source, config.premiumPrice or 2000, ('Gifted battle pass to %s'):format(row.username)) then return false, 'Not enough coins' end
        targetPass.premium = true
        save(targetPass)
        if targetOnline then
            pushAll(targetOnline.source)
            TriggerClientEvent('uis:notify', targetOnline.source, { type = 'success', text = ('%s gifted you the premium battle pass!'):format(sender.username) })
        end
        core:Log('INFO', ('Gifted battle pass to %s'):format(row.username), source)
        return true
    end)
end)

lib.callback.register('battlepass:server:getData', function(source)
    if not Guard.rateLimit(source, 'battlepassData', 3, 5000) then return false end
    pushAll(source)
    return true
end)

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

RegisterNetEvent('core:server:onPlayerLoadedInternal', function()
    local src = source
    SetTimeout(2000, function()
        if GetPlayerPing(src) > 0 then pushAll(src) end
    end)
end)

AddEventHandler('playerDropped', function()
    passes[source], busy[source] = nil, nil
end)

CreateThread(function()
    Wait(3000)
    for _, id in ipairs(GetPlayers()) do pushAll(tonumber(id)) end
    -- Refresh mission timers/progress for everyone when a day rolls over.
    local lastDay = periodKey('daily')
    while true do
        Wait(60000)
        local day = periodKey('daily')
        if day ~= lastDay then
            lastDay = day
            for _, id in ipairs(GetPlayers()) do
                local src = tonumber(id)
                local pass = passOf(src)
                if pass then TriggerClientEvent('battlepass:setPlayerMissions', src, missionsPayload(pass.identifier)) end
            end
        end
    end
end)
