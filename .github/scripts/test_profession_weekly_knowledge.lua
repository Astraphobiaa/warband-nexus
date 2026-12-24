#!/usr/bin/env lua
--[[
    Warband Nexus - Unit Test: Profession Weekly Knowledge & Treatise Matrix
    Target: Midnight 12.1.0 (## Interface: 120100)

    Validates:
    1. CharacterHasMidnightSkillLine correctly resolves for alts having only charData.professions
    2. Consuming an Inscription/Alchemy/Engineering treatise updates weekly knowledge to 1 / 1
    3. QUEST_LOG_UPDATE and TRAIT_TREE_CURRENCY_INFO_UPDATED event triggers refresh knowledge
    4. Logout flush persists weekly knowledge without delay
    5. PUI.GetSkillLineIDForFilter resolves Midnight skill lines with or without professionExpansions
    6. Recurring keys reset on weekly reset while one-time uniques persist
    7. Logout teardown (every quest reads not-completed) does not wipe same-week progress
    8. Recurring counters still drop to 0 once the stored value predates the weekly reset
]]

-- Helpers shipped modules call at load / paint time (Utilities, SharedWidgets_Theme) that a
-- hand-built ns does not carry. Real definitions win when a test loads those files.
local function StubSharedNs(ns)
    ns.UI_HEX = ns.UI_HEX or setmetatable({}, { __index = function() return "|cffffffff" end })
    ns.CharDisplayName = ns.CharDisplayName or function(c, fallback) return (c and c.name) or fallback end
    ns.L_GameType = ns.L_GameType or function(key, fallback) local L = ns.L; return (L and L[key]) or fallback end
    ns.UI_GetSemanticGreenColor = ns.UI_GetSemanticGreenColor or function() return 0.3, 0.9, 0.3, 1 end
end

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

local function assert_true(cond, msg)
    assert_eq(not not cond, true, msg)
end

local SCRIPT_DIR = ".github/scripts"
local ROOT = os.getenv("WN_ROOT") or "."

-- Load stub environment
local stub = dofile(SCRIPT_DIR .. "/wow_stub.lua")
table.wipe = _G.wipe or function(t) for k in pairs(t) do t[k] = nil end return t end

local ns = {}
StubSharedNs(ns)
local WarbandNexus = {}
ns.WarbandNexus = WarbandNexus

-- Mock AceDB
WarbandNexus.db = {
    profile = {
        themeMode = "dark",
        modulesEnabled = { professions = true },
    },
    global = {
        characters = {},
    },
    char = {},
}

local emittedMessages = {}
WarbandNexus.RegisterMessage = function(self, tbl, msg, handler) end
WarbandNexus.SendMessage = function(self, msg, ...)
    table.insert(emittedMessages, { msg = msg, args = { ... } })
end
WarbandNexus.RegisterEvent = function(...) end
WarbandNexus.Print = function(...) end
WarbandNexus.Debug = function(...) end

ns.DebugPrint = function() end
ns.DebugVerbosePrint = function() end
ns.IsDebugModeEnabled = function() return false end
ns.Profiler = { enabled = false, CAT = { SVC = "svc" }, Start = function() end, Stop = function() end, SliceLabel = function() return "" end }
ns.Utilities = {
    GetCharacterStorageKey = function() return "Player-01" end,
    GetCharacterKey = function() return "Player-01" end,
    IsModuleEnabled = function(_, mod) return mod == "professions" end,
}
ns.CharacterService = {
    IsCharacterTracked = function() return true end,
    ResolveCharactersTableKey = function() return "Player-01" end,
}

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk, err = loadstring(src, "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

LoadFile("Locales/enUS.lua")
ns.L = ns.LOCALES and ns.LOCALES.enUS
LoadFile("Modules/Constants.lua")
LoadFile("Modules/CharacterSystemsService.lua")
LoadFile("Modules/ProfessionService.lua")
LoadFile("Modules/ProfessionService_Readings.lua")
LoadFile("Modules/ProfessionService_Cooldowns.lua")
LoadFile("Modules/ProfessionService_Orders.lua")
LoadFile("Modules/ProfessionService_WeeklyKnowledge.lua")
LoadFile("Modules/ProfessionService_Login.lua")
LoadFile("Modules/ProfessionService_Queries.lua")
LoadFile("Modules/UI/ProfessionsUI.lua")

print("Phase 1: Alt Character Profession Recognition Without Open Window")
do
    local charKey = "Player-01"
    local charData = {
        name = "AltHero",
        professions = {
            [1] = { name = "Alchemy", skillLine = 171, rank = 100, maxRank = 100 },
            [2] = { name = "Inscription", skillLine = 773, rank = 100, maxRank = 100 },
        },
        professionData = { bySkillLine = {} },
        discoveredSkillLines = {},
    }
    WarbandNexus.db.global.characters[charKey] = charData

    -- Refresh knowledge progress
    local refreshed = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(refreshed, nil, "initial knowledge is unpopulated before scan")

    -- Call refresh
    WarbandNexus:RefreshCurrentCharacterKnowledgeProgress()

    local alchKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_true(type(alchKnowledge) == "table", "Alchemy 2906 knowledge bucket initialized")
    assert_eq(alchKnowledge.treatise and alchKnowledge.treatise.total, 1, "Alchemy treatise total is 1")
    assert_eq(alchKnowledge.treatise and alchKnowledge.treatise.current, 0, "Alchemy treatise initially 0")

    local inscKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2913)
    assert_true(type(inscKnowledge) == "table", "Inscription 2913 knowledge bucket initialized")
    assert_eq(inscKnowledge.treatise and inscKnowledge.treatise.total, 1, "Inscription treatise total is 1")
    assert_eq(inscKnowledge.treatise and inscKnowledge.treatise.current, 0, "Inscription treatise initially 0")

    -- Tailoring (2918) should NOT be initialized for this character
    local tailKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2918)
    assert_eq(tailKnowledge, nil, "Tailoring 2918 not initialized for non-tailor")
end

print("Phase 2: Consuming a Treatise (Tratado) Updates to 1 / 1")
do
    local charKey = "Player-01"
    local charData = WarbandNexus.db.global.characters[charKey]

    -- Simulate using Thalassian Treatise on Inscription (Quest 95131)
    if stub.SetQuestCompleted then
        stub.SetQuestCompleted(95131, true)
    else
        _G.C_QuestLog.completedQuests[95131] = true
    end

    -- Trigger progress change immediately
    WarbandNexus:OnProfessionQuestProgressChanged(true)

    local inscKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2913)
    assert_eq(inscKnowledge.treatise.current, 1, "Inscription treatise updated to 1 / 1 after use")
    assert_eq(inscKnowledge.treatise.total, 1, "Inscription treatise total remains 1")

    -- Alchemy treatise was NOT used, must stay 0 / 1
    local alchKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alchKnowledge.treatise.current, 0, "Alchemy treatise unaffected (stays 0 / 1)")

    -- Check message emission
    assert_true(#emittedMessages > 0, "E.PROFESSION_DATA_UPDATED emitted on treatise completion")

    -- 2026-10-22: weekly knowledge lives only in the skill-line bucket (no duplicate legacy mirror).
    local mirror = charData.professionWeeklyKnowledge
    assert_true(mirror == nil or mirror[2913] == nil, "no legacy mirror copy of the written skill line")
    assert_true(charData.professionData.bySkillLine[2913].weeklyKnowledge ~= nil, "bucket holds the weekly knowledge")
end

print("Phase 2b: Fold migration drops mirror rows that have a bucket, keeps the rest")
do
    local fh = assert(io.open((os.getenv("WN_ROOT") or ".") .. "/Modules/MigrationService.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    local body = src:match("(function MigrationService:MigrateFoldProfessionWeeklyMirrorV1%(db%).-\nend)\n")
    assert_true(body ~= nil, "fold migration defined")
    if body then
        local chunk = assert(loadstring("local MigrationService, DebugPrint = {}, function() end\n" .. body .. "\nreturn MigrationService"))
        local MS = chunk()
        local shared = { treatise = { current = 1, total = 1 } }
        local db = { global = { characters = {
            A = { professionData = { bySkillLine = { [2913] = { weeklyKnowledge = shared } } },
                  professionWeeklyKnowledge = { [2913] = shared, [2906] = { treatise = { current = 0, total = 1 } } } },
            B = { professionWeeklyKnowledge = { [2913] = shared } },
        } } }
        MS:MigrateFoldProfessionWeeklyMirrorV1(db)
        local A, B = db.global.characters.A, db.global.characters.B
        assert_true(A.professionWeeklyKnowledge and A.professionWeeklyKnowledge[2913] == nil, "mirror row with a bucket dropped")
        assert_true(A.professionWeeklyKnowledge and A.professionWeeklyKnowledge[2906] ~= nil, "mirror row without a bucket kept")
        assert_true(B.professionWeeklyKnowledge and B.professionWeeklyKnowledge[2913] ~= nil, "character without buckets keeps its rows")
        assert_true(db.global.foldProfessionWeeklyMirrorV1 == true, "migration stamped")
    end
end

print("Phase 3: Logout Flush Persists In-Flight Treatise Completion")
do
    local charKey = "Player-01"
    local charData = WarbandNexus.db.global.characters[charKey]

    -- Now use Alchemy treatise (Quest 95127) right before logout
    if stub.SetQuestCompleted then
        stub.SetQuestCompleted(95127, true)
    else
        _G.C_QuestLog.completedQuests[95127] = true
    end

    -- Call FlushProfessionOnLogout directly
    WarbandNexus:FlushProfessionOnLogout()

    local alchKnowledge = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alchKnowledge.treatise.current, 1, "Alchemy treatise saved synchronously on logout flush (1 / 1)")
end

print("Phase 4: ProfessionsUI SkillLine Resolution with Missing Expansions")
do
    local PUI = ns.ProfessionsUI
    local char = {
        professions = {
            [1] = { name = "Alchemy", skillLine = 171 },
            [2] = { name = "Inscription", skillLine = 773 },
        },
        professionExpansions = nil, -- empty / unpopulated expansions
    }

    local alchSlID = PUI.GetSkillLineIDForFilter(char, "Alchemy")
    assert_eq(alchSlID, 2906, "PUI resolves Alchemy to Midnight 2906 via base skillLine fallback")

    local inscSlID = PUI.GetSkillLineIDForFilter(char, "Inscription")
    assert_eq(inscSlID, 2913, "PUI resolves Inscription to Midnight 2913 via base skillLine fallback")
end

print("Phase 5: Weekly Reset Sanitization")
do
    local charKey = "Player-01"
    local charData = WarbandNexus.db.global.characters[charKey]

    -- Artificially age the lastUpdate timestamp beyond 7 days
    local wk = charData.professionData.bySkillLine[2913].weeklyKnowledge
    wk.lastUpdate = time() - (8 * 86400)
    wk.uniques = { current = 4, total = 8, source = "hardcoded_quest" }

    local sanitized = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2913)
    assert_eq(sanitized.treatise.current, 0, "Treatise (recurring) reset to 0 after weekly reset")
    assert_eq(sanitized.uniques.current, 4, "Uniques (one-time) preserved across weekly reset")
end

print("Phase 6: Logout Teardown Does Not Wipe Same-Week Progress")
do
    local charKey = "Player-01"
    local charData = WarbandNexus.db.global.characters[charKey]

    -- Two Alchemy uniques picked up this session (treatise 95127 already done in Phase 3).
    stub.SetQuestCompleted(89115, true)
    stub.SetQuestCompleted(89117, true)
    WarbandNexus:OnProfessionQuestProgressChanged(true)
    local alch = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alch.uniques.current, 2, "Alchemy uniques live count is 2 before logout")
    assert_eq(alch.treatise.current, 1, "Alchemy treatise live count is 1 before logout")

    -- PLAYER_LOGOUT teardown: the client reports every quest as not completed.
    local liveQuests = stub.world.completedQuests
    stub.world.completedQuests = {}
    WarbandNexus:FlushProfessionOnLogout()
    alch = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alch.treatise.current, 1, "Treatise survives logout teardown (stays 1 / 1)")
    assert_eq(alch.uniques.current, 2, "Uniques survive logout teardown (stay 2)")
    local insc = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2913)
    assert_eq(insc.treatise.current, 1, "Other profession's treatise survives logout teardown")
    stub.world.completedQuests = liveQuests
end

print("Phase 7: Recurring Counters Still Drop After A Weekly Reset")
do
    local charKey = "Player-01"
    local charData = WarbandNexus.db.global.characters[charKey]

    charData.professionData.bySkillLine[2906].weeklyKnowledge.lastUpdate = time() - (8 * 86400)
    local liveQuests = stub.world.completedQuests
    stub.world.completedQuests = { [89115] = true, [89117] = true }
    WarbandNexus:RefreshCurrentCharacterKnowledgeProgress(true)
    local alch = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alch.treatise.current, 0, "Treatise drops to 0 once the stored value is from last week")
    assert_eq(alch.uniques.current, 2, "Uniques keep their count across the reset")
    stub.world.completedQuests = liveQuests
end

-- Phases 8-10: PLAYER_LOGOUT teardown reads in the rest of the profession flush.
local profInfoBySkillLine = {}
local tradeSkillReady = false
local recipeCategoryName = "Midnight"
_G.C_TradeSkillUI = {
    GetProfessionInfoBySkillLineID = function(id) return profInfoBySkillLine[id] end,
    IsTradeSkillReady = function() return tradeSkillReady end,
    GetProfessionChildSkillLineID = function() return 2906 end,
    GetAllRecipeIDs = function() return { 501, 502 } end,
    -- 502 stays unlearned so recipe rows carry both learned states (2026-10-22 slim recipe rows).
    GetRecipeInfo = function(id) return { recipeID = id, name = "Recipe " .. id, categoryID = 900, learned = (id ~= 502), firstCraft = false } end,
    GetCategoryInfo = function() return { name = recipeCategoryName, parentCategoryID = 0 } end,
}

print("Phase 8: One unready expansion line does not publish 0/0 over saved skill")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    charData.discoveredSkillLines = {
        Alchemy = { { id = 2906, name = "Midnight Alchemy" }, { id = 2871, name = "Khaz Algar Alchemy" } },
    }
    charData.professionExpansions = {
        Alchemy = {
            { name = "Midnight Alchemy", skillLevel = 100, maxSkillLevel = 100, skillLineID = 2906 },
            { name = "Khaz Algar Alchemy", skillLevel = 100, maxSkillLevel = 100, skillLineID = 2871 },
        },
    }
    profInfoBySkillLine[2906] = { skillLevel = 0, maxSkillLevel = 0, professionName = "Midnight Alchemy" }
    profInfoBySkillLine[2871] = { skillLevel = 100, maxSkillLevel = 100, professionName = "Khaz Algar Alchemy" }

    WarbandNexus:FlushProfessionOnLogout()
    local list = charData.professionExpansions.Alchemy
    local midnight
    for i = 1, #list do if list[i].skillLineID == 2906 then midnight = list[i] end end
    assert_eq(#list, 2, "both expansion lines kept")
    assert_eq(midnight and midnight.maxSkillLevel, 100, "Midnight line keeps 100 max when it reads 0/0 at logout")
    assert_eq(midnight and midnight.skillLevel, 100, "Midnight line keeps 100 skill when it reads 0/0 at logout")
end

print("Phase 9: Unreadable catch-up currency keeps the saved catch-up entry")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    local wk = charData.professionData.bySkillLine[2906].weeklyKnowledge
    wk.catchUp = { current = 50, total = 200, source = "api_currency" }
    wk.lastUpdate = time()
    -- wow_stub: C_CurrencyInfo.GetCurrencyInfo returns nil (teardown / not loaded)
    WarbandNexus:FlushProfessionOnLogout()
    local alch = WarbandNexus:GetCharacterWeeklyKnowledge(charData, 2906)
    assert_eq(alch.catchUp.current, 50, "catch-up current kept when the currency reads nil")
    assert_eq(alch.catchUp.total, 200, "catch-up total kept when the currency reads nil")
end

print("Phase 10: Recipe summary is not replaced by an empty scan at logout")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    charData.recipes = charData.recipes or {}
    charData.recipes[2906] = {
        skillLineID = 2906, totalCount = 56, knownCount = 43,
        firstCraftDoneCount = 36, firstCraftTotalCount = 49,
    }
    recipeCategoryName = "Unloaded"          -- category data not ready: no Midnight recipes match
    tradeSkillReady = true
    WarbandNexus:OnTradeSkillListUpdate()    -- leaves a pending list update (0.5s debounce)
    WarbandNexus:FlushProfessionOnLogout()
    assert_eq(charData.recipes[2906].totalCount, 56, "recipe total kept after an empty logout scan")
    assert_eq(charData.recipes[2906].firstCraftDoneCount, 36, "first-craft progress kept after an empty logout scan")
    tradeSkillReady = false
end

print("Phase 11: Recipe summary counts Midnight recipes on a client with a translated expansion name")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    charData.recipes = {}
    recipeCategoryName = "Полночь"           -- ruRU-style category name: no English "Midnight"
    _G.C_TradeSkillUI.IsRecipeInSkillLine = function(recipeID, skillLineID) return skillLineID == 2906 end
    tradeSkillReady = true
    WarbandNexus:OnTradeSkillListUpdate()
    WarbandNexus:FlushProfessionOnLogout()
    local rec = charData.recipes[2906]
    assert_eq(rec and rec.totalCount, 2, "both recipes counted via IsRecipeInSkillLine")
    _G.C_TradeSkillUI.IsRecipeInSkillLine = nil
    tradeSkillReady = false
    recipeCategoryName = "Midnight"
end

print("Phase 11b: Recipe rows store no duplicates; crafter lookup derives learned recipes")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    charData.recipes = {}
    tradeSkillReady = true
    WarbandNexus:OnTradeSkillListUpdate()
    WarbandNexus:FlushProfessionOnLogout()
    tradeSkillReady = false
    local rec = charData.recipes[2906]
    assert_true(rec ~= nil and #rec.recipeList == 2, "scan stored both recipes in recipeList")
    assert_eq(rec and rec.knownCount, 1, "one learned recipe counted")
    assert_eq(rec and rec.knownRecipes, nil, "knownRecipes (copy of recipeList's learned rows) not stored")
    assert_eq(rec and rec.firstCraftCount, nil, "legacy firstCraftCount (copy of firstCraftDoneCount) not stored")
    local bucket = charData.professionData and charData.professionData.bySkillLine and charData.professionData.bySkillLine[2906]
    assert_eq(bucket and bucket.recipes, nil, "bucket.recipes counter copy not stored")
    local byID = {}
    for i = 1, #(rec and rec.recipeList or {}) do byID[rec.recipeList[i].recipeID] = rec.recipeList[i] end
    assert_eq(byID[501] and byID[501].learned, true, "learned recipe keeps learned = true")
    assert_true(byID[502] ~= nil and rawget(byID[502], "learned") == nil, "unlearned recipe stores no learned flag (not false)")

    local function crafterKeys(recipeID)
        return #WarbandNexus:GetCraftersForRecipe(recipeID)
    end
    assert_eq(crafterKeys(501), 1, "crafter lookup finds the learned recipe from recipeList")
    assert_eq(crafterKeys(502), 0, "crafter lookup skips the unlearned recipe")
    -- Profession window closed / trade skill API unavailable: everything shown comes from storage.
    local savedTS = _G.C_TradeSkillUI
    _G.C_TradeSkillUI = nil
    assert_eq(crafterKeys(501), 1, "crafter lookup works with no trade skill API (window closed)")
    assert_eq(rec.recipeList[1].name ~= nil and rec.recipeList[2].name ~= nil, true, "recipe names are stored, not looked up")
    assert_eq(rec.totalCount, 2, "recipe counts are stored, not looked up")
    _G.C_TradeSkillUI = savedTS
    -- A legacy row (knownRecipes only, no recipeList) still answers.
    charData.recipes[2907] = { skillLineID = 2907, professionName = "Legacy", knownRecipes = { [777] = true } }
    assert_eq(crafterKeys(777), 1, "legacy knownRecipes row still found")
    charData.recipes[2907] = nil
    -- Rescan replaces the list table: the derived set follows it.
    rec.recipeList = { { recipeID = 501, learned = false }, { recipeID = 502, learned = true } }
    assert_eq(crafterKeys(501), 0, "derived set rebuilt for a replaced recipeList (501 now unlearned)")
    assert_eq(crafterKeys(502), 1, "derived set rebuilt for a replaced recipeList (502 now learned)")
end

print("Phase 11c: Migration drops recipe duplicates only where they are derivable")
do
    local fh = assert(io.open((os.getenv("WN_ROOT") or ".") .. "/Modules/MigrationService.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    local body = src:match("(function MigrationService:MigrateDropRecipeDuplicatesV1%(db%).-\nend)\n")
    assert_true(body ~= nil, "MigrateDropRecipeDuplicatesV1 defined")
    if body then
        local MS = assert(loadstring("local MigrationService, DebugPrint = {}, function() end\n" .. body .. "\nreturn MigrationService"))()
        local db = { global = { characters = {
            A = {
                recipes = {
                    [2906] = { recipeList = { { recipeID = 1, learned = true } }, knownRecipes = { [1] = true },
                               firstCraftCount = 3, firstCraftDoneCount = 3, firstCraftTotalCount = 5 },
                    [2907] = { knownRecipes = { [9] = true }, firstCraftCount = 4 },   -- legacy: no list, old schema
                },
                professionData = { bySkillLine = { [2906] = { recipes = { totalCount = 1 }, weeklyKnowledge = {} } } },
            },
        } } }
        MS:MigrateDropRecipeDuplicatesV1(db)
        local A = db.global.characters.A
        assert_eq(A.recipes[2906].knownRecipes, nil, "knownRecipes dropped where recipeList holds it")
        assert_eq(A.recipes[2906].firstCraftCount, nil, "firstCraftCount dropped on a new-schema row")
        assert_eq(A.recipes[2906].firstCraftDoneCount, 3, "firstCraftDoneCount kept")
        assert_true(A.recipes[2907].knownRecipes ~= nil, "knownRecipes kept on a row without recipeList")
        assert_eq(A.recipes[2907].firstCraftCount, 4, "legacy firstCraftCount kept (weekly knowledge fallback reads it)")
        assert_eq(A.professionData.bySkillLine[2906].recipes, nil, "bucket.recipes dropped")
        assert_true(A.professionData.bySkillLine[2906].weeklyKnowledge ~= nil, "rest of the bucket kept")
        assert_eq(db.global.dropRecipeDuplicatesV1, true, "migration stamped")
    end
end

print("Phase 11d: Migration strips stored learned = false; Info window sort treats nil as unlearned")
do
    local fh = assert(io.open((os.getenv("WN_ROOT") or ".") .. "/Modules/MigrationService.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    local body = src:match("(function MigrationService:MigrateDropFalseRecipeLearnedV1%(db%).-\nend)\n")
    assert_true(body ~= nil, "MigrateDropFalseRecipeLearnedV1 defined")
    if body then
        local MS = assert(loadstring("local MigrationService, DebugPrint = {}, function() end\n" .. body .. "\nreturn MigrationService"))()
        local list = { { recipeID = 1, learned = true }, { recipeID = 2, learned = false }, { recipeID = 3 } }
        local db = { global = { characters = { A = { recipes = { [2906] = { recipeList = list } } } } } }
        MS:MigrateDropFalseRecipeLearnedV1(db)
        assert_eq(list[1].learned, true, "learned = true kept")
        assert_eq(rawget(list[2], "learned"), nil, "learned = false stripped")
        assert_eq(#list, 3, "no entry removed")
        assert_eq(db.global.dropFalseRecipeLearnedV1, true, "migration stamped")
    end

    -- Info window comparator: rows with learned = false (old) and nil (new) sort as the same group.
    local fh2 = assert(io.open((os.getenv("WN_ROOT") or ".") .. "/Modules/UI/ProfessionInfoWindow.lua", "rb"))
    local win = fh2:read("*a")
    fh2:close()
    local cmpSrc = win:match("table%.sort%(sorted, (function%(a, b%)\n.-\n%s+end)%)")
    assert_true(cmpSrc ~= nil, "Info window recipe comparator found")
    if cmpSrc then
        local cmp = assert(loadstring("local SafeLower = string.lower\nreturn " .. cmpSrc))()
        local rows = { { name = "b", learned = false }, { name = "a" }, { name = "c", learned = true }, { name = "d" } }
        table.sort(rows, cmp)
        assert_eq(rows[1].name, "c", "learned recipe sorts first")
        assert_eq(rows[2].name .. rows[3].name .. rows[4].name, "abd", "nil and false unlearned rows sort together by name")
    end
end

print("Phase 12: Login concentration refresh keeps stored values while currency data is not ready")
do
    local charData = WarbandNexus.db.global.characters["Player-01"]
    charData.concentration = { [2906] = { currencyID = 3000, current = 640, max = 1000, lastUpdate = 1234 } }
    local savedGCI = C_CurrencyInfo.GetCurrencyInfo
    C_CurrencyInfo.GetCurrencyInfo = function(id) if id == 3000 then return { quantity = 0, maxQuantity = 0 } end end
    WarbandNexus:CollectConcentrationOnLogin()
    local c = charData.concentration[2906]
    assert_eq(c.current, 640, "concentration current kept when maxQuantity reads 0")
    assert_eq(c.lastUpdate, 1234, "regeneration timestamp not reset by an unready read")
    C_CurrencyInfo.GetCurrencyInfo = savedGCI
end

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("Profession weekly knowledge suite failed with " .. failed .. " failure(s).")
else
    print("Profession weekly knowledge suite: ALL TESTS PASSED.")
end
