--[[
    Behaviour test: a price in the mount / pet detail panel shows what it is paid in.

    Blizzard's source text carries the unit only as markup ("100|Hcurrency:241|h|T<icon>|t|h"). The panel
    stripped the markup first and then drew a gold coin beside every bare number, so 356 currency-priced
    and 180 item-priced collectibles looked as if they cost gold (client tables 12.1.7.71586).

    The texts below are SourceText_lang rows of Mount / BattlePetSpecies in that build. They go through the
    real panel (CollectionsUI_Model CreateModelViewer) with stand-in frames.

    Run from the repo root: lua5.1 .github/scripts/test_source_price_units.lua
]]

local ROOT = os.getenv("WN_ROOT") or "."
local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1; print("  ok   " .. msg)
    else failed = failed + 1; print("  FAIL " .. msg) end
end
local function LoadFile(rel, ns)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
end

-- Stand-in widgets: unknown methods do nothing, text and visibility are recorded.
local Widget = {}
local methods = {
    SetText = function(self, text) self.text = text end,
    GetText = function(self) return self.text end,
    Show = function(self) self.shown = true end,
    Hide = function(self) self.shown = false end,
    IsShown = function(self) return self.shown ~= false end,
    GetFrameLevel = function() return 1 end,
    GetWidth = function() return 400 end,
    GetHeight = function() return 300 end,
    GetStringHeight = function() return 14 end,
}
Widget.__index = function(_, key)
    if methods[key] then return methods[key] end
    if type(key) == "string" and key:match("^[SGECRI]%l+%u") and not key:match("^Set%u.*Info$") then return function() end end
end
local function NewWidget()
    local w = setmetatable({}, Widget)
    rawset(w, "CreateTexture", NewWidget)
    rawset(w, "CreateFontString", NewWidget)
    return w
end
_G.CreateFrame = NewWidget
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end

-- Client data. Item names arrive only after a load request, as in the game.
local SECRET = {}
_G.issecretvalue = function(value) return value == SECRET end
local CURRENCIES = {
    [241] = { name = "Champion's Seal", iconFileID = 236246 },
    [823] = { name = "Apexis Crystal", iconFileID = 1061300 },
    [1166] = { name = "Timewarped Badge", iconFileID = 463446 },
    [2003] = { name = "Dragon Isles Supplies", iconFileID = 4638724 },
    [1767] = { name = SECRET, iconFileID = SECRET },
}
_G.C_CurrencyInfo = { GetCurrencyInfo = function(id) return CURRENCIES[id] end }
local ITEM_ICONS = { [137642] = 1322720, [163036] = 2004597, [201401] = 4559233, [193053] = 1500933 }
local ITEM_NAMES = { [137642] = "Mark of Honor", [163036] = "Polished Pet Charm" }
_G.C_Item = {
    GetItemNameByID = function(id) return ITEM_NAMES[id] end,
    GetItemIconByID = function(id) return ITEM_ICONS[id] end,
}
local loads = {}
_G.Item = {
    CreateFromItemID = function(_, id)
        return { ContinueOnItemLoad = function(_, fn) loads[#loads + 1] = { id = id, fn = fn } end }
    end,
}

local ns = {
    Constants = { EVENTS = {} },
    L = { UNKNOWN_SOURCE = "Unknown source", GOLD_LABEL = "Gold", PARSE_COST = "Cost", PARSE_AMOUNT = "Amount" },
    UI = { Factory = { CreateContainer = NewWidget } },
    UI_HEX = {},
    UI_LAYOUT = { PAGE_STACK = { BLOCK_GAP = 8 } },
    UI_SetTextColorRole = function() end,
    UI_GetIconMarkup = function(key) return "<" .. key .. ">" end,
    WarbandNexus = { RegisterMessage = function() end, RegisterEvent = function() end },
}
_G.UIParent = NewWidget()
LoadFile("Modules/Utilities.lua", ns)
function ns.WarbandNexus:CleanSourceText(text)
    return (ns.Utilities:StripFormattingCodes(text, "keep"))
end
LoadFile("Modules/UI/CollectionsUI_SourceData.lua", ns)
LoadFile("Modules/UI/SourceLinks.lua", ns)

local function Nothing() end
ns.CollectionsUI = setmetatable({
    state = {},
    WarbandNexus = ns.WarbandNexus,
    FontManager = { CreateFontString = NewWidget },
    Constants = ns.Constants,
    Utilities = ns.Utilities,
    issecretvalue = _G.issecretvalue,
    Factory = ns.UI.Factory,
    SD = ns.CollectionsUI_SourceData,
    COLORS = {},
    LAYOUT = {},
    CollectionsGoldHex = function() return "[" end,
    CollectionsBrightHex = function() return "" end,
}, { __index = function(_, key)
    if type(key) == "string" and key:match("^[%u%d_]+$") then return 1 end
    return Nothing
end })
ns.CollectionsUI.CreateCollectionsSmallLabel = NewWidget
LoadFile("Modules/UI/CollectionsUI_Model.lua", ns)
local panel = ns.CollectionsUI.CreateModelViewer(NewWidget(), 400, 300)

local function Shown()
    local out = {}
    for i = 1, #panel.sourceLines do
        local line = panel.sourceLines[i]
        if line.shown then out[#out + 1] = (line.text:gsub("|r", ""):gsub("|T([^:|]+)[^|]*|t", "<%1>")) end
    end
    return table.concat(out, " / ")
end
local function Mount(source) panel:SetMountInfo(1, "Name", 1, source, "Text", false); return Shown() end
local function Pet(source) panel:SetPetInfo(1, "Name", 1, source, "Text", false); return Shown() end
local function eq(actual, expected, msg)
    check(actual == expected, msg .. (actual == expected and "" or ("\n         want " .. expected .. "\n         got  " .. actual)))
end

print("Prices with a currency or item link")
eq(Mount("|cFFFFD200Vendor: |rCorporal Arthur Flew|n|cFFFFD200Zone: |rIcecrown|n|cFFFFD200Cost: |r100|Hcurrency:241|h|TINTERFACE\\ICONS\\Ability_Paladin_ArtofWar.blp:0|t|h"),
    "[Vendor: Corporal Arthur Flew / [Zone: Icecrown / [Cost: 100 <236246> Champion's Seal", "currency price: own icon and name (mount 294)")
eq(Mount("|cFFFFD200Cost: |r15|Hitem:137642|h|TInterface\\ICONS\\Ability_PVP_GladiatorMedallion.BLP:0|t|h"),
    "[Cost: 15 <1322720> Mark of Honor", "item price: own icon and name (mount 75)")
eq(Pet("|cFFFFD200Cost:|r 100|Hitem:163036|h|TInterface\\ICONS\\INV_Currency_PetBattle.BLP:0|t|h"),
    "[Cost: 100 <2004597> Polished Pet Charm", "pet panel: item price (pet 2412)")
eq(Mount("|cFFFFD200Cost:|r 5,000|TINTERFACE\\MONEYFRAME\\UI-GOLDICON.BLP:0|t + 5,000|Hcurrency:823|h|Tinterface\\icons\\inv_apexis_draenor.blp:0|t|h"),
    "[Cost: 5,000 <money_gold> + 5,000 <1061300> Apexis Crystal", "gold and currency together (mount 617)")

print("Money and unlinked units")
eq(Mount("|cFFFFD200Cost: |r1|TINTERFACE\\MONEYFRAME\\UI-GOLDICON.BLP:0|t"), "[Cost: 1 <money_gold>", "a gold price keeps the coin (mount 6)")
eq(Pet("|cFFFFD200Cost: |r1|TINTERFACE\\MONEYFRAME\\UI-GOLDICON.BLP:0|t50|TINTERFACE\\MONEYFRAME\\UI-SILVERICON.BLP:0|t"),
    "[Cost: 1 <money_gold> 50 <money_silver>", "gold and silver")
eq(Mount("Cost: 500 Gold"), "[Cost: 500 Gold <money_gold>", "a written-out gold price keeps the coin")
eq(Pet("|cFFFFD200Cost: |r40|TINTERFACE\\ICONS\\Ability_Paladin_ArtofWar.blp:0|t "),
    "[Cost: 40 <INTERFACE\\ICONS\\Ability_Paladin_ArtofWar.blp>", "an unlinked unit shows the client's icon (pet 205)")
eq(Mount("Cost: 100"), "[Cost: 100", "a number without a unit is not called gold")

print("Other client languages")
eq(Mount("|cFFFFD200Цена: |r100|Hcurrency:241|h|TINTERFACE\\ICONS\\Ability_Paladin_ArtofWar.blp:0|t|h"),
    "[Цена: 100 <236246> Champion's Seal", "ruRU price label differs from the addon's own word")
eq(Mount("|cFFFFD200Coût\194\160:|r 5\194\160000\194\160|Hcurrency:1166|h|TInterface\\ICONS\\PVECurrency-Justice.blp:0|t|h"),
    "[Coût\194\160: 5\194\160000 <463446> Timewarped Badge", "frFR no-break spaces (mount 1374)")
eq(Mount("|cFFFFD200价格：|r500|TINTERFACE\\MONEYFRAME\\UI-GOLDICON.BLP:0|t"), "价格：500 <money_gold>", "zhCN gold price")

print("Unknown and late data")
eq(Pet("|cFFFFD200Cost: |r1500|Hcurrency:1767|h|TInterface\\ICONS\\INV_Stygia.BLP:0|t|h"),
    "[Cost: 1500 <Interface\\ICONS\\INV_Stygia.BLP>", "secret name and icon: the client's own texture, no name")
eq(Mount(SECRET), "Unknown source", "a secret source text is unknown")
eq(Mount(""), "Unknown source", "an empty source text is unknown")
loads = {}
local feathers = "|cFFFFD200Cost:|r 5|Hitem:201401|h|TInterface\\ICONS\\INV_Icon_Feather05d.BLP:0|t|h 20|Hitem:193053|h|TInterface\\ICONS\\INV_Feather_11.blp:0|t|h 750|Hcurrency:2003|h|TInterface\\ICONS\\INV_Faction_WarResources.BLP:0|t|h"
eq(Mount(feathers), "[Cost: 5 <4559233>, 20 <1500933>, 750 <4638724> Dragon Isles Supplies", "names not loaded yet: icons only (mount 1616)")
check(#loads == 2 and loads[1].id == 201401 and loads[2].id == 193053, "both item names are requested")
ITEM_NAMES[201401], ITEM_NAMES[193053] = "Iridescent Plume", "Contoured Fowlfeather"
if loads[1] then loads[1].fn() end
eq(Shown(), "[Cost: 5 <4559233> Iridescent Plume, 20 <1500933> Contoured Fowlfeather, 750 <4638724> Dragon Isles Supplies", "loaded names appear")
Mount("|cFFFFD200Drop: |rWorld Drop")
if loads[2] then loads[2].fn() end
eq(Shown(), "[Drop: World Drop", "a late name does not repaint the next selection")
panel:SetPetInfo(nil)
eq(Shown(), "", "no selection: no source lines")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then error("Source price unit suite failed with " .. failed .. " failure(s).") end
print("Source price unit suite: ALL TESTS PASSED.")
