#!/usr/bin/env lua
--[[
    Regression test: every exported profession reading has the time it was really read.

    The companion marks a reading as outdated when its time is older than the last play, and treats a
    missing value as unknown. So a time moves only after a successful reading, an unreadable value
    keeps the old value with its old time, and a count that was never read is absent instead of 0.

    Loads the shipped ProfessionService*.lua and ExportService.lua under wow_stub.lua, fires the game's
    own events and runs Core.lua's OnPlayerLogout. API shapes: Blizzard_APIDocumentationGenerated,
    live 12.1.7.71586 (2026-12-23).
]]

local passed, failed = 0, 0
local function assert_eq(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

local SCRIPT_DIR = ".github/scripts"
local ROOT = os.getenv("WN_ROOT") or "."
local stub = dofile(SCRIPT_DIR .. "/wow_stub.lua")

local KEY = "Player-01"
local SL, BASE, CONC, CATCHUP = 2918, 197, 9001, 3190 -- Midnight Tailoring
local PROF_TAILORING = 8
local TAB = 700
local RECIPE_A, RECIPE_B = 501, 502
local WEEK = 7 * 86400
local RESET = 1791950400            -- 2026-10-14 04:00:00 UTC
local SECRET = {}
local now = RESET + 2 * 86400

time = function() return math.floor(now) end
GetServerTime = time
issecretvalue = function(v) return v == SECRET end
Enum = Enum or {}
Enum.CraftingOrderType = { Public = 0, Guild = 1, Personal = 2, Npc = 3 }
C_DateAndTime = { GetSecondsUntilWeeklyReset = function() return WEEK - (now - RESET) % WEEK end }

local game      -- what the client answers; set by Game()
local asked     -- names of the readings asked for during logout, nil outside it
local function Ask(name) if asked then asked[#asked + 1] = name end end

C_CurrencyInfo = { GetCurrencyInfo = function(id)
    if id == CONC then Ask("concentration") return game.conc end
    if id == CATCHUP then return game.catchup end
end }
C_ProfSpecs = {
    GetConfigIDForSkillLine = function(sl) Ask("knowledge") return sl == SL and 1 or nil end,
    GetSpecTabIDsForSkillLine = function() return { TAB } end,
    GetTabInfo = function() return { name = "Tab", rootNodeID = 10 } end,
    GetStateForTab = function() return 1 end,
    GetSpendCurrencyForPath = function() return 77 end,
}
C_Traits = { GetTreeCurrencyInfo = function()
    return { { traitCurrencyID = 77, quantity = game.unspent, spent = game.spent, maxQuantity = 200 } }
end }
C_QuestLog = {
    IsQuestFlaggedCompleted = function(id) return game.flag(id) end,
    IsComplete = function() return false end,
    ReadyForTurnIn = function() return nil end,
}
GetProfessions = function() return 1 end
GetProfessionInfo = function() return "Tailoring", 1, 100, 100, 0, 0, BASE end
C_TradeSkillUI = {
    IsTradeSkillReady = function() return game.window end,
    IsTradeSkillLinked = function() return game.foreign == "linked" end,
    IsTradeSkillGuild = function() return game.foreign == "guild" end,
    IsTradeSkillGuildMember = function() return game.foreign == "guildMember" end,
    IsNPCCrafting = function() return game.foreign == "npc" end,
    GetProfessionChildSkillLineID = function() return game.window and SL or 0 end,
    GetBaseProfessionInfo = function() return { profession = PROF_TAILORING, professionName = "Tailoring" } end,
    GetConcentrationCurrencyID = function(sl) return sl == SL and CONC or 0 end,
    GetProfessionInfoBySkillLineID = function(sl)
        if sl ~= SL then return nil end
        return { professionID = SL, professionName = "Midnight Tailoring", parentProfessionName = "Tailoring",
            skillLevel = 50, maxSkillLevel = 100 }
    end,
    GetProfessionInfoByRecipeID = function() return { professionID = SL } end,
    GetAllRecipeIDs = function() return game.recipes end,
    GetRecipeInfo = function(id) return { name = "Recipe " .. id, icon = 1 } end,
    GetRecipeCooldown = function(id)
        Ask("cooldowns")
        local cd = game.cooldowns[id]
        if cd == "error" then error("not ready") end
        return cd, false, 0, 0
    end,
}
C_CraftingOrders = { GetPersonalOrdersInfo = function() Ask("orders") return game.personalOrders end }

local ns, WarbandNexus, Fire

local function ReadFile(rel)
    local fh = io.open(ROOT .. "/" .. rel, "rb")
    if not fh then return nil end
    local src = fh:read("*a")
    fh:close()
    return (src:gsub("^\239\187\191", ""))
end

local function LoadFile(rel, optional)
    local src = ReadFile(rel)
    if not src and optional then return end
    assert(loadstring(assert(src, "missing file: " .. rel), "@" .. rel))("WarbandNexus", ns)
end

local function Game()
    game = {
        window = false, foreign = nil,
        conc = { quantity = 400, maxQuantity = 1000, rechargingCycleDurationMS = 345600, rechargingAmountPerCycle = 1 },
        catchup = { quantity = 5, maxQuantity = 50 },
        unspent = 3, spent = 40,
        flag = function() return false end,
        recipes = { RECIPE_A, RECIPE_B }, cooldowns = {},
        personalOrders = { { profession = PROF_TAILORING, numPersonalOrders = 2, professionName = "Tailoring" } },
    }
end

local function Pass(seconds)
    for _ = 1, seconds do
        now = now + 1
        stub.Advance(1)
    end
end

-- A login or /reload on a character whose saved row is `row`.
local function StartSession(row)
    Pass(10)                                  -- timers of the session before are over
    local handlers = {}
    local function Register(self, event, fn)
        handlers[event] = handlers[event] or {}
        handlers[event][self] = fn
    end
    WarbandNexus = {
        db = { global = { characters = { [KEY] = row } }, profile = {}, char = {} },
        RegisterEvent = Register, RegisterMessage = Register, SendMessage = function() end, Print = function() end,
        ResetStorageTreeExpandState = function() end,
        ExportCompanionSnapshotOnLogout = function() end,
    }
    ns = {
        WarbandNexus = WarbandNexus,
        CharDisplayName = function(row, key) return row.name or key end,
        DebugPrint = function() end, DebugVerbosePrint = function() end, IsDebugModeEnabled = function() return false end,
        CharacterService = { IsCharacterTracked = function() return true end, ResolveCharactersTableKey = function() return KEY end },
        Utilities = {
            IsModuleEnabled = function(_, mod) return mod == "professions" end,
            GetCharacterStorageKey = function() return KEY end, GetCharacterKey = function() return KEY end,
        },
    }
    Fire = function(event, ...)
        for _, fn in pairs(handlers[event] or {}) do if type(fn) == "function" then fn(event, ...) end end
        stub.Fire(event, ...)
    end
    LoadFile("Modules/Constants.lua")
    LoadFile("Modules/DataFreshness.lua")
    LoadFile("Modules/CharacterSystemsService.lua")
    LoadFile("Modules/ProfessionService.lua")
    LoadFile("Modules/ProfessionService_Readings.lua", true)
    LoadFile("Modules/ProfessionService_Cooldowns.lua", true)
    LoadFile("Modules/ProfessionService_Orders.lua", true)
    LoadFile("Modules/ProfessionService_WeeklyKnowledge.lua")
    LoadFile("Modules/ProfessionService_Login.lua")
    LoadFile("Modules/ProfessionService_Queries.lua")
    LoadFile("Modules/ExportService.lua")
    LoadFile("Modules/ExportService_Readings.lua")
    local body = ReadFile("Core.lua"):match("(function WarbandNexus:OnPlayerLogout%(.-\nend)\n")
    assert(loadstring("local WarbandNexus, ns = ...\n" .. body, "@Core.lua"))(WarbandNexus, ns)
    -- The login timers of Core.lua, in its order.
    WarbandNexus:CollectConcentrationOnLogin()
    WarbandNexus:CollectMidnightKnowledgeOnLogin()
    WarbandNexus:CollectExpansionProfessionsOnLogin()
    WarbandNexus:CollectKnowledgeOnLogin()
end

local function NewRow() return { professions = { [1] = { name = "Tailoring", skillLine = BASE } } } end

---The skill line as the export sends it.
local function Exported()
    local out = ns.ExportService.BuildProfessions(WarbandNexus.db.global.characters[KEY])
    for i = 1, #(out and out.skill_lines or {}) do
        if out.skill_lines[i].skill_line_id == SL then return out.skill_lines[i], out end
    end
    return {}, out or {}
end

local function Logout()
    asked = {}
    WarbandNexus:OnPlayerLogout()
    local names = table.concat(asked, ",")
    asked = nil
    return Exported(), names
end

local function OpenWindow(foreign)
    game.window, game.foreign = true, foreign
    WarbandNexus:OnTradeSkillShow()
    Pass(5)
end

print("Phase 1: concentration is read at every login, without the profession window")
do
    Game()
    StartSession(NewRow())
    local e = Exported()
    assert_eq(e.conc_current, 400, "a character that never opened the window has its concentration")
    assert_eq(e.conc_measured_at, time(), "with the time of the reading")
    assert_eq(e.conc_cycle_ms, 345600, "with the game's cycle")
    assert_eq(e.conc_per_cycle, 1, "with the game's points per cycle")

    local row = WarbandNexus.db.global.characters[KEY]
    game.conc.quantity = 100
    Pass(1000)
    StartSession(row)
    game.conc.quantity = 150
    Pass(1000)
    StartSession(row)
    assert_eq(Exported().conc_current, 150, "a row that is already saved is read again")
    game.conc.quantity = 100
    Pass(1000)
    StartSession(row)
    e = Exported()
    assert_eq(e.conc_current, 100, "saved data does not skip the next login's reading")
    assert_eq(e.conc_measured_at, time(), "and the time is new")

    local at = time()
    for _, bad in ipairs({ { quantity = SECRET, maxQuantity = 1000 }, { quantity = 0, maxQuantity = 0 }, false }) do
        game.conc = bad or nil
        Pass(100)
        StartSession(row)
        e = Exported()
        assert_eq(e.conc_current == 100 and e.conc_measured_at == at, true, "an unreadable currency keeps the value and its time")
    end
end

print("Phase 2: a change is read once the client has settled")
do
    Game()
    StartSession(NewRow())
    local at = time()
    Pass(100)
    Fire("CURRENCY_DISPLAY_UPDATE", CONC, 250, -150)
    WarbandNexus:CollectConcentrationOnLogin()       -- would still read the amount before the change
    assert_eq(Exported().conc_measured_at, at, "a read right after the event does not date the old amount")
    game.conc.quantity = 250
    Pass(3)
    local e = Exported()
    assert_eq(e.conc_current, 250, "the new amount is stored")
    assert_eq((e.conc_measured_at or 0) > at, true, "with its own time")

    Pass(100)
    Fire("TRADE_SKILL_ITEM_CRAFTED_RESULT", { concentrationSpent = 50 })
    game.conc.quantity = 200
    Pass(3)
    assert_eq(Exported().conc_current, 200, "a craft has the concentration read again")
end

print("Phase 3: one forecast, at the game's recharge rate")
do
    local estimate = function(entry) return WarbandNexus:GetEstimatedConcentration(entry) end
    assert_eq(estimate({ current = 0, max = 1000, lastUpdate = time() - 3456 }), 10, "10 points in 3,456 s without the game's rate")
    assert_eq(estimate({ current = 0, max = 1000, lastUpdate = time() - 3456, cycleMs = 172800, perCycle = 1 }), 20, "a faster game rate counts faster")
    assert_eq(estimate({ current = 0, max = 1000, lastUpdate = time() - 96 * 3600 }), 1000, "full after 96 hours")
    WarbandNexus.db.global.characters.Alt = { name = "Alt", concentration = {
        [SL] = { current = 990, max = 1000, currencyID = CONC, professionName = "Tailoring", lastUpdate = time(), cycleMs = 172800, perCycle = 1 } } }
    assert_eq(WarbandNexus:GetProjectedConcentration("Alt", SL).secondsToCap, 1728, "time to the cap uses the same rate")
    local queued
    for _, q in ipairs(WarbandNexus:GetConcentrationQueue()) do if q.charKey == "Alt" then queued = q.secondsToCap end end
    assert_eq(queued, 1728, "the queue uses the same rate")
end

print("Phase 4: logout")
do
    Game()
    StartSession(NewRow())
    Pass(3456)
    local e, names = Logout()
    assert_eq(names, "", "logout reads none of the timed values")
    assert_eq(e.conc_measured_at, time(), "unchanged concentration has the logout's time")
    assert_eq(e.conc_current, 410, "and the points it recharged until then")
    assert_eq(e.kp_measured_at, time(), "unchanged knowledge has the logout's time")
    assert_eq(e.weekly_measured_at ~= nil and e.weekly_measured_at < time(), true, "weekly sources keep the time of their reading")

    Game()
    StartSession(NewRow())
    Pass(100)
    Fire("CURRENCY_DISPLAY_UPDATE", nil)
    Fire("TRAIT_TREE_CURRENCY_INFO_UPDATED", TAB)
    e = Logout()
    assert_eq(e.conc_measured_at, time() - 100, "a possible change before logout keeps the concentration's time")
    assert_eq(e.kp_measured_at, time() - 100, "a possible change before logout keeps the knowledge's time")

    Game()
    game.conc.rechargingCycleDurationMS, game.conc.rechargingAmountPerCycle = 0, 0
    StartSession(NewRow())
    Pass(100)
    assert_eq(Logout().conc_measured_at, time() - 100, "without the game's rate the amount is not confirmed")

    Game()
    StartSession(NewRow())
    local row = WarbandNexus.db.global.characters[KEY]
    game.conc, game.unspent = nil, SECRET
    Pass(100)
    StartSession(row)
    Pass(100)
    e = Logout()
    assert_eq((e.conc_measured_at or now) < time() - 100 and (e.kp_measured_at or now) < time() - 100, true, "nothing read in this session: nothing confirmed")
end

print("Phase 5: knowledge")
do
    Game()
    StartSession(NewRow())
    local e = Exported()
    assert_eq(e.kp_unspent == 3 and e.kp_measured_at == time(), true, "read with its time")
    local row, at = WarbandNexus.db.global.characters[KEY], time()
    game.unspent = SECRET
    Pass(100)
    StartSession(row)
    e = Exported()
    assert_eq(e.kp_unspent == 3 and e.kp_measured_at == at, true, "unreadable points keep the value and its time")
    game.unspent = 7
    StartSession(row)
    assert_eq(Exported().kp_unspent, 7, "saved data does not skip the current expansion's reading")
    game.unspent = 9
    Fire("TRAIT_TREE_CURRENCY_INFO_UPDATED", TAB)
    Pass(3)
    assert_eq(Exported().kp_unspent, 9, "new points are read after their event")
end

print("Phase 6: weekly sources")
do
    Game()
    StartSession(NewRow())
    local at = time()
    assert_eq(Exported().weekly_measured_at, at, "all quests read: dated")
    for _, unread in ipairs({ function() return SECRET end, function() return nil end, function() error("x") end }) do
        game.flag = unread
        Pass(100)
        WarbandNexus:RefreshCurrentCharacterKnowledgeProgress(true)
        assert_eq(Exported().weekly_measured_at, at, "an unread quest does not move the time")
    end
    game.flag = function() return false end
    game.catchup = nil
    WarbandNexus:RefreshCurrentCharacterKnowledgeProgress(true)
    assert_eq(Exported().weekly_measured_at, at, "an unread catch-up currency does not move the time")
    game.catchup = { quantity = 5, maxQuantity = 50 }
    WarbandNexus:RefreshCurrentCharacterKnowledgeProgress(true)
    assert_eq(Exported().weekly_measured_at, time(), "a full reading does")
end

print("Phase 7: crafting orders")
do
    Game()
    game.personalOrders = nil
    StartSession(NewRow())
    OpenWindow()
    local e = Exported()
    assert_eq(e.orders_personal == nil and e.orders_guild == nil and e.orders_measured_at == nil, true, "nothing read: nothing sent")
    game.personalOrders = {}
    WarbandNexus:OnCraftingOrdersOrderCount(Enum.CraftingOrderType.Public, 9)
    assert_eq(Exported().orders_personal, nil, "a list without the profession is not 0 before the counts arrived")
    Fire("CRAFTINGORDERS_UPDATE_PERSONAL_ORDER_COUNTS")
    e = Exported()
    assert_eq(e.orders_personal, 0, "it is 0 after they arrived")
    assert_eq(e.orders_guild, nil, "the guild count stays unread")
    assert_eq(e.orders_measured_at, time(), "the time is the personal reading")
    assert_eq(e.orders_public, nil, "public orders are not sent")
    local personalAt = time()
    game.personalOrders = nil
    Pass(50)
    WarbandNexus:OnCraftingOrdersOrderCount(Enum.CraftingOrderType.Guild, 4)
    e = Exported()
    assert_eq(e.orders_guild, 4, "the guild count is stored")
    assert_eq(e.orders_measured_at, personalAt, "two counts carry the older time")
    WarbandNexus:OnCraftingOrdersOrderCount(Enum.CraftingOrderType.Guild, SECRET)
    assert_eq(Exported().orders_guild, 4, "a secret count is ignored")
end

print("Phase 8: cooldowns")
do
    Game()
    StartSession(NewRow())
    OpenWindow()
    local e, out = Exported()
    local at = e.cooldowns_measured_at
    assert_eq(at ~= nil and #out.cooldowns == 0, true, "a line without cooldowns is a dated answer")

    game.cooldowns[RECIPE_A] = 1000                       -- RECIPE_A is known from now on
    Pass(3700)
    WarbandNexus:OnTradeSkillDataSourceChanged()
    Pass(5)
    Pass(100)
    Fire("TRADE_SKILL_CRAFT_BEGIN", RECIPE_B)
    assert_eq(Exported().cooldowns_measured_at, nil, "a craft drops the time at once")
    WarbandNexus:OnTradeSkillDataSourceChanged()
    Pass(2)
    assert_eq(Exported().cooldowns_measured_at, nil, "a read during the cast does not date it")
    game.cooldowns[RECIPE_B] = 5000
    Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", RECIPE_B)
    Fire("TRADE_SKILL_ITEM_CRAFTED_RESULT", {})
    Pass(3)
    e, out = Exported()
    local ends
    for i = 1, #out.cooldowns do if out.cooldowns[i].recipe_id == RECIPE_B then ends = out.cooldowns[i].ends_at end end
    assert_eq(ends ~= nil and ends > time(), true, "the crafted recipe is read, though never seen on cooldown")
    assert_eq(e.cooldowns_measured_at ~= nil and e.cooldowns_measured_at > time() - 3, true, "and the reading is dated")

    Fire("TRADE_SKILL_CRAFT_BEGIN", RECIPE_B)
    Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", RECIPE_B)
    game.window = false
    Pass(5)
    assert_eq(Logout().cooldowns_measured_at, nil, "window closed after a craft: no reading covers it")

    Game()
    game.cooldowns[RECIPE_A] = "error"
    StartSession(NewRow())
    OpenWindow()
    assert_eq(Exported().cooldowns_measured_at, nil, "an unreadable recipe leaves the line undated")
end

print("Phase 9: a window that is not this character's own records nothing")
do
    for _, kind in ipairs({ "linked", "guild", "guildMember", "npc" }) do
        Game()
        StartSession(NewRow())
        Pass(100)
        game.unspent, game.cooldowns[RECIPE_A] = 99, 1000
        OpenWindow(kind)
        WarbandNexus:OnCraftingOrdersOrderCount(Enum.CraftingOrderType.Guild, 4)
        local e, out = Exported()
        assert_eq(e.kp_unspent == 3 and #out.cooldowns == 0 and e.cooldowns_measured_at == nil
            and e.orders_personal == nil and e.orders_guild == nil, true, "nothing from a " .. kind .. " window")
    end
end

print("Phase 10: data saved by an older version")
do
    Game()
    StartSession(NewRow())
    WarbandNexus.db.global.characters[KEY] = {
        professions = { [1] = { name = "Tailoring", skillLine = BASE } },
        professionData = { bySkillLine = { [SL] = { weeklyKnowledge = { treatise = { current = 1, total = 1 }, lastUpdate = 5 } } } },
        concentration = { [SL] = { current = 7, max = 1000, currencyID = CONC, lastUpdate = 100 } },
        craftingOrders = { [SL] = { personalCount = 0, guildCount = 3, publicCount = 0, lastUpdate = 100 } },
        professionCooldowns = { [SL] = { [RECIPE_A] = { cooldownEnd = 200, duration = 100, charges = 0, maxCharges = 1, lastUpdate = 100 } } },
    }
    local ok, e, out = pcall(Exported)
    assert_eq(ok, true, "it exports")
    assert_eq(e.conc_current == 7 and e.conc_measured_at == 100 and e.conc_cycle_ms == nil, true, "concentration with its old time, no rate")
    assert_eq(e.orders_personal == nil and e.orders_guild == 3 and e.orders_measured_at == nil, true, "an undated 0 is unknown, an undated count is sent")
    assert_eq(e.weekly_measured_at == nil and e.cooldowns_measured_at == nil, true, "no times are made up")
    assert_eq(#out.cooldowns, 1, "cooldown rows are still sent")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers " .. tostring(stub.errors[1] or ""))

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("Profession readings suite failed with " .. failed .. " failure(s).")
end
print("Profession readings suite: ALL TESTS PASSED.")
