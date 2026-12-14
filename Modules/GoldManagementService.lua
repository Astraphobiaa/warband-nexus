--[[
    Warband Nexus - Gold Management Service
    Automatic gold management using C_Bank API
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local L = ns.L
local E = ns.Constants.EVENTS

-- Throttling
local lastActionTime = 0
local ACTION_COOLDOWN = 2

-- SETTINGS RESOLUTION: per-character override → custom section → profile fallback

local function ResolveCurrentCharKey()
    local CS = ns.CharacterService
    local ck = CS and CS.ResolveCharactersTableKey and CS:ResolveCharactersTableKey(WarbandNexus)
    if not ck and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        ck = ns.Utilities:GetCharacterStorageKey(WarbandNexus)
    end
    return ck
end

---@return table|nil settings
---@return string|nil source "character" | "group" | "profile"
---@return string|nil groupId set when source is "group"
local function GetEffectiveGoldSettings()
    if not WarbandNexus.db then return nil end
    local charSettings = WarbandNexus.db.char and WarbandNexus.db.char.goldManagement
    if charSettings and charSettings.perCharacter then
        return charSettings, "character"
    end
    local CS = ns.CharacterService
    if CS and CS.GetCustomSectionGoldSettingsForChar then
        -- The section assignment may be stored under any alias of this character (its row key,
        -- its GUID or its Name-Realm key, depending on how the roster row was keyed when the
        -- section was set). Missing it falls back to the profile target, so a character in a
        -- section could be moved to the profile amount on one pass and back on the next.
        local U = ns.Utilities
        local aliases = {
            ResolveCurrentCharKey(),
            U and U.GetCharacterStorageKey and U:GetCharacterStorageKey(WarbandNexus) or nil,
            U and U.GetCharacterKey and U:GetCharacterKey() or nil,
        }
        for i = 1, 3 do
            local ck = aliases[i]
            if ck and not (issecretvalue and issecretvalue(ck)) and ck ~= "" then
                local groupSettings, groupId = CS:GetCustomSectionGoldSettingsForChar(WarbandNexus, ck)
                if groupSettings then
                    return groupSettings, "group", groupId
                end
            end
        end
    end
    return WarbandNexus.db.profile and WarbandNexus.db.profile.goldManagement, "profile"
end

-- CORE LOGIC

local function PerformGoldManagement()
    -- Deposits / withdrawals target the account bank (Enum.BankType.Account); none on Forever.
    if WarbandNexus.SupportsFeature and not WarbandNexus:SupportsFeature("warbandBank") then return end
    local settings, source = GetEffectiveGoldSettings()
    if not settings or not settings.enabled then return end

    local dbGold = 0
    local ck = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(WarbandNexus)
    if not ck and ns.Utilities.GetCharacterStorageKey then
        ck = ns.Utilities:GetCharacterStorageKey(WarbandNexus)
    end
    if not ck then
        ck = ns.Utilities and ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(WarbandNexus)
    end
    local ch = ck and WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters and WarbandNexus.db.global.characters[ck]
    if ch and ns.Utilities and ns.Utilities.GetCharTotalCopper then
        dbGold = ns.Utilities:GetCharTotalCopper(ch)
    end
    local charGold = (ns.Utilities and ns.Utilities.GetLiveCharacterMoneyCopper and ns.Utilities:GetLiveCharacterMoneyCopper(dbGold)) or dbGold
    local warbandGold = (C_Bank and C_Bank.FetchDepositedMoney and C_Bank.FetchDepositedMoney(Enum.BankType.Account)) or 0
    local target = settings.targetAmount or 0
    local mode = settings.mode or "both"
    
    -- DEPOSIT
    if (mode == "deposit" or mode == "both") and charGold > target then
        local excess = charGold - target
        
        if C_Bank and C_Bank.DepositMoney then
            local now = GetTime()
            if (now - lastActionTime) < ACTION_COOLDOWN then return end
            
            local ok, err = pcall(C_Bank.DepositMoney, Enum.BankType.Account, excess)
            if ok then
                lastActionTime = now
                if WarbandNexus.LogMoneyTransactionImmediate then
                    WarbandNexus:LogMoneyTransactionImmediate("deposit", excess, charGold - excess, warbandGold + excess,
                        { source = source, target = target })
                end
            end
        end
        return
    end
    
    -- WITHDRAW
    if (mode == "withdraw" or mode == "both") and charGold < target then
        local needed = target - charGold
        
        if warbandGold < needed then return end
        
        if C_Bank and C_Bank.WithdrawMoney then
            local now = GetTime()
            if (now - lastActionTime) < ACTION_COOLDOWN then return end
            
            local ok, err = pcall(C_Bank.WithdrawMoney, Enum.BankType.Account, needed)
            if ok then
                lastActionTime = now
                if WarbandNexus.LogMoneyTransactionImmediate then
                    WarbandNexus:LogMoneyTransactionImmediate("withdraw", needed, charGold + needed, warbandGold - needed,
                        { source = source, target = target })
                end
            end
        end
    end
end

-- EVENTS
-- Gold management runs once per bank open (ItemsCacheService BANKFRAME_OPENED →
-- TriggerGoldManagement), not on every PLAYER_MONEY tick — so users can move
-- gold manually for the rest of the session. WN_GOLD_MANAGEMENT_CHANGED applies
-- new settings immediately while the bank is open.

function WarbandNexus:WN_GOLD_MANAGEMENT_CHANGED()
    lastActionTime = 0
    if WarbandNexus.bankIsOpen then
        PerformGoldManagement()
    end
end

-- INIT

function WarbandNexus:InitializeGoldManagementService()
    self:RegisterMessage(E.GOLD_MANAGEMENT_CHANGED)
end

-- Public function that can be called by ItemsCacheService
function WarbandNexus:TriggerGoldManagement()
    C_Timer.After(0.5, function()
        if not WarbandNexus.bankIsOpen then return end
        PerformGoldManagement()
    end)
end

---@return table|nil settings, string|nil source, string|nil groupId
function WarbandNexus:GetEffectiveGoldSettings()
    return GetEffectiveGoldSettings()
end
