--[[
    Warband Nexus - Try count change log
    One entry per real change of a stored count: time, collectible, old and new value, reason, zone.
    Always recorded (session only, last MAX_ENTRIES), so a player can type /wn tc log after a count
    moved by itself. With Try Counter Loot Debug on, each entry is also printed as it happens; the full
    loot flow trace additionally needs Debug Verbose (Fns.IsTryCounterLootDebugEnabled).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime

assert(Fns and RT, "TryCounterService_CountLog: load TryCounterService.lua first")

local issecretvalue = issecretvalue
local format = string.format
local GetTime = GetTime
local date = date

local MAX_ENTRIES = 50
local SHOWN_ENTRIES = 15
-- A statistics sync can move many counts in one frame: print the first few, the log keeps the rest.
local MAX_PRINTED_PER_FRAME = 5
local PREFIX = "|cff9370DB[WN-TC]|r "

local entries = {}
local printedAt, printedCount = nil, 0

local function Readable(v)
    if issecretvalue and issecretvalue(v) then return nil end
    if v == "" then return nil end
    return v
end

local function CollectibleName(collectibleType, id)
    local name
    if collectibleType == "mount" and C_MountJournal and C_MountJournal.GetMountInfoByID then
        local ok, n = pcall(C_MountJournal.GetMountInfoByID, id)
        name = ok and Readable(n) or nil
    elseif collectibleType == "pet" and C_PetJournal and C_PetJournal.GetPetInfoBySpeciesID then
        local ok, n = pcall(C_PetJournal.GetPetInfoBySpeciesID, id)
        name = ok and Readable(n) or nil
    end
    if not name and C_Item and C_Item.GetItemInfo then
        local ok, n = pcall(C_Item.GetItemInfo, id)
        name = ok and Readable(n) or nil
    end
    return type(name) == "string" and name or nil
end

local function FormatEntry(e)
    return format("%s %s |cffffcc00%d > %d|r | %s | %s", e.clock,
        CollectibleName(e.type, e.id) or (e.type .. " " .. tostring(e.id)), e.old, e.new, e.reason, e.zone)
end

---Called by every writer of a stored count (SetTryCount, AddTryCountDelta, ResetTryCount).
---@param reason string|nil what caused the change; nil = the reason of the running miss job
function Fns.RecordCountChange(collectibleType, id, old, new, reason)
    if old == new or RT.countLogPaused then return end
    local entry = {
        type = collectibleType, id = id, old = old or 0, new = new or 0,
        reason = reason or RT.countJobReason or "unknown",
        clock = date("%H:%M:%S"),
        zone = GetZoneText and Readable(GetZoneText()) or "?",
    }
    if #entries >= MAX_ENTRIES then table.remove(entries, 1) end
    entries[#entries + 1] = entry

    local profile = WarbandNexus.db and WarbandNexus.db.profile
    if not (profile and profile.debugMode and profile.debugTryCounterLoot) then return end
    local now = GetTime()
    if printedAt ~= now then printedAt, printedCount = now, 0 end
    printedCount = printedCount + 1
    if printedCount <= MAX_PRINTED_PER_FRAME then
        WarbandNexus:Print(PREFIX .. FormatEntry(entry))
    elseif printedCount == MAX_PRINTED_PER_FRAME + 1 then
        WarbandNexus:Print(PREFIX .. "more changes: /wn tc log")
    end
end

---/wn tc log: the last count changes of this session, newest last.
function WarbandNexus:PrintTryCountLog()
    if #entries == 0 then
        self:Print(PREFIX .. "No try count changed since login or /reload.")
        return
    end
    self:Print(PREFIX .. format("Last try count changes (%d of %d), v%s:", math.min(#entries, SHOWN_ENTRIES),
        #entries, tostring(ns.Constants and ns.Constants.ADDON_VERSION or "?")))
    for i = math.max(1, #entries - SHOWN_ENTRIES + 1), #entries do
        self:Print(FormatEntry(entries[i]))
    end
end
