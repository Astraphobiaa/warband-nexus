#!/usr/bin/env lua
--[[
    Regression test: recipe cooldown state, and rows of professions and expansions that do not belong.

    - A recipe with charges left is ready (Blizzard_Professions.lua); an offline charge comes back once
      its time has passed, further ones only with the real recharge time.
    - The cooldown scan stores only recipes of the open skill line, and never the remaining seconds as
      the duration.
    - A dropped profession leaves no rows behind, and the concentration list holds one row per
      character and profession it still has.
]]
local T = dofile(".github/scripts/profession_test_env.lua")
local eq, phase = T.eq, T.phase
local ALCH = 2906

local function Row(extra)
    local row = extra or {}
    row.name = row.name or "T"
    row.professions = row.professions or { [1] = { name = "Test", skillLine = 171 } }
    return row
end

phase("Phase 1: PS.GetCooldownState", function()
    local _, ns = T.session({})
    local State = ns.ProfessionServiceShared.GetCooldownState
    local function show(info)
        local ready, charges, maxCharges, left = State(info, 1000)
        return table.concat({ tostring(ready), tostring(charges), tostring(maxCharges), tostring(left) }, " ")
    end
    eq(show({ cooldownEnd = 1500 }), "false nil nil 500", "on cooldown")
    eq(show({ cooldownEnd = 900 }), "true nil nil 0", "over")
    eq(show({ cooldownEnd = 1500, charges = 0, maxCharges = 0 }), "false nil nil 500", "0 of 0 charges is no charge recipe")
    eq(show({ cooldownEnd = 1500, charges = 9, maxCharges = 10 }), "true 9 10 500", "charges left: ready")
    eq(show({ cooldownEnd = 1500, charges = 0, maxCharges = 2 }), "false 0 2 500", "no charge left")
    eq(show({ cooldownEnd = 900, charges = 0, maxCharges = 2 }), "true 1 2 nil", "one charge is back, the next is unknown")
    eq(show({ cooldownEnd = 900, charges = 1, maxCharges = 2 }), "true 2 2 0", "full again")
    eq(show({ cooldownEnd = 900, charges = 0, maxCharges = 5, duration = 40 }), "true 3 5 20", "counted on with the real recharge time")
    eq(show({ cooldownEnd = 100, charges = 0, maxCharges = 5, duration = 40 }), "true 5 5 0", "never above the maximum")
end)

phase("Phase 2: cooldown scan", function()
    local row = Row({ professionCooldowns = { [ALCH] = { [430315] = { cooldownEnd = 1, lastUpdate = 1 } } }, cooldownRecipeIDs = { [ALCH] = { 430315 } } })
    local addon, ns = T.session({ [T.KEY] = row })
    local cooldowns = { [1230891] = { seconds = 500, charges = 1, maxCharges = 2 }, [430315] = { seconds = 900 }, [1230892] = { seconds = 300, isDay = true } }
    T.window(ALCH, { [1230891] = {}, [430315] = { line = 2871 }, [1230892] = {} }, cooldowns)
    ns.ProfessionServiceShared.CollectCooldownData()
    local rows = row.professionCooldowns[ALCH]
    eq(rows[430315], nil, "a War Within transmute is not stored under Midnight, an old one is removed")
    eq(#row.cooldownRecipeIDs[ALCH], 2, "nor kept for the next scan")
    eq(rows[1230891].cooldownEnd, T.now + 500, "the Midnight recipe is stored")
    eq(rows[1230891].duration, nil, "the remaining 500 s are not its duration")
    eq(rows[1230892].duration, 86400, "a daily cooldown takes a day")
    C_Spell = C_Spell or {}
    C_Spell.GetSpellCharges = function(id) return { currentCharges = 1, maxCharges = 2, cooldownDuration = id == 1230891 and 60480 or 0 } end
    ns.ProfessionServiceShared.CollectCooldownData()
    eq(rows[1230891].duration, 60480, "the game's charge time is stored when it gives one")
    C_Spell.GetSpellCharges = nil
    ns.ProfessionServiceShared.CollectCooldownData()
    eq(rows[1230891].duration, 60480, "and kept while it says nothing")
end)

phase("Phase 2b: a line without cooldowns is not scanned over and over", function()
    local row = Row()
    local _, ns = T.session({ [T.KEY] = row })
    local cooldowns, walks = {}, 0
    T.window(ALCH, { [1230891] = {}, [1230892] = {} }, cooldowns)
    local GetAll = C_TradeSkillUI.GetAllRecipeIDs
    C_TradeSkillUI.GetAllRecipeIDs = function() walks = walks + 1 return GetAll() end
    for _ = 1, 4 do ns.ProfessionServiceShared.CollectCooldownData() end
    eq(walks, 1, "four readings, one full scan")
    cooldowns[1230892] = { seconds = 300 }
    T.now = T.now + 86400
    ns.ProfessionServiceShared.CollectCooldownData()
    eq(row.professionCooldowns[ALCH][1230892] ~= nil, true, "the periodic full scan finds a new cooldown")
end)

phase("Phase 2c: a purged and relearned profession is scanned again", function()
    local row = Row()
    row.professionExpansions = { Test = { { skillLineID = ALCH } } }
    row.discoveredSkillLines = { Test = { { id = ALCH } } }
    local _, ns = T.session({ [T.KEY] = row })
    local PS = ns.ProfessionServiceShared
    T.window(ALCH, { [1230891] = {}, [1230892] = {} }, { [1230891] = { seconds = 50000 } })
    PS.CollectCooldownData()
    row.professions = {}
    PS.PurgeDroppedProfession(row, "Test")
    eq(row.professionCooldowns[ALCH], nil, "control: the rows are purged")
    row.professions = { [1] = { name = "Test", skillLine = 171 } }
    T.now = T.now + 300
    PS.CollectCooldownData()
    eq(row.professionCooldowns[ALCH][1230891] ~= nil, true, "the running cooldown is found within the hour")
end)

phase("Phase 2d: a craft that starts a shared cooldown reads the whole line once", function()
    local row = Row()
    local _, ns = T.session({ [T.KEY] = row })
    local PS = ns.ProfessionServiceShared
    local handlers = {}
    ns.WarbandNexus.RegisterEvent = function(_, event, fn) handlers[event] = fn end
    -- Same session, now with its events: the file registers them when it loads.
    assert(loadfile((os.getenv("WN_ROOT") or ".") .. "/Modules/ProfessionService_Cooldowns.lua"))("WarbandNexus", ns)
    local cooldowns, walks = {}, 0
    T.window(ALCH, { [1] = {}, [2] = {}, [3] = {} }, cooldowns)
    local GetAll = C_TradeSkillUI.GetAllRecipeIDs
    C_TradeSkillUI.GetAllRecipeIDs = function() walks = walks + 1 return GetAll() end
    PS.CollectCooldownData()
    local function Craft(recipeID)
        T.now = T.now + 60
        handlers.TRADE_SKILL_CRAFT_BEGIN(nil, recipeID)
        PS.CollectCooldownData() -- another collector runs during the craft
        cooldowns[1], cooldowns[2] = { seconds = 50000 }, { seconds = 50000 }
        PS.CollectCooldownData()
        handlers.TRADE_SKILL_ITEM_CRAFTED_RESULT()
        PS.CollectCooldownData() -- the client may still lag
        T.stub.Advance(3)
    end
    Craft(1)
    local rows = row.professionCooldowns[ALCH]
    eq(rows[1] ~= nil and rows[2] ~= nil, true, "the crafted recipe and the one that shares its cooldown")
    eq(row.professionData.bySkillLine[ALCH].cooldownsReadAt, T.now, "stamped by that reading")
    local after = walks
    Craft(1)
    Craft(2)
    eq(walks, after, "further crafts of known recipes scan nothing extra")
end)

local function TailorRow()
    return Row({
        professions = { [1] = { name = "Alchemy", skillLine = 171 }, [2] = { name = "Enchanting", skillLine = 333 } },
        professionExpansions = { Alchemy = {}, Enchanting = {}, Tailoring = {} },
        concentration = { [2918] = { professionName = "Tailoring", currencyID = 3, current = 1, max = 1000 },
            [2906] = { professionName = "Alchemy", currencyID = 1, current = 100, max = 1000 },
            [2871] = { professionName = "Alchemy", currencyID = 2, current = 1000, max = 1000 } },
        knowledgeData = { [2918] = { professionName = "Tailoring" }, [2906] = { professionName = "Alchemy" } },
        professionCooldowns = { [2918] = { [1] = {} }, [2906] = { [2] = {} } },
        cooldownRecipeIDs = { [2918] = { 1 }, [2906] = { 2 } },
        professionData = { bySkillLine = { [2918] = { knowledge = {}, weeklyKnowledge = { uniques = { current = 3, total = 10 } } } } },
    })
end

phase("Phase 3: concentration list", function()
    local characters = { Alt = TailorRow(), Unknown = Row({ professions = {}, name = "U",
        concentration = { [2871] = { professionName = "Alchemy", currencyID = 2, current = 7, max = 1000 } } }) }
    local addon = T.session(characters)
    local all = addon:GetAllConcentrationData()
    eq(all.Tailoring, nil, "a profession the character no longer has is not listed")
    local alt, unknown = {}, 0
    for _, e in ipairs(all.Alchemy or {}) do
        if e.charKey == "Alt" then alt[#alt + 1] = e.current else unknown = unknown + 1 end
    end
    eq(table.concat(alt, ","), "100", "one row per character: the Midnight pool")
    eq(unknown, 1, "without a stored profession list nothing is hidden")
end)

phase("Phase 4: learning another profession purges the rows of the old one", function()
    local row = TailorRow()
    local addon = T.session({ [T.KEY] = row })
    C_TradeSkillUI = nil
    addon:OnProfessionChanged()
    eq(row.concentration[2918], nil, "concentration")
    eq(row.knowledgeData[2918], nil, "knowledge")
    eq(row.professionCooldowns[2918], nil, "cooldowns")
    eq(row.cooldownRecipeIDs[2918], nil, "cooldown recipe IDs")
    eq(row.concentration[2906] ~= nil and row.knowledgeData[2906] ~= nil and row.professionCooldowns[2906] ~= nil, true, "the other profession keeps its rows")
    eq(row.professionData.bySkillLine[2918].weeklyKnowledge.uniques.current, 3, "one-time quests belong to the character")
end)

local function RenamedRow()
    -- The client language changed: Alchemy (171) is now called Alchemie.
    return Row({
        professions = { [1] = { name = "Alchemie", skillLine = 171 }, [2] = { name = "Schneiderei", skillLine = 197 } },
        professionExpansions = {
            Alchemy = { { skillLineID = 2906, skillLevel = 50, maxSkillLevel = 100 }, { skillLineID = 2871, skillLevel = 100, maxSkillLevel = 100 } },
            Alchemie = { { skillLineID = 2906, skillLevel = 51, maxSkillLevel = 100 } },
            Schneiderei = {}, Enchanting = {} },
        discoveredSkillLines = { Alchemy = { { id = 2906 }, { id = 2871 } }, Alchemie = { { id = 2906 } }, Enchanting = { { id = 2909 } } },
        concentration = { [2906] = { professionName = "Alchemy", currencyID = 1, current = 5, max = 1000 },
            [2871] = { professionName = "Alchemy", currencyID = 2, current = 6, max = 1000 },
            [2909] = { professionName = "Enchanting", currencyID = 4, current = 7, max = 1000 } },
        knowledgeData = { [2906] = { professionName = "Alchemy", spentPoints = 100 } },
        recipes = { [2906] = { professionName = "Alchemy", totalCount = 40, knownCount = 30, recipeList = {} }, [2909] = { professionName = "Enchanting" } },
        professionCooldowns = { [2906] = { [1] = {} } },
        cooldownRecipeIDs = { [2906] = { 1 } },
    })
end

phase("Phase 4b: a profession under a new localized name is not a dropped one", function()
    local row = RenamedRow()
    local addon = T.session({ [T.KEY] = row })
    C_TradeSkillUI = nil
    addon:OnProfessionChanged()
    eq(row.recipes[2906] and row.recipes[2906].knownCount, 30, "recipes stay")
    eq(row.knowledgeData[2906] and row.knowledgeData[2906].spentPoints, 100, "knowledge stays")
    eq(row.professionCooldowns[2906] ~= nil and row.cooldownRecipeIDs[2906] ~= nil, true, "cooldowns stay")
    eq(row.concentration[2871] and row.concentration[2871].current, 6, "older expansions stay")
    eq(row.professionExpansions.Alchemy or row.discoveredSkillLines.Alchemy, nil, "the old name is gone")
    eq(#row.professionExpansions.Alchemie, 2, "its older expansion moved to the new name")
    eq(row.professionExpansions.Alchemie[1].skillLevel, 51, "the newer reading of a line wins")
    eq((addon:GetProfessionConcentrationEntry(row, "Alchemie") or {}).current, 5, "readers find the row by the new name")
    eq(row.concentration[2909] or row.recipes[2909], nil, "a really dropped profession is still purged")
end)

phase("Phase 4c: new name not listed yet, and a line only the game can place", function()
    local row = RenamedRow()
    row.professionExpansions.Alchemie, row.discoveredSkillLines.Alchemie = nil, nil
    row.professions.cooking = { name = "Kochkunst", skillLine = 185 }
    row.professionExpansions.Cooking = { { skillLineID = 9001, skillLevel = 1, maxSkillLevel = 100 } }
    row.discoveredSkillLines.Cooking = { { id = 9001 } }
    row.professionCooldowns[9001] = { [5] = {} }
    local addon = T.session({ [T.KEY] = row })
    C_TradeSkillUI = { GetProfessionInfoBySkillLineID = function(id)
        return { professionName = "x", parentProfessionID = id == 9001 and 185 or nil, skillLevel = 0, maxSkillLevel = 0 }
    end }
    addon:OnProfessionChanged()
    C_TradeSkillUI = nil
    eq(#(row.professionExpansions.Alchemie or {}), 2, "the expansion list moves as a whole")
    eq(row.recipes[2906] ~= nil, true, "recipes stay")
    eq(row.professionCooldowns[9001] ~= nil, true, "a secondary profession keeps its cooldowns")
    eq(row.recipes[2909], nil, "Enchanting is purged")
end)

phase("Phase 5: seconds to full for sorting", function()
    local addon = T.session({})
    eq(addon:GetConcentrationSecondsToFull({ current = 1000, max = 1000, lastUpdate = T.now }), 0, "full")
    eq(addon:GetConcentrationSecondsToFull({ current = 990, max = 1000, lastUpdate = T.now, cycleMs = 345600, perCycle = 1 }), 3456, "the game's own rate")
    eq(addon:GetConcentrationSecondsToFull(nil), nil, "no data is no number")
end)

T.finish("Profession cooldowns and owned rows suite")
