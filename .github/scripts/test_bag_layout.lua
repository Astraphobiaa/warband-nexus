#!/usr/bin/env lua5.1
--[[
    Bag Sizes: Modules/BagLayoutService.lua (what is stored) and Modules/UI/ItemsUI_BagSizesDraw.lua
    (what is shown). Loads the shipped files over a stub client that can act as Retail (bank tabs)
    or WoW Forever (bank bag slots).
]]
local passed, failed = 0, 0
local function check(cond, msg, detail)
    if cond then passed = passed + 1 print("  ok   " .. msg)
    else failed = failed + 1 print("  FAIL " .. msg .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load
local function ReadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", ""):gsub("\r\n", "\n")
    fh:close()
    return src
end

-- Client stub
local SECRET = {}
issecretvalue = function(v) return v == SECRET end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
local now = 1000
time = function() return now end
local timers = {}
C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function RunTimers()
    local guard = 0
    while #timers > 0 and guard < 50 do
        guard = guard + 1
        table.remove(timers, 1)()
    end
    return guard
end

Enum = {
    BagIndex = { ReagentBag = 5, Characterbanktab = -2, CharacterBankTab_1 = 6 },
    BankType = { Character = 0, Account = 2 },
}
Constants = { InventoryConstants = { NumReagentBagSlots = 1 } }
local slots, worn, bankBag, tabs, usesBags, canView
C_Container = {
    GetContainerNumSlots = function(id) return slots[id] or 0 end,
    ContainerIDToInventoryID = function(id) return 30 + id end,
    GetContainerItemID = function(container, slot) return container == -2 and bankBag[slot] or nil end,
}
GetInventoryItemID = function(_, inv) return worn[inv - 30] end
C_Bank = {
    CanViewBank = function() return canView end,
    FetchPurchasedBankTabData = function() return tabs end,
    ShouldUsePlayerBagsInBank = function() return usesBags end,
}
local ITEMS = {
    [100] = { "Bag", 1 }, [101] = { "Quiver", 2 }, [102] = { "Reagent Bag", 3 }, [103] = { "Herb Bag", 4 },
}
C_Item = { GetItemInfoInstant = function(id)
    local it = ITEMS[id]
    if it then return id, "Container", it[1], "INVTYPE_BAG", it[2], 1, 0 end
end }

local events, messages, sent = {}, {}, {}
local row, tracked = {}, true
local WN = { db = { global = { characters = { K = row } }, profile = {} } }
function WN.RegisterEvent(_, ev, fn) events[ev] = fn end
function WN.RegisterMessage(_, ev, fn) messages[ev] = messages[ev] or {} table.insert(messages[ev], fn) end
function WN:SendMessage(ev, p) sent[#sent + 1] = { ev, p } end
local ns = {
    WarbandNexus = WN, L = {}, INVENTORY_BAGS = { 0, 1, 2, 3, 4, 5 },
    Constants = { EVENTS = { CHARACTER_UPDATED = "CU", CHARACTER_TRACKING_CHANGED = "CT" } },
    CharacterService = {
        ResolveCharactersTableKey = function() return "K" end,
        IsCharacterTracked = function() return tracked end,
    },
}
local function Load(rel) assert(loadstring(ReadFile(rel), "@" .. rel))("WarbandNexus", ns) end
Load("Modules/BagLayoutService.lua")

-- Bags
slots = { [0] = 20, [1] = 36, [2] = 36, [3] = 16, [5] = 38 }
worn = { [1] = 100, [2] = 100, [3] = 101, [5] = 102 }
bankBag, tabs, usesBags, canView = {}, {}, false, true
WN:InitializeBagLayoutService()
RunTimers()
local bags = row.bagLayout and row.bagLayout.bags
check(bags and #bags == 6, "all six bag slots stored", bags and #bags)
check(bags and bags[2].itemID == 100 and bags[2].slots == 36 and bags[4].itemID == 101, "size and bag item per slot")
check(bags and bags[5].slots == 0 and bags[5].itemID == nil, "an empty bag slot is stored as empty")
check(row.bagLayout.bank == nil, "bank is not read while closed")
check(#sent == 1 and sent[1][2].dataType == "bagLayout", "one bagLayout message", #sent)

now = 1100
events.BAG_CONTAINER_UPDATE() events.BAG_CONTAINER_UPDATE()
check(#timers == 1, "container event burst is coalesced", #timers)
RunTimers()
check(#sent == 1 and row.bagLayout.bagsAt == 1100, "unchanged layout: time refreshed, no message")

-- Unreadable states never overwrite the stored layout
slots[0] = 0
events.BAG_CONTAINER_UPDATE()
check(RunTimers() <= 8, "unreadable bags: retries are bounded")
check(row.bagLayout.bags[1].slots == 20, "backpack with 0 slots (not loaded) keeps the stored layout")
slots[0] = 20
slots[1] = 0
events.BAG_CONTAINER_UPDATE() RunTimers()
check(row.bagLayout.bags[2].slots == 36, "bag item without a size yet is not stored")
slots[1] = SECRET
events.BAG_CONTAINER_UPDATE() RunTimers()
check(row.bagLayout.bags[2].slots == 36, "secret size is not stored")
slots[1] = 0
events.BAG_CONTAINER_UPDATE()
table.remove(timers, 1)()
slots[1] = 32
RunTimers()
check(row.bagLayout.bags[2].slots == 32, "retry stores the size once it is readable")

-- Retail bank tabs
slots[6], slots[7] = 98, 98
tabs = { { ID = 6, name = "Gear", icon = 77 }, { ID = 7, name = SECRET, icon = 78 } }
events.BANKFRAME_OPENED() RunTimers()
local bank = row.bagLayout.bank
check(bank and #bank == 2 and bank[1].name == "Gear" and bank[1].icon == 77 and bank[1].slots == 98, "bank tabs: name, icon, size")
check(bank[2].name == nil, "secret tab name dropped")
check(row.bagLayout.bankUsesBags == nil and bank[2].itemID == nil, "retail tabs carry no bag item")
slots[7] = 0
events.BANK_TABS_CHANGED() RunTimers()
check(row.bagLayout.bank[2].slots == 98, "bank tab with 0 slots (not loaded) keeps the stored bank")
tabs = {}
events.BANK_TABS_CHANGED() RunTimers()
check(#row.bagLayout.bank == 2, "empty tab list keeps the stored bank")
canView = false
tabs = { { ID = 6 } }
events.BANK_TABS_CHANGED() RunTimers()
check(#row.bagLayout.bank == 2, "warband-only banker keeps the stored bank")
canView = true
events.BANK_TABS_CHANGED() events.BANKFRAME_CLOSED() RunTimers()
check(#row.bagLayout.bank == 2, "a scan still queued when the bank closes does not read it")

-- WoW Forever bank bags
usesBags = true
tabs = { { ID = 6, name = "" }, { ID = 7 }, { ID = 8 } }
slots[6], slots[7], slots[8] = 24, 16, 0
bankBag = { [1] = 999, [2] = 103 }
events.BANKFRAME_OPENED() RunTimers()
bank = row.bagLayout.bank
check(row.bagLayout.bankUsesBags == true and #bank == 3, "Forever bank recorded")
check(bank[1].itemID == nil and bank[1].slots == 24, "base bank has no bag item (its slot 1 item is ignored)")
check(bank[2].itemID == 103 and bank[2].slots == 16, "bank bag item read at slot = tab index")
check(bank[3].itemID == nil and bank[3].slots == 0, "purchased empty bank bag slot")
events.BANKFRAME_CLOSED()

-- No reagent bag slot on this client
Constants.InventoryConstants.NumReagentBagSlots = 0
check(#ns.BagLayoutService.ReadBags() == 5, "client without a reagent bag slot lists five")
Constants.InventoryConstants.NumReagentBagSlots = 1

-- View
local saved = row.bagLayout
tracked = false
messages.CT[1]() RunTimers()
check(row.bagLayout == nil, "untracking drops the layout")
row.bagLayout, tracked = saved, true
local alt = { bagLayout = { bags = {} } }
WN.db.global.characters.ALT = alt
messages.CT[1](nil, { charKey = "ALT", isTracked = false }) RunTimers()
check(alt.bagLayout == nil and row.bagLayout == saved, "untracking an offline alt drops only its layout")
WN.db.global.characters.ALT = nil

-- Duplicate rows, through the shipped merge
Load("Modules/MigrationService.lua")
local win = { bagLayout = { bags = { "new" }, bagsAt = 9 } }
ns.MigrationService:MergeCharacterRowPreserveWinner(win,
    { bagLayout = { bags = { "old" }, bagsAt = 1, bank = { "bank" }, bankAt = 1, bankUsesBags = true } })
check(win.bagLayout.bags[1] == "new" and win.bagLayout.bank[1] == "bank" and win.bagLayout.bankUsesBags,
    "row merge keeps the newer bags and the only bank record")

-- Settings filter lists only the bank tabs the client can own
local filters = ReadFile("Modules/UI/SettingsUI_Filters.lua")
local countSrc = assert(filters:match("(local bankOptionCount = .-)\n    for i = 1, bankOptionCount do"))
Enum.BagIndex.CharacterBankTab_7 = 12
local function OptionCount(max)
    C_Bank.FetchMaxNumBankTabs = function() return max end
    return assert(loadstring("local personalBankBags = {-1,6,7,8,9,10,11,12,13,14}\n" .. countSrc .. "\nreturn bankOptionCount"))()
end
check(OptionCount(6) == 7 and OptionCount(7) == 8 and OptionCount(9) == 10 and OptionCount(0) == 10,
    "bank filter options follow the client's tab limit", OptionCount(6) .. "/" .. OptionCount(7) .. "/" .. OptionCount(9))

local methods = {}
local function Widget()
    local w = { _shown = true }
    return setmetatable(w, { __index = function(_, k) return methods[k] or (type(k) == "string" and k:match("^%u") and function() end) or nil end })
end
methods.CreateTexture = Widget
methods.SetText = function(s, t) s._text = t end
methods.SetTexture = function(s, t) s._tex = t end
methods.SetScript = function(s, n, fn) s[n .. "_"] = fn end
methods.Show = function(s) s._shown = true end
methods.Hide = function(s) s._shown = false end
methods.IsShown = function(s) return s._shown end
methods.SetParent = function(s, p) s._parent = p end
methods.GetParent = function(s) return s._parent end

local tooltip, vlm
ns.UI = { Factory = {
    CreateContainer = function(_, p) local w = Widget() w._parent = p return w end,
    ApplyRowBackground = function() end,
} }
ns.UI_SetTextColorRole = function() end
ns.UI_SetIcon = function(t, k) t._tex = k return true end
ns.UI_ShowTooltip = function(_, d) tooltip = d end
ns.UI_GetCharKey = function(c) return c.name end
ns.VirtualListModule = {
    ClearVirtualScroll = function() end,
    SetupVirtualList = function(_, _, _, list, opts) vlm = { list = list, opts = opts } return 1 end,
}
local empty
ns.ItemsUI = { _bind = {
    GetLayout = function() return {} end,
    SafeLower = function(s) return (s or ""):lower() end,
    CompareCharNameLower = function(a, b) return a.name < b.name end,
    FontManager = { CreateFontString = Widget },
    ShowItemsSearchEmptyState = function() empty = "search" return 1 end,
    ShowItemsResultsEmptyState = function(_, key) empty = key return 1 end,
} }
ns.CharacterService.SortCharacterRosterList = nil
Load("Modules/UI/ItemsUI_BagSizesDraw.lua")
local View = ns.ItemsUI.BagSizes
local alpha = { name = "Alpha", realm = "R", classFile = "HUNTER", bagLayout = saved }
local retail = { name = "Beta", realm = "R", bagLayout = { bagsAt = 5, bags = { { id = 0, slots = 16 } },
    bank = { { id = 6, slots = 98, name = "Gear", icon = 77 }, { id = 7, slots = 98 } } } }
local fresh = { name = "Fresh", realm = "R" }
WN.GetAllCharacters = function() return { fresh, retail, alpha, { name = "Gone", isTracked = false } } end

check(View.DescribeTypes(saved.bags) == "Bag x2, Quiver x1, Reagent Bag x1", "types grouped in words", View.DescribeTypes(saved.bags))
local chars = View.CollectCharacters(WN)
check(#chars == 3 and chars[1] == alpha, "tracked characters only, sorted", #chars)
local n, bagSlots, bankSlots = View.SumLayouts(chars)
check(n == 2 and bagSlots == 20 + 32 + 36 + 16 + 38 + 16 and bankSlots == 40 + 196, "totals", n .. "/" .. bagSlots .. "/" .. bankSlots)
local list, endY = View.BuildFlatList(chars, "", 0)
check(#list == 3 and endY == list[3].yOffset + list[3].height, "one row per character")
check(list[1].bank.text == "Herb Bag x1" and list[2].bank.text == "2 tabs", "bank text: bag types on Forever, tab count on Retail")
check(list[3].bags.missing and list[3].bank.missing, "unrecorded character says so instead of showing 0")
check(#View.BuildFlatList(chars, "quiver", 0) == 1 and #View.BuildFlatList(chars, "beta", 0) == 1, "search by bag type and by name")

WN.UI = { mainFrame = Widget() }
local host = Widget()
WN:DrawBagSizesResults(host, 0, 800, "")
local r = vlm.opts.createRowFn(host)
vlm.opts.populateRowFn(r, vlm.list[1])
check(r.bagLine.cells[4].count._text == "16" and r.bagLine.cells[4].icon._tex == 2, "quiver cell shows its size and icon")
check(r.bagLine.label._text == "Bags: 142", "line label shows the total", r.bagLine.label._text)
r.bagLine.cells[4].OnEnter_(r.bagLine.cells[4])
check(tooltip.type == "item" and tooltip.itemID == 101, "bag cell opens the bag item tooltip")
r.bagLine.cells[5].OnEnter_(r.bagLine.cells[5])
check(tooltip.title == "Empty bag slot", "empty slot tooltip", tooltip.title)
vlm.opts.populateRowFn(r, vlm.list[2])
check(r.bagLine.cells[1]._shown and not r.bagLine.cells[2]._shown, "a reused row hides the previous character's extra cells")
vlm.opts.releaseRowFn(r) vlm.opts.releaseRowFn(r)
check(#host._wnBagSizesPool.free == 1, "a row released twice enters the pool once", #host._wnBagSizesPool.free)
WN:DrawBagSizesResults(host, 0, 800, "zzz")
check(empty == "search", "no match shows the search card")
WN.GetAllCharacters = function() return {} end
WN:DrawBagSizesResults(host, 0, 800, "")
check(empty == "items_bagsizes", "no characters shows the empty card")

-- Personal bank list: tabs 7-9 are scanned on clients that have them
local core = ReadFile("Core.lua")
local block = assert(core:match("(local PERSONAL_BANK_BAGS = {}.-)\n%-%- Character Inventory Bags"))
local function BankBags(index)
    return assert(loadstring("local BAG_INDEX = Enum.BagIndex\n" .. block .. "\nreturn PERSONAL_BANK_BAGS"))(index)
end
Enum = { BagIndex = { AccountBankTab_1 = 15, CharacterBankTab_7 = 12, CharacterBankTab_8 = 13, CharacterBankTab_9 = 14 } }
check(table.concat(BankBags(), ",") == "-1,6,7,8,9,10,11,12,13,14", "bank tabs 7-9 included", table.concat(BankBags(), ","))
Enum = { BagIndex = { AccountBankTab_1 = 12 } }
check(table.concat(BankBags(), ",") == "-1,6,7,8,9,10,11", "older bag numbering keeps bag 12 out of the personal bank")

-- Vault button: a bag layout change must not rebuild the vault roster
local ignored = assert(loadstring("return " .. ReadFile("Modules/VaultButton.lua"):match("local IGNORED = (%b{})")))()
check(ignored.bagLayout == true, "vault button ignores bagLayout updates")

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
