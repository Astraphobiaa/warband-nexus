#!/usr/bin/env lua
--[[
    Currency rows of characters that are not logged in.
      1. A recharging currency (Venomblight Manaflux) grows with time from its last read and is marked.
      2. Unknown is not zero: a character that was never read has no amount.
      3. A Warband transfer deducts its full cost and is taken back when it fails.
      4. Categories only another character has stay in the tree.
      5. "Remaining" respects the held cap; the companion export respects the weekly reset.
      6. The fixed icons of the PvE columns are those of their currencies.
]]

local Env = dofile(".github/scripts/currency_test_env.lua")
local T = Env.Checker()
local NOW, DAY = 1798200000, 86400
local ME, ALT, NEW = "Player-1-ME", "Player-1-ALT", "Player-1-NEW"
local MANAFLUX = 3465
local DEFS = {
    [7] = {},
    [MANAFLUX] = { name = "Venomblight Manaflux", max = 8, perCycle = 1, cycleMS = 1209600000 },
    [3376] = { name = "Shard of Dundun", max = 8, wk = 8 },
    [3310] = { name = "Coffer Key Shards", wk = 600 },
    [3446] = { name = "Myth Mistcrest", max = 400, total = true },
    [3216] = { name = "Bounty's Remnants", wk = 100 },
    [1792] = { name = "Honor", max = 15000, xfer = true, cost = { [100] = 125 }, group = "Player vs. Player" },
}

local function Characters()
    local out = {}
    for _, guid in ipairs({ ME, ALT, NEW }) do
        out[guid] = { guid = guid, name = guid, realm = "R", isTracked = true, lastSeen = NOW }
    end
    return out
end

--- ALT was played `days` before the current session of ME.
local function World(altRows, days)
    local held = { [ME] = { [7] = { q = 1 }, [MANAFLUX] = { q = 2 }, [3376] = { q = 1 } }, [ALT] = altRows }
    local global = { characters = Characters() }
    local alt = Env.New({ now = NOW, guid = ALT, defs = DEFS, held = held, global = global })
    alt.Login()
    alt.Advance(20)
    alt.WN:FlushCurrencyCacheOnLogout()
    local S = Env.New({ now = NOW + days * DAY, guid = ME, defs = DEFS, held = held, global = global })
    S.Login()
    S.Advance(20)
    return S
end

T.phase("Phase 1: recharge of an offline character", function()
    local S = World({ [7] = { q = 1 }, [MANAFLUX] = { q = 4 } }, 81)
    local cd = S.WN:GetCurrencyData(MANAFLUX, ALT)
    T.eq(cd.quantity, 8, "81 days after 4 charges the cap is reached")
    T.eq(cd.isApprox, true, "marked as an estimate")
    T.eq(cd.readAt and math.floor((cd.readAt - NOW) / DAY), 0, "with the time of the read")
    T.eq(S.Tab(MANAFLUX, ALT), 8, "Currency tab")
    T.eq(S.WN:GetCurrenciesForUI()[MANAFLUX].approx[ALT], true, "Currency tab marks it")
    T.eq(S.Stored(MANAFLUX, ALT), 4, "the reading itself is not changed")
    T.eq(S.WN:GetCurrencyData(MANAFLUX).isApprox, false, "the live character is exact")

    local early = World({ [MANAFLUX] = { q = 4 } }, 20)
    T.eq(early.Tab(MANAFLUX, ALT), 5, "20 days: one charge")
    early.Advance(9 * DAY)
    T.eq(early.Tab(MANAFLUX, ALT), 6, "the merged view follows the next tick without an event")

    S.Data().currencyProgressWeek[ALT][MANAFLUX] = nil
    cd = S.WN:GetCurrencyData(MANAFLUX, ALT)
    T.eq(cd.quantity, 4, "no read time: the stored amount stays")
    T.eq(cd.isApprox, true, "and is marked as old")
    T.eq(cd.readAt, nil, "without a date")
end)

T.phase("Phase 2: Easy Access reads the same amount", function()
    local S = World({ [MANAFLUX] = { q = 4 } }, 81)
    local fh = assert(io.open(Env.ROOT .. "/Modules/VaultButton_Data.lua", "rb"))
    local src = fh:read("*a"):gsub("\r\n", "\n")
    fh:close()
    local body = assert(src:match("\nfunction M%.GetManafluxData%(.-\nend\n"))
    local M = assert(loadstring("local WarbandNexus = ... local MANAFLUX_ID = 3465 local M = {}" .. body .. "return M"))(S.WN)
    local mf = M.GetManafluxData(ALT)
    T.eq(mf.quantity, 8, "charges")
    T.eq(mf.isApprox, true, "marked")
    T.eq(M.GetManafluxData(NEW), nil, "never read: no amount")

    local function Source(rel)
        local file = assert(io.open(Env.ROOT .. "/" .. rel, "rb"))
        local text = file:read("*a"):gsub("\r\n", "\n")
        file:close()
        return text
    end
    S = World({ [MANAFLUX] = { q = 4 } }, 30)
    M.GetManafluxData = assert(loadstring("local WarbandNexus = ... local MANAFLUX_ID = 3465 local M = {}" .. body
        .. "return M.GetManafluxData"))(S.WN)
    -- The table's own expression for the cell, then the shipped tooltip builder.
    local cell = assert(Source("Modules/VaultButton_Table.lua"):match("manafluxFS:SetText(%b())"))
    local Cell = assert(loadstring("local ns, mf, goldHex, DASH = ... return " .. cell))
    T.eq(Env.Plain(Cell(S.ns, M.GetManafluxData(ALT), "|cffd4af37", "-")), "~6", "table: an estimate is marked")
    T.eq(Env.Plain(Cell(S.ns, M.GetManafluxData(ME), "|cffd4af37", "-")), "2", "table: a live amount is not")
    T.eq(Cell(S.ns, nil, "", "-"), "-", "table: never read")

    local VB = { state = {}, MANAFLUX_ID = MANAFLUX, GetManafluxData = M.GetManafluxData, TRACK_ICONS = {}, DASH = "-",
        GetSettings = function() return {} end, GetCharacters = function() return {} end,
        ShowEasyAccessDisplay = function(key) return key == "tooltipManaflux" end,
        EAL = function(_, fallback) return fallback end, EAIconLabel = function(_, _, _, name) return name end,
        CharHasClaimableVaultReward = function() end, HasAnyProgress = function() end, CountReadySlots = function() return 0 end,
        GetBountyStatus = function() end, GetVoidcoreData = function() end, GetGildedStashData = function() end }
    S.ns.VaultButton = VB
    S.Load("Modules/VaultButton_Tooltip.lua")
    local function Tip(who)
        local lines = {}
        VB.AppendCharacterVaultTooltipLines(lines, who)
        return Env.Plain(lines[1].right), lines[2] and lines[2].text
    end
    local amount, note = Tip(ALT)
    T.eq(amount, "~6/8", "tooltip: marked")
    T.eq(note, "Last Updated: " .. os.date("%Y-%m-%d", M.GetManafluxData(ALT).readAt), "tooltip: date of the reading")
    amount, note = Tip(ME)
    T.eq(amount, "2/8", "tooltip: live amount")
    T.eq(note, nil, "tooltip: without a date")
end)

T.phase("Phase 3: unknown is not zero", function()
    local S = World({ [7] = { q = 5 } }, 1)
    T.eq(S.WN:GetCurrencyData(7, NEW), nil, "a character that was never read")
    T.eq(S.Tab(7, NEW), nil, "has no entry in the Currency tab")
    T.eq(Env.Plain(S.ns.Utilities.FormatCurrencySeasonProgressLine(nil)), "\226\128\148", "and is drawn as a dash")
    local cd = S.WN:GetCurrencyData(MANAFLUX, ALT)
    T.eq(cd and cd.quantity, 0, "a character that was read and has not discovered it holds 0")
    T.eq(S.Tab(MANAFLUX, ALT), 0, "also in the Currency tab")
    cd = S.WN:GetCurrencyData(3446, ALT) -- a crest nobody on the account has discovered
    T.eq(cd and cd.quantity, 0, "undiscovered on every character: a scanned one holds 0")
    T.eq(Env.Plain(S.ns.Utilities.FormatCurrencySeasonProgressLine(cd)), "0 / 400", "drawn like the live character")
    T.eq(Env.Plain(S.ns.Utilities.FormatCurrencySeasonProgressLine(S.WN:GetCurrencyData(3446))), "0 / 400", "live")
    T.eq(S.WN:GetCurrencyData(3446, NEW), nil, "a character that was never read stays unknown")
    S.Data().currencies[NEW] = { [1792] = 30 } -- created by the account sync
    S.WN:InvalidateCurrenciesForUICache()
    T.eq(S.Tab(7, NEW), nil, "account data alone does not make the other rows known")
end)

T.phase("Phase 4: Warband transfers", function()
    local S = World({ [1792] = { q = 1000 } }, 1)
    S.account = { [ALT] = { [1792] = { q = 1000 } } } -- the server answers with the old amount
    C_CurrencyInfo.RequestCurrencyFromAccountCharacter(ALT, 1792, 100)
    T.eq(S.Stored(1792, ALT), 875, "the source pays the transfer loss")
    S.Advance(3)
    T.eq(S.Stored(1792, ALT), 875, "late account data does not undo it")
    if S.events.CURRENCY_TRANSFER_FAILED then S.events.CURRENCY_TRANSFER_FAILED("CURRENCY_TRANSFER_FAILED", 1) end
    T.eq(S.Stored(1792, ALT), 1000, "a failed transfer is taken back")
    T.eq(S.Tab(1792, ALT), 1000, "Currency tab too")

    C_CurrencyInfo.RequestCurrencyFromAccountCharacter(ALT, 1792, 100)
    S.events.CURRENCY_TRANSFER_SUCCESS("CURRENCY_TRANSFER_SUCCESS")
    S.events.CURRENCY_TRANSFER_FAILED("CURRENCY_TRANSFER_FAILED", 1)
    T.eq(S.Stored(1792, ALT), 875, "a later failure does not touch a finished transfer")
end)

T.phase("Phase 5: categories of other characters", function()
    local S = World({ [7] = { q = 1 }, [1792] = { q = 500 } }, 1)
    local found
    for _, node in ipairs(S.Data().headers) do
        if node.name == "Player vs. Player" then found = node end
    end
    T.eq(found and found.currencies[1], 1792, "Player vs. Player keeps Honor")
    T.eq(#S.Data().headers, 2, "next to the scanned category")
    local seen = 0
    for _, node in ipairs(S.Data().headers) do
        for _, id in ipairs(node.currencies) do if id == 7 then seen = seen + 1 end end
    end
    T.eq(seen, 1, "a shared currency is listed once")
end)

T.phase("Phase 6: remaining this week", function()
    local S = World({ [3376] = { q = 8, w = 0 } }, 1)
    S.held[ME][3376] = { q = 8, w = 0 }
    S.Advance(10)
    S.Load("Modules/TooltipService_GameTooltip.lua")
    S.Load("Modules/TooltipService.lua")
    local lines = {}
    local frame = setmetatable({}, { __index = function() return function() end end })
    function frame:AddLine(text) lines[#lines + 1] = tostring(text) end
    S.ns.TooltipService.RenderCurrencyCharacterBreakdown = function() end
    for _, who in ipairs({ ME, ALT }) do
        lines = {}
        S.ns.TooltipService:RenderCurrencyTooltip(frame, { currencyID = 3376, charKey = who })
        local text = table.concat(lines, "\n")
        T.eq(text:find("8 remaining", 1, true), nil, "8 held of 8: nothing more can be earned (" .. who .. ")")
        T.eq(text:lower():find("capped", 1, true) ~= nil, true, "shown as capped")
    end
    lines = {}
    S.ns.TooltipService:RenderCurrencyTooltip(frame, { currencyID = 3376, charKey = NEW })
    T.eq(table.concat(lines, "\n"):find("\226\128\148", 1, true) ~= nil, true, "never read: a dash, no numbers")

    -- Rows stored before the earned amount was kept: the amount held is known, the progress is not.
    local function Tip(id)
        lines = {}
        S.ns.TooltipService:RenderCurrencyTooltip(frame, { currencyID = id, charKey = ALT })
        return table.concat(lines, "\n")
    end
    local rows, earned = S.Data().currencies[ALT], S.Data().totalEarned[ALT]
    rows[3376], earned[3376] = 3, nil
    S.Data().weeklyEarnedThisWeek[ALT][3376] = nil
    for id, want in pairs({ [3216] = "Weekly: \226\128\148 / 100", [3310] = "Weekly: \226\128\148 / 600",
        [3446] = "Season: \226\128\148 / 400" }) do
        rows[id], earned[id] = 50, nil
        local text = Tip(id)
        T.eq(text:find("Current: 50", 1, true) ~= nil, true, id .. ": the held amount")
        T.eq(text:find(want, 1, true) ~= nil, true, id .. ": unknown progress is a dash")
        T.eq(text:find("remaining", 1, true), nil, id .. ": nothing is said about the rest")
    end
    T.eq(Env.Plain(S.ns.Utilities.FormatCurrencySeasonProgressLine(S.WN:GetCurrencyData(3376, ALT))),
        "\226\128\148 / 8", "the cell shows a dash as well")
    -- The PvE tab builds its own lines for the same rows.
    local file = assert(io.open(Env.ROOT .. "/Modules/UI/PvEUI_BodyPaint.lua", "rb"))
    local src = file:read("*a"):gsub("\r\n", "\n")
    file:close()
    local body = assert(src:match("\n(            local function BuildCurrencyTooltip%(.-\n            end\n)"))
    local Build = assert(loadstring("local L, GetLocalizedText, EM_DASH = ... " .. body .. "return BuildCurrencyTooltip"))(
        { ns = S.ns, FormatNumber = tostring }, function(_, fallback) return fallback end, "\226\128\148")
    for id, want in pairs({ [3376] = "Weekly: \226\128\148 / 8", [3446] = "Season: \226\128\148 / 400" }) do
        local cd, out = S.WN:GetCurrencyData(id, ALT), {}
        for i, line in ipairs(Build(id, cd.name, cd.quantity, cd.maxQuantity, cd.totalEarned, cd.seasonMax, cd.holdCap)) do out[i] = line.text end
        local text = table.concat(out, "\n")
        T.eq(text:find(want, 1, true) ~= nil and not text:find("remaining", 1, true), true, id .. ": PvE tab, the same")
    end
    rows[3216], earned[3216] = nil, nil
    T.eq(Tip(3216):find("Weekly: 0 / 100", 1, true) ~= nil, true, "read and never discovered: 0 earned")
end)

T.phase("Phase 7: companion export after the weekly reset", function()
    local S = World({ [3310] = { q = 551, w = 450 } }, 0)
    S.Load("Modules/ExportService.lua")
    local function row()
        for _, r in ipairs(S.ns.ExportService.BuildCurrencies(S.WN.db.global, ALT).rows) do
            if r.currency_id == 3310 then return r end
        end
    end
    T.eq(row().weekly_earned, 450, "this week's amount")
    S.Advance(7 * DAY)
    T.eq(row().weekly_earned, 0, "weekly_earned after the reset")
    T.eq(row().total_earned, 0, "total_earned after the reset")
    T.eq(row().quantity, 551, "the held amount stays")
end)

T.phase("Phase 8: fixed PvE column icons (CurrencyTypes.InventoryIconFileID 12.1.7.71586)", function()
    local fh = assert(io.open(Env.ROOT .. "/Modules/UI/PvEUI_BodyPaint.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    T.eq(src:match('key = "voidcore",.-icon = (%d+)'), "7658129", "Nebulous Voidcore 3418")
    T.eq(src:match("local manafluxIcon = (%d+)"), "4622293", "Venomblight Manaflux 3465")
end)

T.done("Currency offline rows suite")
