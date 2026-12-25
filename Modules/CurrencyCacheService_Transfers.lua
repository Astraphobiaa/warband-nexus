--[[
    Warband Nexus - Currency Cache Service: Warband transfers
    The account data of an offline character arrives late, so a requested transfer is deducted from
    the source character's stored row at once and taken back when the transfer fails.
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local CurrencyCache = ns.CurrencyCache
assert(CurrencyCache and CurrencyCache.Internal, "CurrencyCacheService_Transfers.lua: load CurrencyCacheService.lua first")

local E = ns.Constants.EVENTS
local Internal = CurrencyCache.Internal
local issecretvalue = issecretvalue

--- The one transfer the client can have in flight: { storageKey, currencyID, before, after }.
local pending

--- What the source character pays. The request names the amount to receive; the loss comes on top.
local function TransferCost(currencyID, quantity)
    if C_CurrencyInfo.GetCostToTransferCurrency then
        local ok, cost = pcall(C_CurrencyInfo.GetCostToTransferCurrency, currencyID, quantity)
        if ok and not (issecretvalue and issecretvalue(cost)) and type(cost) == "number" then
            return cost
        end
    end
    return quantity
end

local function FindStorageKeyByGUID(guid)
    local characters = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters
    if not characters then return nil end
    for charKey, charData in pairs(characters) do
        local cg = type(charData) == "table" and charData.guid or nil
        if not (issecretvalue and issecretvalue(cg)) and cg and cg == guid then
            return Internal.SubsidiaryKey(charKey)
        end
    end
    return nil
end

local function OnTransferRequested(sourceCharacterGUID, currencyID, quantity)
    if issecretvalue and (issecretvalue(sourceCharacterGUID) or issecretvalue(currencyID) or issecretvalue(quantity)) then
        return
    end
    if not currencyID or not sourceCharacterGUID or not quantity then return end
    if Internal.DropEventWhileGated() then return end

    pending = nil
    local db = Internal.GetDB()
    local storageKey = db and FindStorageKeyByGUID(sourceCharacterGUID)
    local row = storageKey and db.currencies[storageKey]
    local before = row and row[currencyID]
    if type(before) == "number" then
        local after = math.max(0, before - TransferCost(currencyID, quantity))
        row[currencyID] = after
        pending = { storageKey = storageKey, currencyID = currencyID, before = before, after = after }
        -- Guards the deducted row against account data the server has not updated yet.
        local recent = CurrencyCache.recentTransfers or {}
        CurrencyCache.recentTransfers = recent
        recent[storageKey] = recent[storageKey] or {}
        recent[storageKey][currencyID] = GetTime()
        WarbandNexus:SendMessage(E.CURRENCY_UPDATED, currencyID)
    end

    C_Timer.After(1.5, function()
        CurrencyCache:SyncAccountCurrencies(currencyID)
    end)
end

local function OnTransferFailed()
    local p = pending
    pending = nil
    if not p then return end
    local recent = CurrencyCache.recentTransfers and CurrencyCache.recentTransfers[p.storageKey]
    if recent then recent[p.currencyID] = nil end
    local db = Internal.GetDB()
    local row = db and db.currencies[p.storageKey]
    -- A row that changed since then was rewritten by the account sync; that amount stays.
    if row and row[p.currencyID] == p.after then
        row[p.currencyID] = p.before
        WarbandNexus:SendMessage(E.CURRENCY_UPDATED, p.currencyID)
    end
end

function CurrencyCache:RegisterTransferTracking()
    if not (C_CurrencyInfo and C_CurrencyInfo.RequestCurrencyFromAccountCharacter) then return end
    hooksecurefunc(C_CurrencyInfo, "RequestCurrencyFromAccountCharacter", OnTransferRequested)
    WarbandNexus:RegisterEvent("CURRENCY_TRANSFER_FAILED", OnTransferFailed)
    WarbandNexus:RegisterEvent("CURRENCY_TRANSFER_SUCCESS", function() pending = nil end)
end
