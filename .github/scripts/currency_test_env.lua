--[[
    Shared environment for the currency tests: the shipped Constants, SeasonData, Utilities,
    DataFreshness, CurrencyCacheService (+ satellites), FormatHelpers, TooltipService and ExportService
    over a small fake server. The struct fields are those of CurrencyInfo (CurrencyInfoDocumentation).

    New{ now, guid, defs, held, global } -> S
      defs[id]       = { name, max, wk, total, wide, xfer, cost, perCycle, cycleMS, group, hidden }
      held[guid][id] = { q, te, w } ; an absent row is an undiscovered currency
]]

local M = {}
local ROOT = os.getenv("WN_ROOT") or "."
M.ROOT = ROOT
local WEEK = 7 * 86400
local ANCHOR = 1797998400

local function Exists(rel)
    local fh = io.open(ROOT .. "/" .. rel, "rb")
    if fh then fh:close() end
    return fh ~= nil
end

function M.New(P)
    local stub = dofile(".github/scripts/wow_stub.lua")
    local S = { stub = stub, defs = P.defs, held = P.held, guid = P.guid, build = "71586", sent = {}, events = {} }
    local t0 = GetTime()
    _G.time = function() return P.now + math.floor(GetTime() - t0) end
    _G.date = os.date
    _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
    table.wipe = _G.wipe
    _G.debugprofilestop = function() return 0 end
    _G.GetBuildInfo = function() return "12.1.7", S.build, "", 120107 end
    _G.UnitGUID = function() return S.guid end
    _G.IsShiftKeyDown = function() return false end
    _G.InCombatLockdown = function() return false end
    _G.LibStub = function() return nil end
    _G.C_DateAndTime = {
        GetSecondsUntilWeeklyReset = function() return WEEK - ((time() - ANCHOR) % WEEK) end,
        GetSecondsUntilDailyReset = function() return 86400 - ((time() - ANCHOR) % 86400) end,
    }

    local function info(id)
        local d = S.defs[id]
        if not d then return nil end
        S.reads = (S.reads or 0) + 1
        local r = (S.held[S.guid] or {})[id] or {}
        return { name = d.name or ("Currency " .. id), description = "", currencyID = id, isHeader = false,
            quantity = r.q or 0, trackedQuantity = 0, iconFileID = id, maxQuantity = d.max or 0,
            canEarnPerWeek = (d.wk or 0) > 0, quantityEarnedThisWeek = r.w or 0, maxWeeklyQuantity = d.wk or 0,
            totalEarned = r.te or 0, discovered = r.q ~= nil, useTotalEarnedForMaxQty = d.total or false,
            isAccountWide = d.wide or false, isAccountTransferable = d.xfer or false, quality = 1,
            rechargingCycleDurationMS = d.cycleMS or 0, rechargingAmountPerCycle = d.perCycle or 0 }
    end

    -- Currency list: one root header per group, rows only for discovered currencies.
    local open = {}
    local function list()
        local groups, names = {}, {}
        for id, d in pairs(S.defs) do
            local r = (S.held[S.guid] or {})[id]
            if r and r.q and not d.hidden then
                local g = d.group or "Midnight"
                if not groups[g] then groups[g] = {}; names[#names + 1] = g end
                table.insert(groups[g], id)
            end
        end
        table.sort(names)
        local rows = {}
        for _, g in ipairs(names) do
            rows[#rows + 1] = { header = g }
            if open[g] ~= false then
                table.sort(groups[g])
                for _, id in ipairs(groups[g]) do rows[#rows + 1] = { id = id } end
            end
        end
        return rows
    end
    _G.C_CurrencyInfo = {
        GetCurrencyInfo = info,
        GetCurrencyListSize = function() return #list() end,
        GetCurrencyListInfo = function(i)
            local row = list()[i]
            if not row then return nil end
            if row.header then return { name = row.header, isHeader = true, isHeaderExpanded = open[row.header] ~= false } end
            return info(row.id)
        end,
        GetCurrencyListLink = function(i)
            local row = list()[i]
            return row and row.id and ("|Hcurrency:" .. row.id .. "|h") or nil
        end,
        ExpandCurrencyList = function(i, expand)
            S.listScanned = true -- only a list scan touches the headers
            local row = list()[i]
            if row and row.header then open[row.header] = expand end
        end,
        GetCostToTransferCurrency = function(id, n) local c = S.defs[id].cost return c and c[n] or nil end,
        RequestCurrencyDataForAccountCharacters = function() end,
        IsAccountCharacterCurrencyDataReady = function() return true end,
        FetchCurrencyDataFromAccountCharacters = function(id)
            local out = {}
            for guid, rows in pairs(S.account or S.held) do
                if guid ~= S.guid and rows[id] then
                    out[#out + 1] = { characterGUID = guid, characterName = "X", fullCharacterName = "X-Y",
                        currencyID = id, quantity = rows[id].q }
                end
            end
            return out
        end,
        RequestCurrencyFromAccountCharacter = function() end,
    }
    _G.hooksecurefunc = function(t, name, fn)
        local original = t[name]
        t[name] = function(...) original(...) fn(...) end
    end

    local ns = { L = setmetatable({}, { __index = function() return nil end }) }
    local handlers = {}
    local WN = { db = { global = P.global, profile = { modulesEnabled = {} }, char = {} } }
    function WN:RegisterMessage(m, fn) handlers[m] = handlers[m] or {} handlers[m][self] = fn end
    function WN:SendMessage(m, ...)
        S.sent[#S.sent + 1] = { m, ... }
        for _, fn in pairs(handlers[m] or {}) do fn(m, ...) end
    end
    function WN:RegisterEvent(e, fn) S.events[e] = fn end
    function WN:RegisterBucketEvent() end
    function WN:Print() end
    ns.WarbandNexus = WN
    ns.DebugPrint = function() end
    ns.DebugVerbosePrint = function() end
    ns.IsDebugModeEnabled = function() return false end
    ns.UI_GetIconMarkup = function() return "" end
    ns.CharDisplayName = function(c) return c.name end
    S.ns, S.WN = ns, WN

    function S.Load(rel)
        local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
        local src = fh:read("*a"):gsub("^\239\187\191", "")
        fh:close()
        assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
    end
    S.Load("Modules/Constants.lua")
    S.Load("Modules/Data/SeasonData.lua")
    S.Load("Modules/Utilities.lua")
    ns.Utilities.GetCharacterStorageKey = function() return S.guid end
    ns.Utilities.GetCanonicalCharacterKey = function(_, k) return k end
    ns.Utilities.ResolveCharacterRowKey = function(_, c) return c.guid end
    ns.Utilities.IsAnyModuleEnabled = function() return true end
    ns.CharacterService = {
        IsCharacterTracked = function() return true end,
        ResolveSubsidiaryCharacterKey = function(_, _, k) return k or S.guid end,
    }
    ns.GetCurrentWeeklyResetStartTime = function() return time() - ((time() - ANCHOR) % WEEK) end
    S.Load("Modules/DataFreshness.lua")
    -- Satellites load in TOC order; a source tree that predates them has only the service file.
    for _, rel in ipairs({ "Modules/CurrencyCacheService_RowState.lua", "Modules/CurrencyCacheService_Tree.lua",
        "Modules/CurrencyCacheService.lua", "Modules/CurrencyCacheService_Transfers.lua" }) do
        if Exists(rel) then S.Load(rel) end
    end
    S.Load("Modules/UI/FormatHelpers.lua")

    function S.Advance(seconds)
        stub.Advance(seconds)
        assert(#stub.errors == 0, table.concat(stub.errors, "\n"))
    end
    function S.Login() WN:InitializeCurrencyCache() end
    --- Server-side change plus its CURRENCY_DISPLAY_UPDATE.
    function S.Change(id, delta)
        S.held[S.guid] = S.held[S.guid] or {}
        local r = S.held[S.guid][id] or { q = 0 }
        S.held[S.guid][id] = r
        r.q = r.q + delta
        if delta > 0 then
            r.w = (r.w or 0) + delta
            r.te = (r.te or 0) + delta
        end
        S.events.CURRENCY_DISPLAY_UPDATE("CURRENCY_DISPLAY_UPDATE", id, r.q, delta)
    end
    function S.Data() return WN.db.global.currencyData end
    function S.Stored(id, guid) local b = S.Data().currencies[guid or S.guid] return b and b[id] end
    function S.Tab(id, guid) local e = WN:GetCurrenciesForUI()[id] return e and e.chars[guid or S.guid] end
    --- Payloads of a message since the last call.
    function S.Take(message)
        local out = {}
        for i = 1, #S.sent do if S.sent[i][1] == message then out[#out + 1] = S.sent[i] end end
        S.sent = {}
        return out
    end
    return S
end

--- Strip color codes from a formatted cell.
function M.Plain(text)
    return (text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
end

function M.Checker()
    local c = { passed = 0, failed = 0 }
    function c.eq(actual, expected, msg)
        if actual == expected then
            c.passed = c.passed + 1
            print("  ok   " .. msg)
        else
            c.failed = c.failed + 1
            print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
        end
    end
    --- One phase; an error inside counts as a failure and does not hide the other phases.
    function c.phase(title, fn)
        print(title)
        local ok, err = pcall(fn)
        if not ok then
            c.failed = c.failed + 1
            print("  FAIL error: " .. tostring(err))
        end
    end
    function c.done(name)
        print(string.format("\nTotal Checks: %d | Failures: %d", c.passed + c.failed, c.failed))
        if c.failed > 0 then error(name .. " failed with " .. c.failed .. " failure(s).") end
        print(name .. ": ALL TESTS PASSED.")
    end
    return c
end

return M
