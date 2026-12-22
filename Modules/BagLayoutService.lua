--[[
    BagLayoutService: which containers each character has equipped, and how big they are.

    Stored on the character row (db.global.characters[key].bagLayout) so offline characters render from
    SavedVariables:
        bagLayout = {
            bags   = { { id = bagID, slots = n, itemID = n|nil }, ... },   bagsAt = time,
            bank   = { { id = bagID, slots = n, itemID = n|nil,            bankAt = time,
                         name = s|nil, icon = fileID|nil }, ... },
            bankUsesBags = true|nil,
        }
    The bag's type is not stored: it is resolved from itemID at display time, in the client's language.

    Bank model differs per game (C_Bank.ShouldUsePlayerBagsInBank, wow-ui-source 12.1.7 / 1.60.1):
      - Retail: fixed-size bank tabs with a player-chosen name and icon; no bag item, so no bag type.
      - WoW Forever: tab 1 is the base bank, tabs 2+ are bank bag slots holding a bag item, read from
        container Enum.BagIndex.Characterbanktab at slot = tab index (Camelot/BankFrame.lua).
]]
local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local Constants = ns.Constants
local E = Constants.EVENTS
local issecretvalue = issecretvalue
local type = type

local M = {}
ns.BagLayoutService = M
local BagLayoutEvents = {}

local SCAN_DELAY = 0.1
local RETRY_DELAY = 0.5
local MAX_RETRIES = 6

M.bankOpen = false
local pendingBags, pendingBank, timerQueued = false, false, false
local retries = 0

local function SafeNumber(v)
    if issecretvalue and issecretvalue(v) then return nil end
    if type(v) == "number" then return v end
    return nil
end

local function SafeText(v)
    if issecretvalue and issecretvalue(v) then return nil end
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

--- pcall reader: first return value, or nil when the API is missing or errors.
local function Read(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function HasReagentBagSlot()
    local inv = _G.Constants and _G.Constants.InventoryConstants
    local n = inv and SafeNumber(inv.NumReagentBagSlots)
    return n == nil or n > 0
end

--- Equipped bags of the logged-in character. nil = not readable yet (keep the stored layout).
function M.ReadBags()
    local out = {}
    local reagentBag = Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag
    local bagIDs = ns.INVENTORY_BAGS or {}
    for i = 1, #bagIDs do
        local bagID = bagIDs[i]
        if bagID ~= reagentBag or HasReagentBagSlot() then
            local slots = SafeNumber(Read(C_Container.GetContainerNumSlots, bagID))
            if not slots then return nil end
            local itemID
            if bagID == 0 then
                -- The backpack always has slots: 0 means the containers are not loaded.
                if slots == 0 then return nil end
            else
                local invSlot = SafeNumber(Read(C_Container.ContainerIDToInventoryID, bagID))
                if invSlot then
                    itemID = SafeNumber(Read(GetInventoryItemID, "player", invSlot))
                end
                -- Bag item and size arrive separately while equipping; half a read is not a layout.
                if (itemID ~= nil) ~= (slots > 0) then return nil end
            end
            out[#out + 1] = { id = bagID, slots = slots, itemID = itemID }
        end
    end
    if #out == 0 then return nil end
    return out
end

--- Bank tabs / bank bags of the logged-in character. nil = not readable (keep the stored layout).
--- Only valid while the bank is open.
function M.ReadBank()
    local bankType = Enum and Enum.BankType and Enum.BankType.Character
    if not bankType or not C_Bank then return nil end
    -- A warband-only banker shows no character bank.
    if Read(C_Bank.CanViewBank, bankType) ~= true then return nil end
    local tabs = Read(C_Bank.FetchPurchasedBankTabData, bankType)
    if type(tabs) ~= "table" or #tabs == 0 then return nil end

    local usesBags = Read(C_Bank.ShouldUsePlayerBagsInBank) == true
    local bagSlotContainer = Enum.BagIndex and Enum.BagIndex.Characterbanktab
    local out = {}
    for i = 1, #tabs do
        local tab = tabs[i]
        local bagID = SafeNumber(tab.ID)
        local slots = bagID and SafeNumber(Read(C_Container.GetContainerNumSlots, bagID))
        if not slots then return nil end
        local entry = { id = bagID, slots = slots }
        if usesBags and i > 1 then
            entry.itemID = bagSlotContainer and SafeNumber(Read(C_Container.GetContainerItemID, bagSlotContainer, i))
            if (entry.itemID ~= nil) ~= (slots > 0) then return nil end
        else
            -- Retail tabs and the Forever base bank have a fixed size: 0 means not loaded.
            if slots == 0 then return nil end
            if not usesBags then
                entry.name = SafeText(tab.name)
                entry.icon = SafeNumber(tab.icon)
            end
        end
        out[i] = entry
    end
    return out, usesBags
end

local function SameList(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for i = 1, #a do
        local x, y = a[i], b[i]
        if x.id ~= y.id or x.slots ~= y.slots or x.itemID ~= y.itemID
            or x.name ~= y.name or x.icon ~= y.icon then
            return false
        end
    end
    return true
end

--- Duplicate-row merge (MigrationService): bags and bank are recorded separately, so the newer reading
--- of each half survives whichever row it was on.
function M.MergeLayouts(winner, loser)
    local from = type(loser) == "table" and loser.bagLayout
    if type(winner) ~= "table" or type(from) ~= "table" then return end
    local into = winner.bagLayout
    if type(into) ~= "table" then
        winner.bagLayout = from
        return
    end
    if from.bags and (not into.bags or (from.bagsAt or 0) > (into.bagsAt or 0)) then
        into.bags, into.bagsAt = from.bags, from.bagsAt
    end
    if from.bank and (not into.bank or (from.bankAt or 0) > (into.bankAt or 0)) then
        into.bank, into.bankAt, into.bankUsesBags = from.bank, from.bankAt, from.bankUsesBags
    end
end

local function ResolveRow()
    local characters = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters
    local CS = ns.CharacterService
    if not characters or not CS or not CS.ResolveCharactersTableKey then return nil end
    local key = CS:ResolveCharactersTableKey(WarbandNexus)
    return key and characters[key], key
end

--- Read and store the logged-in character's layout. Returns false when a requested part was not readable.
function M.Scan(wantBags, wantBank)
    local row, key = ResolveRow()
    if not row then return false end
    if not ns.CharacterService:IsCharacterTracked(WarbandNexus) then
        -- Untracked characters keep no storage data (same rule as the mail snapshot).
        row.bagLayout = nil
        return true
    end

    local complete, changed = true, false
    local layout = row.bagLayout
    if type(layout) ~= "table" then layout = {} end

    if wantBags then
        local bags = M.ReadBags()
        if bags then
            changed = not SameList(layout.bags, bags)
            layout.bags, layout.bagsAt = bags, time()
        else
            complete = false
        end
    end
    if wantBank then
        local bank, usesBags = nil, nil
        if M.bankOpen then bank, usesBags = M.ReadBank() end
        if bank then
            changed = changed or not SameList(layout.bank, bank)
            layout.bank, layout.bankAt = bank, time()
            layout.bankUsesBags = usesBags or nil
        else
            complete = false
        end
    end

    if layout.bags or layout.bank then row.bagLayout = layout end
    if changed then
        local U = ns.Utilities
        local msgKey = U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(key) or key
        WarbandNexus:SendMessage(E.CHARACTER_UPDATED, { charKey = msgKey, dataType = "bagLayout" })
    end
    return complete
end

local QueueTimer

local function RunPending()
    timerQueued = false
    local wantBags = pendingBags
    local wantBank = pendingBank and M.bankOpen
    pendingBags, pendingBank = false, false
    if not wantBags and not wantBank then return end
    if M.Scan(wantBags, wantBank) then
        retries = 0
    elseif retries < MAX_RETRIES then
        retries = retries + 1
        pendingBags, pendingBank = wantBags, wantBank
        QueueTimer(RETRY_DELAY)
    else
        retries = 0
    end
end

QueueTimer = function(delay)
    if timerQueued then return end
    timerQueued = true
    C_Timer.After(delay, RunPending)
end

--- Coalesced scan request; one read per burst of container events.
function M.Request(wantBags, wantBank)
    pendingBags = pendingBags or wantBags == true
    pendingBank = pendingBank or wantBank == true
    retries = 0
    QueueTimer(SCAN_DELAY)
end

function WarbandNexus:InitializeBagLayoutService()
    if M.initialized then return end
    M.initialized = true
    -- The service starts a few seconds after login; the bank may already be open by then.
    M.bankOpen = WarbandNexus.bankIsOpen == true

    local function OnContainersChanged() M.Request(true, M.bankOpen) end
    local function OnBankChanged()
        if M.bankOpen then M.Request(false, true) end
    end
    WarbandNexus.RegisterEvent(BagLayoutEvents, "BAG_CONTAINER_UPDATE", OnContainersChanged)
    WarbandNexus.RegisterEvent(BagLayoutEvents, "BANKFRAME_OPENED", function()
        M.bankOpen = true
        M.Request(true, true)
    end)
    WarbandNexus.RegisterEvent(BagLayoutEvents, "BANKFRAME_CLOSED", function() M.bankOpen = false end)
    WarbandNexus.RegisterEvent(BagLayoutEvents, "BANK_TABS_CHANGED", OnBankChanged)
    WarbandNexus.RegisterEvent(BagLayoutEvents, "BANK_TAB_SETTINGS_UPDATED", OnBankChanged)
    -- Forever swaps a bank bag through this event (Camelot BankItemButtonBagMixin).
    WarbandNexus.RegisterEvent(BagLayoutEvents, "PLAYERBANKSLOTS_CHANGED", OnBankChanged)
    WarbandNexus.RegisterMessage(BagLayoutEvents, E.CHARACTER_TRACKING_CHANGED, function(_, payload)
        -- An offline alt can be untracked from the roster: drop its layout now, not on its next login.
        local characters = WarbandNexus.db.global.characters
        local row = payload and payload.isTracked == false and characters and characters[payload.charKey]
        if row then row.bagLayout = nil end
        OnContainersChanged()
    end)

    M.Request(true, M.bankOpen)
end
