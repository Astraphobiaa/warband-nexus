#!/usr/bin/env lua
--[[
    Behaviour test: what the profession collectors store and announce.

    - Equipped tools are read at every login, for every profession, whatever is stored already.
    - The same item with another link (recrafted, enchanted) is a change; a missing link is not.
    - Empty slots count only when the client answers for some slot; the read time is kept.
    - The second pass of the window sync tells the UI what it stored.
    - A catch-up maximum of 0 is stored as unknown and does not hold back the reading time.

    Runs the shipped services under wow_stub.lua; WN_ROOT points it at another checkout.
]]
local T = dofile(".github/scripts/profession_test_env.lua")
local eq, phase = T.eq, T.phase
local ALCH = 2906
local PROFESSIONS = { { "Alchemy", 171, 3, { 20, 21, 22 } }, { "Tailoring", 197, 7, { 23, 24, 25 } } }

local worn -- [slotID] = { itemID, link }
GetInventoryItemID = function(_, slot) return worn[slot] and worn[slot][1] end
GetInventoryItemLink = function(_, slot) return worn[slot] and worn[slot][2] end
GetInventoryItemTexture = function() return 1 end
GetProfessions = function() return 1, 2 end
GetProfessionInfo = function(i) return PROFESSIONS[i][1], 1, 50, 100, 0, 0, PROFESSIONS[i][2] end

local function Slots()
    C_TradeSkillUI = C_TradeSkillUI or {}
    C_TradeSkillUI.GetProfessionSlots = function(enum)
        for i = 1, 2 do if PROFESSIONS[i][3] == enum then return PROFESSIONS[i][4] end end
        return {}
    end
end

local function Link(id, extra, name) return "|Hitem:" .. id .. ":" .. extra .. "|h[" .. name .. "]|h" end

local function Session(equipment)
    C_TradeSkillUI = nil
    Slots()
    local char = { name = "A", professionEquipment = equipment, professions = {
        { name = "Alchemy", skillLine = 171 }, { name = "Tailoring", skillLine = 197 } } }
    local addon, ns = T.session({ [T.KEY] = char })
    local ROOT = os.getenv("WN_ROOT") or "."
    assert(loadstring(assert(io.open(ROOT .. "/Modules/DataFreshness.lua", "rb")):read("*a")))("WarbandNexus", ns)
    local sent = {}
    addon.SendMessage = function(_, message) sent[#sent + 1] = message end
    return addon, char, sent, ns
end

local function Login(addon)
    addon:CollectEquipmentOnLogin()
    T.stub.Advance(3)
end

phase("Phase 1: every login reads the equipped tools", function()
    worn = { [20] = { 3003, Link(3003, 0, "New") }, [23] = { 2002, Link(2002, 0, "Needle") } }
    local addon, char = Session({ Alchemy = { tool = { itemID = 1001, name = "Old" }, lastUpdate = 5 } })
    Login(addon)
    eq(char.professionEquipment.Alchemy.tool.itemID, 3003, "gear changed while the addon was off")
    eq(char.professionEquipment.Tailoring and char.professionEquipment.Tailoring.tool.itemID, 2002, "a profession never stored")
end)

phase("Phase 2: empty answers", function()
    worn = {}
    local addon, char = Session({ Alchemy = { tool = { itemID = 1001 }, lastUpdate = 5 } })
    Login(addon)
    eq(char.professionEquipment.Alchemy ~= nil, true, "no slot answers at all: the stored row stays")
    eq(char.professionEquipment._scannedAt, nil, "and nothing counts as read")
    worn = { [1] = { 77, Link(77, 0, "Hat") } }
    Login(addon)
    eq(char.professionEquipment.Alchemy, nil, "other slots answer: the tool is really gone")
    eq(char.professionEquipment._scannedAt and char.professionEquipment._scannedAt.Alchemy, math.floor(T.now), "read, nothing equipped")
end)

phase("Phase 3: the link decides, not only the item", function()
    worn = { [20] = { 1001, Link(1001, "7777", "Mortar +") } }
    local addon, char, sent, ns = Session({ Alchemy = { tool = { itemID = 1001, itemLink = Link(1001, 0, "Mortar"), name = "Mortar" } } })
    local function Change() addon:OnEquipmentChanged(20) T.stub.Advance(1) end
    Change()
    eq(char.professionEquipment.Alchemy.tool.itemLink, worn[20][2], "recrafted tool is stored")
    eq(sent[1], ns.Constants.EVENTS.PROFESSION_EQUIPMENT_UPDATED, "and announced")
    local count, stored = #sent, worn[20][2]
    worn[20][2] = nil
    Change()
    eq(char.professionEquipment.Alchemy.tool.itemLink, stored, "no link from the client keeps the stored one")
    eq(#sent, count, "and is no change")
end)

phase("Phase 4: the second pass of the window sync is announced", function()
    worn = {}
    local addon, char, sent, ns = Session()
    T.window(ALCH, { [1] = { learned = true }, [2] = { learned = false } })
    Slots()
    local ids = C_TradeSkillUI.GetAllRecipeIDs
    C_TradeSkillUI.GetAllRecipeIDs = function() return {} end
    addon:OnTradeSkillShow()
    T.stub.Advance(0.5)
    eq(char.recipes and char.recipes[ALCH] and char.recipes[ALCH].totalCount, nil, "the recipe list is not ready yet")
    for i = #sent, 1, -1 do sent[i] = nil end
    C_TradeSkillUI.GetAllRecipeIDs = ids
    T.stub.Advance(0.7)
    eq(char.recipes and char.recipes[ALCH] and char.recipes[ALCH].totalCount, 2, "the retry stored it")
    local told = false
    for i = 1, #sent do told = told or sent[i] == ns.Constants.EVENTS.RECIPE_DATA_UPDATED end
    eq(told, true, "RECIPE_DATA_UPDATED was sent")
end)

phase("Phase 5: a catch-up maximum of 0", function()
    worn = {}
    local addon, char, _, ns = Session()
    local PS = ns.ProfessionServiceShared
    local cap = 0
    C_CurrencyInfo = { GetCurrencyInfo = function() return { quantity = 0, maxQuantity = cap } end }
    for _, questID in ipairs(PS.MIDNIGHT_WEEKLY_SOURCES[ALCH].uniques) do T.quests[questID] = true end
    local function Read()
        PS.CollectMidnightKnowledgeProgressForSkillLine(char, ALCH, "Alchemy", "Midnight")
        return char.professionData.bySkillLine[ALCH].weeklyKnowledge
    end
    local progress = Read()
    eq(progress.catchUp, nil, "is not stored")
    eq(progress.readAt, math.floor(T.now), "the other sources were read")
    progress.catchUp = { current = 0, total = 0 }
    eq(addon:GetCharacterWeeklyKnowledge(char, ALCH).catchUp, nil, "a stored 0 / 0 becomes unknown")
    cap = 20
    eq(T.pair(Read().catchUp), "0/20", "a real maximum is stored")
end)

phase("Phase 6: a dropped or renamed profession takes its read time along", function()
    worn = {}
    local _, char, _, ns = Session({ _scannedAt = { Mining = 5, Alchemy = 6 } })
    ns.ProfessionServiceShared.PurgeDroppedProfession(char, "Mining")
    eq(char.professionEquipment._scannedAt.Mining, nil, "dropped")
    eq(char.professionEquipment._scannedAt.Alchemy, 6, "the others stay")
end)

phase("Phase 7: PLAYER_LOGOUT teardown does not clear the tools", function()
    worn = { [20] = { 1001, Link(1001, 0, "Mortar") } }
    local addon, char = Session()
    T.window(ALCH, { [1] = { learned = true } })
    Slots()
    addon:OnTradeSkillShow()
    T.stub.Advance(5)
    addon:OnTradeSkillListUpdate() -- the debounced read of it is still owed at logout
    worn = {}
    addon:FlushProfessionOnLogout()
    eq(char.professionEquipment.Alchemy and char.professionEquipment.Alchemy.tool.itemID, 1001, "the stored tool stays")
end)

T.finish("Profession equipment reads suite")
