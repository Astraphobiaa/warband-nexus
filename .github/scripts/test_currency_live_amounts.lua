#!/usr/bin/env lua
--[[
    Currency amounts of the logged-in character.
      1. Several events of one currency in a frame, or a panel that reads it first, never add the
         change to an amount that already holds it, and still announce the change and the gain once.
      2. The amount is what the client returns: no cap is subtracted from it, stored or shown.
      3. Every login re-reads the character's rows; events after login are not dropped; the slow list
         scan runs once per character and client build, or when the last one is a week old.
      4. A currency gained for the first time is stored and announced.
      5. Caps and progress: weekly earned is not season progress, a raised cap shows everywhere.
]]

local Env = dofile(".github/scripts/currency_test_env.lua")
local T = Env.Checker()
local NOW, DAY = 1798200000, 86400
local ME, ALT = "Player-1-ME", "Player-1-ALT"

local function Characters(...)
    local out = {}
    for _, guid in ipairs({ ... }) do
        out[guid] = { guid = guid, name = guid, realm = "R", isTracked = true, lastSeen = NOW - DAY }
    end
    return out
end

--- Fresh session whose character has had its first list scan.
local function Session(defs, held, characters)
    local S = Env.New({ now = NOW, guid = ME, defs = defs, held = held,
        global = { characters = characters or Characters(ME) } })
    S.Login()
    S.Advance(20)
    S.sent = {}
    return S
end

--- The same SavedVariables in a new session; the server may have moved on.
local function Relog(S, guid, change)
    if change then change(S) end
    local n = Env.New({ now = time() + 3600, guid = guid or S.guid, defs = S.defs, held = S.held, global = S.WN.db.global })
    n.build = S.build
    return n
end

T.phase("Phase 1: two gains in one frame", function()
    local S = Session({ [7] = {} }, { [ME] = { [7] = { q = 100 } } })
    S.Change(7, 5)
    S.Change(7, 5)
    S.Advance(1)
    T.eq(S.Stored(7), 110, "stored amount is the server amount")
    T.eq(S.Tab(7), 110, "Currency tab amount")
    local gains = S.Take("WN_CURRENCY_GAINED")
    T.eq(#gains, 1, "one gain message")
    T.eq(gains[1] and gains[1][2].gainAmount, 10, "with the whole gain")
end)

T.phase("Phase 2: the API is one frame behind the events", function()
    local S = Session({ [7] = {} }, { [ME] = { [7] = { q = 100 } } })
    local fire = S.events.CURRENCY_DISPLAY_UPDATE
    fire("CURRENCY_DISPLAY_UPDATE", 7, 105, 5)
    fire("CURRENCY_DISPLAY_UPDATE", 7, 110, 5)
    S.Advance(1)
    T.eq(S.Stored(7), 110, "the newest event amount fills in")
end)

T.phase("Phase 3: a panel reads the currency before the queue runs", function()
    local S = Session({ [7] = {} }, { [ME] = { [7] = { q = 10 } } })
    S.WN:GetCurrenciesForUI()
    S.Change(7, -4)
    T.eq(S.WN:GetCurrencyData(7).quantity, 6, "the reader gets the live amount")
    S.Advance(1)
    T.eq(S.Stored(7), 6, "stored after a spend")
    T.eq(S.Tab(7), 6, "Currency tab follows")
    local updates = S.Take("WN_CURRENCY_UPDATED")
    T.eq(#updates, 1, "one update message")
    T.eq(updates[1] and updates[1][2], 7, "for that currency")
    S.Advance(10)
    S.Change(7, 5)
    S.WN:GetCurrencyData(7)
    S.Advance(1)
    T.eq(S.Stored(7), 11, "gain is not added twice")
    local gains = S.Take("WN_CURRENCY_GAINED")
    T.eq(gains[1] and gains[1][2].gainAmount, 5, "the gain is still announced")
end)

T.phase("Phase 4: no cap is subtracted", function()
    local defs = {
        [3400] = { total = true },          -- Uncontaminated Void Sample: no cap
        [3216] = { wk = 100 },              -- Bounty's Remnants: weekly cap only
        [2123] = { total = true },          -- Bloody Tokens: no cap returned
        [1602] = { total = true, max = 1600 },
        [1792] = { max = 15000, xfer = true },
    }
    local held = { [ME] = { [3400] = { q = 250 }, [3216] = { q = 500 }, [2123] = { q = 1500 }, [1602] = { q = 1700 },
        [1792] = { q = 1 } }, [ALT] = { [1792] = { q = 15500 } } }
    local S = Session(defs, held, Characters(ME, ALT))
    for id, want in pairs({ [3400] = 250, [3216] = 500, [2123] = 1500, [1602] = 1700 }) do
        T.eq(S.Stored(id), want, id .. " stored")
        T.eq(S.WN:GetCurrencyData(id).quantity, want, id .. " live")
        T.eq(S.Tab(id), want, id .. " Currency tab")
    end
    S.events.ACCOUNT_CHARACTER_CURRENCY_DATA_RECEIVED()
    S.Advance(1)
    T.eq(S.Stored(1792, ALT), 15500, "account data of another character")
    T.eq(S.Tab(1792, ALT), 15500, "and in the Currency tab")
    local alt = Relog(S, ALT)
    T.eq(alt.WN:GetCurrencyData(3400, ME).quantity, 250, "the same row read from another character")
end)

T.phase("Phase 5: warm login", function()
    local S = Session({ [7] = {}, [8] = { wide = true } }, { [ME] = { [7] = { q = 10 }, [8] = { q = 900 } } })
    local n = Relog(S, ME, function(o) o.held[ME][7].q = 4 o.held[ME][8].q = 120 end)
    n.Login()
    n.Advance(5)
    T.eq(n.Stored(7), 4, "amount that changed while offline is re-read")
    T.eq(n.WN:GetCurrenciesForUI()[8].value, 120, "account-wide amount too")
    T.eq(n.listScanned, nil, "without a list scan")
    n.Advance(10)
    T.eq(#n.Take("WN_CURRENCY_GAINED"), 0, "nothing is announced as a gain")
end)

T.phase("Phase 6: events in the first seconds after login", function()
    local S = Session({ [7] = {} }, { [ME] = { [7] = { q = 10 } } })
    local n = Relog(S)
    n.Login()
    n.Advance(1)
    n.Change(7, 90)
    n.Advance(2)
    T.eq(n.Stored(7), 100, "gain before the login read")
    n.Change(7, 50)
    n.Advance(1)
    T.eq(n.Stored(7), 150, "gain after it, inside the first 12 seconds")
    local gains = n.Take("WN_CURRENCY_GAINED")
    T.eq(gains[1] and gains[1][2].gainAmount, 50, "announced")

    local quick = Relog(n)
    quick.Login()
    quick.Advance(0.5)
    quick.Change(7, 25)
    quick.WN:FlushCurrencyCacheOnLogout()
    T.eq(quick.Stored(7), 175, "a visit shorter than the login read keeps the event")
end)

T.phase("Phase 7: the list scan is per character and client build", function()
    local held = { [ME] = { [7] = { q = 1 } }, [ALT] = { [7] = { q = 10 } } }
    local S = Session({ [7] = {} }, held, Characters(ME, ALT))
    local alt = Relog(S, ALT)
    alt.Login()
    alt.Advance(20)
    S.build, held[ALT][7].q = "71999", 77
    local first = Relog(S, ME)
    first.Login()
    first.Advance(20)
    T.eq(first.listScanned, true, "first character after a patch scans")
    local second = Relog(first, ALT)
    second.Login()
    second.Advance(20)
    T.eq(second.listScanned, true, "the second character scans too")
    T.eq(second.Stored(7), 77, "and stores its converted amount")

    local later = Env.New({ now = time() + 6 * DAY, guid = ALT, defs = second.defs, held = held, global = second.WN.db.global })
    later.build = "71999"
    later.Login()
    later.Advance(20)
    T.eq(later.listScanned, nil, "six days later the tree still serves")
    later.Change(7, 1)
    later.Advance(1)
    local week = Env.New({ now = time() + 2 * DAY, guid = ALT, defs = second.defs, held = held, global = later.WN.db.global })
    week.build = "71999"
    week.Login()
    week.Advance(20)
    T.eq(week.listScanned, true, "an ordinary gain does not postpone the weekly scan")
end)

T.phase("Phase 8: the login read is sliced", function()
    local defs, mine = {}, {}
    for id = 1, 60 do defs[id] = {} mine[id] = { q = id } end
    local S = Session(defs, { [ME] = mine })
    for id = 1, 60 do mine[id].q = id + 1000 end
    local n = Relog(S)
    local clock, most, last = 0, 0, nil
    debugprofilestop = function() clock = clock + 1 return clock end -- every call costs 1 ms
    local after = C_Timer.After
    C_Timer.After = function(delay, fn)
        return after(delay, delay > 0 and fn or function()
            last = n.reads
            fn()
            most = math.max(most, n.reads - last)
        end)
    end
    n.Login()
    n.Advance(3)
    T.eq(n.Stored(60), 1060, "all rows are read")
    T.eq(most > 0 and most <= 5, true, "a few per frame (" .. most .. ")")
end)

T.phase("Phase 9: a currency gained for the first time", function()
    local S = Session({ [7] = {}, [9] = { name = "Coiled Filament" }, [11] = { name = "Bookkeeping", hidden = true } },
        { [ME] = { [7] = { q = 1 } } })
    S.Change(9, 25)
    S.Change(9, 25)
    S.Change(11, 3)
    S.Advance(15)
    T.eq(S.Stored(9), 50, "stored")
    T.eq(S.Tab(9), 50, "in the Currency tab")
    local gains = S.Take("WN_CURRENCY_GAINED")
    T.eq(#gains, 1, "one gain message, none for a currency the panel does not list")
    T.eq(gains[1] and gains[1][2].gainAmount, 50, "with the whole gain")
    S.Advance(100)
    S.listScanned = nil
    S.Change(11, 3)
    S.Advance(15)
    T.eq(S.listScanned, nil, "an unlisted currency is asked for once")
end)

T.phase("Phase 9b: hidden currencies do not cause list scans again and again", function()
    local defs = { [7] = {}, [11] = { hidden = true }, [12] = { hidden = true }, [13] = { hidden = true } }
    local held = { [ME] = { [7] = { q = 1 } }, [ALT] = { [7] = { q = 1 } } }
    local S = Session(defs, held, Characters(ME, ALT))
    S.listScanned = nil
    S.Change(11, 0)
    S.Advance(100)
    T.eq(S.listScanned, nil, "an event without a gain asks for no scan")
    S.Change(11, 3)
    S.Advance(100)
    T.eq(S.listScanned, true, "a gain asks once")

    local again = Relog(S)
    again.Login()
    again.Advance(3)
    again.Change(11, 1)
    again.Advance(20)
    again.Change(11, 1)
    again.Advance(100)
    T.eq(again.listScanned, nil, "the next session knows the answer")
    again.Change(11, 1)
    again.WN:FlushCurrencyCacheOnLogout()
    local third = Relog(again)
    third.Login()
    third.Advance(20)
    T.eq(third.listScanned, nil, "an event at logout does not make the next login scan")

    third.Change(12, 1)
    third.WN:FlushCurrencyCacheOnLogout()
    local alt = Relog(third, ALT)
    alt.Login()
    alt.Advance(20)
    alt.WN:FlushCurrencyCacheOnLogout()
    local fourth = Relog(alt, ME)
    fourth.Login()
    fourth.Advance(20)
    T.eq(fourth.listScanned, true, "one asked for at logout is settled by that character's next scan")
    fourth.listScanned = nil
    fourth.Change(12, 1)
    fourth.Advance(100)
    T.eq(fourth.listScanned, nil, "and then known")

    local patched = Relog(fourth)
    patched.build = "71999"
    patched.Login()
    patched.Advance(20)
    patched.listScanned = nil
    defs[11].hidden = nil
    patched.Change(11, 5)
    patched.Advance(100)
    T.eq(patched.listScanned, true, "a new client build asks again")
    T.eq(patched.Tab(11), held[ME][11].q, "and shows a currency that is listed by now")
end)

T.phase("Phase 9c: the gain waits for the retry of an incomplete scan", function()
    local S = Session({ [7] = {}, [9] = {} }, { [ME] = { [7] = { q = 1 } } })
    local merge, placed = S.ns.CurrencyTree.CollectPlaced, 0
    S.ns.CurrencyTree.CollectPlaced = function(...)
        placed = placed + 1
        S.Data().visibleCurrencyIDs[9] = placed > 1 or nil -- the first pass missed the row
        return placed > 1 and merge(...) or {}
    end
    S.Change(9, 25)
    S.Advance(20)
    local gains = S.Take("WN_CURRENCY_GAINED")
    T.eq(gains[1] and gains[1][2].gainAmount, 25, "announced after the retry")
end)

T.phase("Phase 10: weekly earned is not progress towards a held cap", function()
    local S = Session({ [3356] = { max = 1000, wk = 250 } }, { [ME] = { [3356] = { q = 1000, w = 100 } } })
    S.Advance(10)
    local line = S.ns.UI_FormatSeasonProgressShiftAware
    local first = line(S.WN:GetCurrencyData(3356), true)
    local again = line(S.WN:GetCurrencyData(3356), true)
    T.eq(first, again, "first draw and redraw agree")
    T.eq(Env.Plain(first):find("100 /", 1, true), nil, "without the weekly amount")
    local cell = S.ns.Utilities.FormatCurrencySeasonProgressLine(S.WN:GetCurrencyData(3356))
    T.eq(cell:find("ffff5959", 1, true) ~= nil, true, "in the capped color")
end)

T.phase("Phase 11: weekly cap without a held cap", function()
    local S = Session({ [3216] = { wk = 100 } }, { [ME] = { [3216] = { q = 100, w = 0 } } })
    S.Advance(10)
    local text = S.ns.UI_FormatSeasonProgressShiftAware(S.WN:GetCurrencyData(3216), true)
    T.eq(text:find("ffff6b6b", 1, true), nil, "100 held with 0 earned is not capped")
    local cell = S.ns.Utilities.FormatCurrencySeasonProgressLine(S.WN:GetCurrencyData(3216))
    T.eq(Env.Plain(cell), "100 \194\183 0 / 100", "held, then earned this week against the weekly cap")
end)

T.phase("Phase 12: a cap raised in the session", function()
    local S = Session({ [3445] = { max = 1900, total = true } },
        { [ME] = { [3445] = { q = 5, te = 1900 } }, [ALT] = {} }, Characters(ME, ALT))
    S.Data().currencies[ALT] = { [3445] = 7 }
    S.WN:GetCurrencyData(3445)
    S.defs[3445].max = 2000
    S.Advance(10)
    T.eq(S.WN:GetCurrencyData(3445).seasonMax, 2000, "live row")
    T.eq(S.WN:GetCurrencyData(3445).seasonMax, 2000, "redraw")
    T.eq(S.WN:GetCurrencyData(3445, ALT).seasonMax, 2000, "other character")
end)

T.done("Currency live amounts suite")
