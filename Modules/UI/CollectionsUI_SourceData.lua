--[[
    Warband Nexus - Collections tab source/category tables and source text lines.
    Split from CollectionsUI.lua to stay under Lua 5.1 chunk local limit (~200).
    Loaded from WarbandNexus.toc immediately before Modules/UI/CollectionsUI.lua.
]]

local _, ns = ...
local WarbandNexus = ns.WarbandNexus
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
local issecretvalue = issecretvalue
-- Category `iconKey` values are ns.UI_ICONS keys (Modules/UI/IconRegistry.lua, loads early in .toc).

-- MOUNT / PET / TOY SOURCE CLASSIFICATION (Pure API)
--[[
    Categorization is driven exclusively by Blizzard's API source type integer.
    No string parsing, no keyword heuristics.

    - Mount: C_MountJournal.GetMountInfoByID(id) → 6th return `sourceType`
        Enum (0-based) per Wowpedia:
            0 Other, 1 Drop, 2 Quest, 3 Vendor, 4 Profession, 5 PetBattle,
            6 Achievement, 7 WorldEvent, 8 Promotion, 9 TCG, 10 Shop, 11 Discovery
    - Pet:   C_PetJournal source filter index (BattlePetSources):
            1 Drop, 2 Quest, 3 Vendor, 4 Profession, 5 PetBattle, 6 Achievement,
            7 WorldEvent, 8 Promotion, 9 TCG, 10 Shop, 11 TradingPost, 12 PvP
    - Toy:   C_ToyBox source filter index (BattlePetSources, same as pet above).
]]

local L = ns.L
local format = string.format

-- Mount categories (Blizzard mount-source enum order; "other" = sourceType 0).
local SOURCE_CATEGORIES = {
    { key = "drop",        label = (L and L["SOURCE_TYPE_DROP"]) or BATTLE_PET_SOURCE_1 or "Drop",                  iconKey = "chest" },
    { key = "quest",       label = (L and L["SOURCE_TYPE_QUEST"]) or BATTLE_PET_SOURCE_2 or "Quest",                iconKey = "scroll" },
    { key = "vendor",      label = (L and L["SOURCE_TYPE_VENDOR"]) or BATTLE_PET_SOURCE_3 or "Vendor",              iconKey = "stall" },
    { key = "profession",  label = (L and L["SOURCE_TYPE_PROFESSION"]) or BATTLE_PET_SOURCE_4 or "Profession",      iconKey = "anvil" },
    { key = "petbattle",   label = (L and L["SOURCE_TYPE_PET_BATTLE"]) or BATTLE_PET_SOURCE_5 or "Pet Battle",      iconKey = "paw" },
    { key = "achievement", label = (L and L["SOURCE_TYPE_ACHIEVEMENT"]) or BATTLE_PET_SOURCE_6 or "Achievement",    iconKey = "trophy" },
    { key = "worldevent",  label = (L and L["SOURCE_TYPE_WORLD_EVENT"]) or BATTLE_PET_SOURCE_7 or "World Event",    iconKey = "calendar" },
    { key = "promotion",   label = (L and L["SOURCE_TYPE_PROMOTION"]) or BATTLE_PET_SOURCE_8 or "Promotion",        iconKey = "gift" },
    { key = "tcg",         label = (L and L["SOURCE_TYPE_TRADING_CARD"]) or "Trading Card Game",                    iconKey = "cards" },
    { key = "shop",        label = (L and L["SOURCE_TYPE_IN_GAME_SHOP"]) or BATTLE_PET_SOURCE_10 or "In-Game Shop", iconKey = "shop_bag" },
    { key = "discovery",   label = (L and L["PARSE_DISCOVERY"]) or "Discovery",                                     iconKey = "compass" },
    { key = "tradingpost", label = (L and L["SOURCE_TYPE_TRADING_POST"]) or "Trading Post",                         iconKey = "tag" },
    { key = "unknown",     label = (L and L["SOURCE_OTHER"]) or "Other",                                            iconKey = "question" },
}

local SOURCE_CATEGORY_ORDER = {}
for i = 1, #SOURCE_CATEGORIES do
    local cat = SOURCE_CATEGORIES[i]
    SOURCE_CATEGORY_ORDER[cat.key] = i
end

-- Pet categories (Blizzard battle-pet source filter order, 1-indexed).
local PET_SOURCE_CATEGORIES = {
    { key = "drop",        label = (L and L["SOURCE_TYPE_DROP"]) or BATTLE_PET_SOURCE_1 or "Drop",                  iconKey = "chest" },
    { key = "quest",       label = (L and L["SOURCE_TYPE_QUEST"]) or BATTLE_PET_SOURCE_2 or "Quest",                iconKey = "scroll" },
    { key = "vendor",      label = (L and L["SOURCE_TYPE_VENDOR"]) or BATTLE_PET_SOURCE_3 or "Vendor",              iconKey = "stall" },
    { key = "profession",  label = (L and L["SOURCE_TYPE_PROFESSION"]) or BATTLE_PET_SOURCE_4 or "Profession",      iconKey = "anvil" },
    { key = "petbattle",   label = (L and L["SOURCE_TYPE_PET_BATTLE"]) or BATTLE_PET_SOURCE_5 or "Pet Battle",      iconKey = "paw" },
    { key = "achievement", label = (L and L["SOURCE_TYPE_ACHIEVEMENT"]) or BATTLE_PET_SOURCE_6 or "Achievement",    iconKey = "trophy" },
    { key = "worldevent",  label = (L and L["SOURCE_TYPE_WORLD_EVENT"]) or BATTLE_PET_SOURCE_7 or "World Event",    iconKey = "calendar" },
    { key = "promotion",   label = (L and L["SOURCE_TYPE_PROMOTION"]) or BATTLE_PET_SOURCE_8 or "Promotion",        iconKey = "gift" },
    { key = "tcg",         label = (L and L["SOURCE_TYPE_TRADING_CARD"]) or "Trading Card Game",                    iconKey = "cards" },
    { key = "shop",        label = (L and L["SOURCE_TYPE_IN_GAME_SHOP"]) or BATTLE_PET_SOURCE_10 or "In-Game Shop", iconKey = "shop_bag" },
    { key = "discovery",   label = (L and L["PARSE_DISCOVERY"]) or "Discovery",                                     iconKey = "compass" },
    { key = "tradingpost", label = (L and L["SOURCE_TYPE_TRADING_POST"]) or "Trading Post",                         iconKey = "tag" },
    { key = "unknown",     label = (L and L["SOURCE_OTHER"]) or "Other",                                            iconKey = "question" },
}

local PET_SOURCE_CATEGORY_ORDER = {}
for i = 1, #PET_SOURCE_CATEGORIES do
    local cat = PET_SOURCE_CATEGORIES[i]
    PET_SOURCE_CATEGORY_ORDER[cat.key] = i
end

-- Toy categories (Blizzard ToyBox source filter, BattlePetSources, 1-indexed).
local TOY_SOURCE_CATEGORIES = {
    { key = "drop",        sourceIndex = 1,  label = (L and L["SOURCE_TYPE_DROP"]) or BATTLE_PET_SOURCE_1 or "Drop",                  iconKey = "chest" },
    { key = "quest",       sourceIndex = 2,  label = (L and L["SOURCE_TYPE_QUEST"]) or BATTLE_PET_SOURCE_2 or "Quest",                iconKey = "scroll" },
    { key = "vendor",      sourceIndex = 3,  label = (L and L["SOURCE_TYPE_VENDOR"]) or BATTLE_PET_SOURCE_3 or "Vendor",              iconKey = "stall" },
    { key = "profession",  sourceIndex = 4,  label = (L and L["SOURCE_TYPE_PROFESSION"]) or BATTLE_PET_SOURCE_4 or "Profession",      iconKey = "anvil" },
    { key = "petbattle",   sourceIndex = 5,  label = (L and L["SOURCE_TYPE_PET_BATTLE"]) or BATTLE_PET_SOURCE_5 or "Pet Battle",      iconKey = "paw" },
    { key = "achievement", sourceIndex = 6,  label = (L and L["SOURCE_TYPE_ACHIEVEMENT"]) or BATTLE_PET_SOURCE_6 or "Achievement",    iconKey = "trophy" },
    { key = "worldevent",  sourceIndex = 7,  label = (L and L["SOURCE_TYPE_WORLD_EVENT"]) or BATTLE_PET_SOURCE_7 or "World Event",    iconKey = "calendar" },
    { key = "promotion",   sourceIndex = 8,  label = (L and L["SOURCE_TYPE_PROMOTION"]) or BATTLE_PET_SOURCE_8 or "Promotion",        iconKey = "gift" },
    { key = "tcg",         sourceIndex = 9,  label = (L and L["SOURCE_TYPE_TRADING_CARD"]) or "Trading Card Game",                    iconKey = "cards" },
    { key = "shop",        sourceIndex = 10, label = (L and L["SOURCE_TYPE_IN_GAME_SHOP"]) or BATTLE_PET_SOURCE_10 or "In-Game Shop", iconKey = "shop_bag" },
    { key = "discovery",   sourceIndex = 11, label = (L and L["PARSE_DISCOVERY"]) or "Discovery",                                     iconKey = "compass" },
    { key = "tradingpost", sourceIndex = 12, label = (L and L["SOURCE_TYPE_TRADING_POST"]) or "Trading Post",                         iconKey = "tag" },
    { key = "unknown",     sourceIndex = 0,  label = (L and L["SOURCE_OTHER"]) or "Other",                                            iconKey = "question" },
}

local TOY_SOURCE_CATEGORY_ORDER = {}
for i = 1, #TOY_SOURCE_CATEGORIES do
    local cat = TOY_SOURCE_CATEGORIES[i]
    TOY_SOURCE_CATEGORY_ORDER[cat.key] = i
end

-- API integer → category key tables.
-- Mount uses the C_MountJournal sourceType enum (0..11 per Wowpedia).
local MOUNT_SOURCETYPE_TO_CATEGORY = {
    [0]  = "unknown",
    [1]  = "drop",
    [2]  = "quest",
    [3]  = "vendor",
    [4]  = "profession",
    [5]  = "petbattle",
    [6]  = "achievement",
    [7]  = "worldevent",
    [8]  = "promotion",
    [9]  = "tcg",
    [10] = "shop",
    [11] = "discovery",
    [12] = "tradingpost",
}
-- Pets/toys use the C_PetJournal / C_ToyBox source filter index (BattlePetSources + 1; the enum has
-- Discovery=10, TradingPost=11 and no PvP -- BattlePetConstantsDocumentation, live 2026-11-04).
local BATTLEPET_SOURCETYPE_TO_CATEGORY = {
    [1]  = "drop",
    [2]  = "quest",
    [3]  = "vendor",
    [4]  = "profession",
    [5]  = "petbattle",
    [6]  = "achievement",
    [7]  = "worldevent",
    [8]  = "promotion",
    [9]  = "tcg",
    [10] = "shop",
    [11] = "discovery",
    [12] = "tradingpost",
}
local SOURCE_INDEX_TO_TOY_CAT = BATTLEPET_SOURCETYPE_TO_CATEGORY

-- Category icon by key: an ns.UI_ICONS key (the list header draws its file with the theme tint).
-- No default key: a nil icon makes CreateCollapsibleHeader draw the registry "attention" file.
local DEFAULT_CATEGORY_ICON_KEY = nil
local function GetMountCategoryIcon(catKey)
    for i = 1, #SOURCE_CATEGORIES do
        if SOURCE_CATEGORIES[i].key == catKey then
            local a = SOURCE_CATEGORIES[i].iconKey
            return (a and a ~= "") and a or DEFAULT_CATEGORY_ICON_KEY
        end
    end
    return DEFAULT_CATEGORY_ICON_KEY
end
local function GetPetCategoryIcon(catKey)
    for i = 1, #PET_SOURCE_CATEGORIES do
        if PET_SOURCE_CATEGORIES[i].key == catKey then
            local a = PET_SOURCE_CATEGORIES[i].iconKey
            return (a and a ~= "") and a or DEFAULT_CATEGORY_ICON_KEY
        end
    end
    return DEFAULT_CATEGORY_ICON_KEY
end
local function GetToyCategoryIcon(catKey)
    for i = 1, #TOY_SOURCE_CATEGORIES do
        if TOY_SOURCE_CATEGORIES[i].key == catKey then
            local a = TOY_SOURCE_CATEGORIES[i].iconKey
            return (a and a ~= "") and a or DEFAULT_CATEGORY_ICON_KEY
        end
    end
    return DEFAULT_CATEGORY_ICON_KEY
end

-- Pure-API classifier: takes the API source-type integer; returns a stable category key.
-- Backwards compat: still accepts a `cache` table arg (legacy callsites pass it) but
-- caching is unnecessary for an O(1) integer lookup, so the table is simply ignored.
local function ClassifyMountByAPI(_cache, sourceTypeInt)
    if not sourceTypeInt then return "unknown" end
    if issecretvalue and issecretvalue(sourceTypeInt) then return "unknown" end
    return MOUNT_SOURCETYPE_TO_CATEGORY[sourceTypeInt] or "unknown"
end
local function ClassifyBattlePetByAPI(_cache, sourceTypeIndex)
    if not sourceTypeIndex then return "unknown" end
    if issecretvalue and issecretvalue(sourceTypeIndex) then return "unknown" end
    return BATTLEPET_SOURCETYPE_TO_CATEGORY[sourceTypeIndex] or "unknown"
end
-- Aliases preserve existing function names used throughout the file.
local ClassifyMountSourceCached = ClassifyMountByAPI
local ClassifyPetSourceCached = ClassifyBattlePetByAPI
local function ClassifySource(_cache, sourceTypeInt, kind)
    if kind == "mount" then return ClassifyMountByAPI(nil, sourceTypeInt) end
    return ClassifyBattlePetByAPI(nil, sourceTypeInt)
end

local function FormatMountPetToyListTrySuffix(collectibleType, id)
    if not id or not WarbandNexus or not WarbandNexus.GetTryCount then return "" end
    if WarbandNexus.db and WarbandNexus.db.profile and WarbandNexus.db.profile.modulesEnabled
        and WarbandNexus.db.profile.modulesEnabled.tryCounter == false then
        return ""
    end
    local c = WarbandNexus:GetTryCount(collectibleType, id) or 0
    if c <= 0 then return "" end
    local fmt = (ns.L and ns.L["COLLECTION_LIST_ATTEMPTS_FMT"]) or "%d Attempts"
    return " |cff8e9098(" .. format(fmt, c) .. ")|r"
end

-- SOURCE LINES (mount / pet detail panel)
-- Blizzard writes a price as "100|Hcurrency:241|h|T<icon>|t|h", "15|Hitem:137642|h|T<icon>|t|h" or a bare
-- "|T<icon>|t" (coins, and older units without a link). The link says what the number counts, so it is read
-- before the markup is stripped. No label is compared: the client writes "Цена" or "가격" where our own
-- locale files say something else (Mount / BattlePetSpecies SourceText_lang, 12.1.7.71586, 2026-12-25).

local PRICE_ICON_SIZE = 14
local MONEY_ICON_KEYS = {
    { file = "ui-goldicon", key = "money_gold" },
    { file = "ui-silvericon", key = "money_silver" },
    { file = "ui-coppericon", key = "money_copper" },
}
-- A price unit waits as "\1<index>\2" while the text around it is stripped and split.
local UNIT_OPEN, UNIT_CLOSE = "\1", "\2"

--- nil for secret, empty and zero values.
local function PlainValue(value)
    if issecretvalue and issecretvalue(value) then return nil end
    if value == "" or value == 0 then return nil end
    return value
end

local function PriceIconMarkup(texture)
    return "|T" .. tostring(texture) .. ":" .. PRICE_ICON_SIZE .. ":" .. PRICE_ICON_SIZE .. ":0:0:64:64:4:60:4:60|t"
end

--- Icon and name of a linked price unit. An unknown name stays out; `linkTexture` always gives an icon.
local function LinkedUnitMarkup(kind, id, linkTexture, pendingItems)
    local name, icon
    if kind == "currency" then
        if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
            local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, id)
            if ok and type(info) == "table" then
                name, icon = PlainValue(info.name), PlainValue(info.iconFileID)
            end
        end
    elseif C_Item then
        if C_Item.GetItemNameByID then
            local ok, itemName = pcall(C_Item.GetItemNameByID, id)
            if ok then name = PlainValue(itemName) end
        end
        if C_Item.GetItemIconByID then
            local ok, itemIcon = pcall(C_Item.GetItemIconByID, id)
            if ok then icon = PlainValue(itemIcon) end
        end
        if not name then pendingItems[#pendingItems + 1] = id end
    end
    local markup = PriceIconMarkup(icon or linkTexture)
    return name and (markup .. " " .. name) or markup
end

local function BareTextureMarkup(texture)
    local file = texture:lower()
    for i = 1, #MONEY_ICON_KEYS do
        local money = MONEY_ICON_KEYS[i]
        if file:find(money.file, 1, true) then
            return ns.UI_GetIconMarkup(money.key, PRICE_ICON_SIZE, PRICE_ICON_SIZE)
        end
    end
    return PriceIconMarkup(texture)
end

--- "500 Gold" written out, without a coin texture.
local function IsPlainGoldAmount(value)
    local unit = value:match("^%d[%d.,]*%s*(.+)$")
    if not unit then return false end
    return unit:lower() == "gold" or unit == (ns.L and ns.L["GOLD_LABEL"])
end

--- Display lines for a raw journal source text: "Label: value", each price with its own icon and name.
---@param rawSource string|nil Unstripped source text; a stripped price has lost its unit and stays a bare number
---@return table lines, table pendingItems Item IDs whose name the client has not loaded yet
local function BuildSourceLines(rawSource, goldHex, whiteHex)
    local lines, units, linked, pendingItems = {}, {}, {}, {}
    if (issecretvalue and issecretvalue(rawSource)) or type(rawSource) ~= "string" then rawSource = "" end

    local function Hold(markup, isLinked)
        units[#units + 1] = markup
        linked[#units] = isLinked
        return UNIT_OPEN .. #units .. UNIT_CLOSE
    end
    local text = rawSource:gsub("[\1\2]", "")
    text = text:gsub("|H(%a+):(%d+)[^|]*|h(.-)|h", function(kind, id, inner)
        local texture = inner:match("|T([^:|]+)")
        if not texture or (kind ~= "currency" and kind ~= "item") then return nil end -- not a price: keep as is
        return Hold(LinkedUnitMarkup(kind, tonumber(id), texture, pendingItems), true)
    end)
    text = text:gsub("|T([^:|]+)[^|]*|t", function(texture) return Hold(BareTextureMarkup(texture), false) end)
    text = ns.Utilities:StripFormattingCodes(text, "keep")

    -- One space before each icon (frFR writes a no-break space there); "1<a> 2<b>" reads "1 <a>, 2 <b>".
    text = text:gsub("\194\160\1", "\1"):gsub("[ \t]*\1", " \1")
    text = text:gsub("\1(%d+)\2[ \t]*(%d)", function(index, digit)
        return UNIT_OPEN .. index .. UNIT_CLOSE .. (linked[tonumber(index)] and ", " or " ") .. digit
    end)
    local function Expand(value)
        if IsPlainGoldAmount(value) then return value .. " " .. BareTextureMarkup("ui-goldicon") end
        return (value:gsub("\1(%d+)\2", function(index) return units[tonumber(index)] end))
    end

    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        line = line:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if line ~= "" then
            local label, value = line:match("^([^:]+):%s*(.*)$")
            if label then
                lines[#lines + 1] = goldHex .. label:gsub("%s+$", "") .. ": |r" .. whiteHex .. Expand(value) .. "|r"
            else
                lines[#lines + 1] = whiteHex .. Expand(line) .. "|r"
            end
        end
    end
    if #lines == 0 or (#lines == 1 and lines[1] == whiteHex .. "Unknown|r") then
        lines[1] = whiteHex .. ((ns.L and ns.L["UNKNOWN_SOURCE"]) or "Unknown source") .. "|r"
    end
    return lines, pendingItems
end

ns.CollectionsUI_SourceData = {
    SOURCE_CATEGORIES = SOURCE_CATEGORIES,
    SOURCE_CATEGORY_ORDER = SOURCE_CATEGORY_ORDER,
    PET_SOURCE_CATEGORIES = PET_SOURCE_CATEGORIES,
    PET_SOURCE_CATEGORY_ORDER = PET_SOURCE_CATEGORY_ORDER,
    TOY_SOURCE_CATEGORIES = TOY_SOURCE_CATEGORIES,
    TOY_SOURCE_CATEGORY_ORDER = TOY_SOURCE_CATEGORY_ORDER,
    MOUNT_SOURCETYPE_TO_CATEGORY = MOUNT_SOURCETYPE_TO_CATEGORY,
    BATTLEPET_SOURCETYPE_TO_CATEGORY = BATTLEPET_SOURCETYPE_TO_CATEGORY,
    SOURCE_INDEX_TO_TOY_CAT = SOURCE_INDEX_TO_TOY_CAT,
    DEFAULT_CATEGORY_ICON_KEY = DEFAULT_CATEGORY_ICON_KEY,
    GetMountCategoryIcon = GetMountCategoryIcon,
    GetPetCategoryIcon = GetPetCategoryIcon,
    GetToyCategoryIcon = GetToyCategoryIcon,
    ClassifyMountByAPI = ClassifyMountByAPI,
    ClassifyBattlePetByAPI = ClassifyBattlePetByAPI,
    ClassifyMountSourceCached = ClassifyMountSourceCached,
    ClassifyPetSourceCached = ClassifyPetSourceCached,
    ClassifySource = ClassifySource,
    FormatMountPetToyListTrySuffix = FormatMountPetToyListTrySuffix,
    BuildSourceLines = BuildSourceLines,
}
