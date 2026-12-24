--[[
    Warband Nexus - PvP currencies: live Honor / Conquest caps for the PvP tab, and the saved
    Conquest reading (pvpProgress[charKey].conquest) for the companion export.

    API notes (Blizzard_APIDocumentationGenerated + Blizzard_PVPUI, 12.1.7, 2026-12-23):
    - C_CurrencyInfo.GetCurrencyInfo(1602): Blizzard's own Conquest bar draws totalEarned against
      maxQuantity and hides itself at maxQuantity 0.
    - CURRENCY_DISPLAY_UPDATE is owned by CurrencyCacheService; this file hears WN_CURRENCY_UPDATED.
      The raw event only says that Conquest may have moved (PvPService_SessionReadings.lua).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local PvPService = ns.PvPService
local B = assert(PvPService and PvPService._bind, "PvPService_Conquest: load PvPService.lua first")

local SafeNum = B.SafeNum
local SafeBool = B.SafeBool
local CanCollect = B.CanCollect
local GetCharKey = B.GetCharKey
local GetProgressStore = B.GetProgressStore
local EmitUpdated = B.EmitUpdated

local HONOR_CURRENCY_ID = 1792
local CONQUEST_CURRENCY_ID = 1602

local function ReadCurrencyCaps(currencyID)
    if not (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo) then return nil end
    local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, currencyID)
    if not ok or type(info) ~= "table" then return nil end
    -- An unreadable number stays nil: 0 would be saved as a real amount (the UI shows nil as 0).
    return {
        quantity = SafeNum(info.quantity),
        maxQuantity = SafeNum(info.maxQuantity),
        totalEarned = SafeNum(info.totalEarned),
        weeklyEarned = SafeNum(info.quantityEarnedThisWeek),
        weeklyMax = SafeNum(info.maxWeeklyQuantity),
        canEarnPerWeek = SafeBool(info.canEarnPerWeek) or false,
        -- Seasonal moving cap (Conquest): remaining = maxQuantity - totalEarned.
        useTotalEarnedForMaxQty = SafeBool(info.useTotalEarnedForMaxQty) or false,
    }
end

---Live Honor/Conquest quantities with weekly + seasonal cap fields (UI display).
---@return table|nil honor, table|nil conquest
function PvPService:GetCurrencyOverview()
    return ReadCurrencyCaps(HONOR_CURRENCY_ID), ReadCurrencyCaps(CONQUEST_CURRENCY_ID)
end

---Conquest as it is saved: { amount, earned (this season), cap, at }. nil when the client has no
---Conquest or the amount is unreadable; earned / cap are absent when the game gives none.
function PvPService:ReadConquest()
    if WarbandNexus.SupportsFeature and not WarbandNexus:SupportsFeature("conquest") then return nil end
    local caps = ReadCurrencyCaps(CONQUEST_CURRENCY_ID)
    if not caps or not caps.quantity then return nil end
    local cap = (caps.maxQuantity and caps.maxQuantity > 0) and caps.maxQuantity or nil
    return {
        amount = caps.quantity,
        -- Without a cap or the season flag, totalEarned is not known to count this season.
        earned = (cap or caps.useTotalEarnedForMaxQty) and caps.totalEarned or nil,
        cap = cap,
        at = time(),
    }
end

---Persist the live Conquest reading; an unreadable one keeps the saved reading and its time.
function PvPService:SnapshotConquest()
    if not CanCollect() then return end
    local conquest = self:ReadConquest()
    local charKey = GetCharKey()
    self:NoteConquest(charKey, conquest)
    if not conquest then return end
    local store = charKey and GetProgressStore(charKey)
    if not store then return end
    local prev = store.conquest
    store.conquest = conquest
    store.lastUpdated = conquest.at
    -- A currency batch that did not move Conquest must not redraw the tab.
    if not prev or prev.amount ~= conquest.amount or prev.earned ~= conquest.earned or prev.cap ~= conquest.cap then
        EmitUpdated()
    end
end

local CONQUEST_READ_DELAY_SEC = 1
local conquestReadPending = false
local conquestEvents = 0        -- game events that may have moved Conquest
local conquestSettledAt = 0     -- conquestEvents a full read delay ago

---A Conquest reading (nil: unreadable) counts as true only if no event came within the read delay.
---@return boolean settled false while such an event waits for its read
function PvPService:NoteConquest(charKey, conquest)
    local settled = conquestSettledAt == conquestEvents
    if charKey then self:NoteConquestRead(charKey, conquest ~= nil and settled) end
    return settled
end

local function ScheduleConquestRead()
    if conquestReadPending then return end
    conquestReadPending = true
    local seen = conquestEvents
    C_Timer.After(CONQUEST_READ_DELAY_SEC, function()
        conquestReadPending = false
        conquestSettledAt = seen
        PvPService:SnapshotConquest()
        -- An event during the delay: this read may have been too early for it.
        if seen ~= conquestEvents then ScheduleConquestRead() end
    end)
end

---WN_CURRENCY_UPDATED; a nil id is a batch. GetCurrencyInfo can lag behind the game event, so
---read once, shortly after the burst.
function PvPService:OnCurrencyUpdated(currencyID)
    if currencyID ~= nil and currencyID ~= CONQUEST_CURRENCY_ID then return end
    ScheduleConquestRead()
end

---CURRENCY_DISPLAY_UPDATE; an id that is missing, 0 or unreadable can be Conquest.
function PvPService:OnCurrencyEvent(currencyID)
    currencyID = SafeNum(currencyID) or 0
    if currencyID ~= 0 and currencyID ~= CONQUEST_CURRENCY_ID then return end
    conquestEvents = conquestEvents + 1
    self:ForgetConquestReading()
    ScheduleConquestRead()
end
