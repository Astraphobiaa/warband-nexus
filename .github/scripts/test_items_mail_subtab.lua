#!/usr/bin/env lua5.1
--[[
    Bank > Mail sub-tab (Modules/UI/ItemsUI_MailDraw.lua).

    Each tracked character's saved mailbox (char.mailSnapshot.messages, MailSnapshotService v2) is shown
    as character header -> one sub-header per mail -> one row per attachment. The tab must:
      - list only tracked characters that have saved mail
      - nest the three levels (x indent 0 / 1 / 2 steps) with ascending y
      - drop a collapsed header's content, keep the header itself
      - search sender / subject (whole mail) and attachment names (only the matching attachments),
        opening collapsed headers while a query is active
      - total mails, attachments, gold and the newest scan time for the gold / stats line
    and be wired into the Bank sub-tab bar, the results dispatch, the stats line and the gold display.

    Loads the shipped file over stubs for its ItemsUI bind table and MailSnapshot readers.
]]

local passed, failed = 0, 0
local function check(cond, msg, detail)
    if cond then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print("  FAIL " .. msg .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
    end
end

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load

local function ReadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    return src
end

issecretvalue = function() return false end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
C_Timer = { After = function(_, fn) fn() end }

local BASE = 15
local WN = {}
local ns = {
    WarbandNexus = WN,
    L = {},
    ItemsUI = {
        _bind = {
            GetLayout = function() return { SECTION_COLLAPSE_HEADER_HEIGHT = 36, minBottomSpacing = 0 } end,
            BASE_INDENT = BASE,
            SECTION_SPACING = 8,
            STORAGE_ROW_HEIGHT = 26,
            STORAGE_ROW_STRIDE = 30,
            CompareCharNameLower = function(a, b) return a.name:lower() < b.name:lower() end,
            SafeLower = function(s) return (s or ""):lower() end,
            ItemsDimMarkup = function(s) return "<dim>" .. s .. "</dim>" end,
        },
    },
    StorageSectionLayout = { GetTypeSectionHeaderHeight = function() return 32 end },
    UI_GetCharKey = function(char) return char.name .. "-" .. char.realm end,
    UI_FormatMoney = function(copper) return "<" .. tostring(copper) .. "c>" end,
    MailSnapshot = {
        NormalizeMailSnapshot = function(snap) return snap end,
        ResolveDisplaySender = function(msg) return msg.sender or "Unknown" end,
        SumMailSnapshotGold = function(messages)
            local t = 0
            for i = 1, #messages do t = t + (messages[i].money or 0) end
            return t
        end,
        ResolveMessageExpiresAt = function(msg) return msg.expiresAt end,
        FormatMailTimeRemaining = function(at) return at and (tostring(at) .. "D") or nil end,
    },
}

local rel = "Modules/UI/ItemsUI_MailDraw.lua"
local chunk = assert(loadstring(ReadFile(rel), "@" .. rel))
local ok, err = pcall(chunk, "WarbandNexus", ns)
check(ok, "mail draw file loads", err)
local Mail = ns.ItemsUI.Mail
assert(Mail and Mail.BuildMailFlatList, "ns.ItemsUI.Mail not exported")
check(type(WN.DrawMailResults) == "function", "WarbandNexus:DrawMailResults defined")

local alpha = { name = "Alpha", realm = "R", classFile = "MAGE", mailSnapshot = { scannedAt = 100, messages = {
    { sender = "Auction House", subject = "Auction won: Linen Cloth", money = 0, expiresAt = 3,
      items = { { name = "Linen Cloth", itemID = 2589, count = 20 } } },
    { sender = "Bob", subject = "Gold and mats", money = 5000, cod = 0, expiresAt = 20,
      items = { { name = "Copper Ore", itemID = 2770, count = 5 }, { name = "Tin Ore", itemID = 2771, count = 2 } } },
} } }
local beta = { name = "beta", realm = "R", classFile = "WARRIOR", mailSnapshot = { scannedAt = 300, messages = {
    { sender = "Carol", subject = "COD parcel", cod = 1200, expiresAt = 2, items = { { name = "Silk Cloth", itemID = 4306, count = 1 } } },
    { sender = "Customer Support", subject = "Your Item Restoration", expiresAt = 9 },
} } }
local empty = { name = "Empty", realm = "R", mailSnapshot = { scannedAt = 50, messages = {} } }
local untracked = { name = "Gone", realm = "R", isTracked = false, mailSnapshot = { messages = { { sender = "X" } } } }
local noSnap = { name = "Fresh", realm = "R" }

local addon = { GetAllCharacters = function() return { beta, empty, untracked, noSnap, alpha } end }
local chars = Mail.CollectMailCharacters(addon)
local names = {}
for i = 1, #chars do names[#names + 1] = chars[i].name end
check(table.concat(names, ",") == "Alpha,beta", "only tracked characters with saved mail, name-sorted", table.concat(names, ","))

-- Full tree
local flat, endY, nMails, nAtt = Mail.BuildMailFlatList(chars, {}, "", 0)
local shape = {}
for i = 1, #flat do
    local e = flat[i]
    shape[#shape + 1] = (e.type == "row") and ("r" .. e.xOffset) or ((e.kind == "character" and "C" or "M") .. e.xOffset)
end
check(table.concat(shape, " ") == "C0 M15 r15 M15 r15 r15 C0 M15 r15 M15",
    "character -> mail -> attachment nesting; attachment rows line up with their mail", table.concat(shape, " "))
check(nMails == 4 and nAtt == 4, "4 mails and 4 attachments shown", nMails .. "/" .. nAtt)
local ascending = true
for i = 2, #flat do
    if flat[i].yOffset < flat[i - 1].yOffset + flat[i - 1].height then ascending = false end
end
check(ascending, "entries stack without overlap")
check(endY >= flat[#flat].yOffset + flat[#flat].height, "end y covers the last entry", endY)
check(flat[1].height == 36 and flat[2].height == 32, "character header 36, mail sub-header 32")
check(flat[1].label:find("<dim>2 mail</dim>", 1, true) and flat[1].label:find("<5000c>", 1, true),
    "character header shows mail count and mail gold", flat[1].label)
check(flat[1].char == alpha, "character header carries the character (class crest)")
local bobHdr = flat[4]
check(bobHdr.label:find("Bob", 1, true) and bobHdr.label:find("<dim>Gold and mats</dim>", 1, true)
    and bobHdr.label:find("<5000c>", 1, true) and bobHdr.label:find("20D", 1, true)
    and bobHdr.label:find("<dim>2 item(s)</dim>", 1, true),
    "mail sub-header shows sender, subject, contents, gold and time left", bobHdr.label)
check(bobHdr.empty == false and flat[10].empty == true and flat[10].label:find("<dim>No attachments</dim>", 1, true),
    "a mail without attachments is flagged empty and says so", flat[10].label)
check(flat[8].label:find("COD <1200c>", 1, true), "COD mail shows its COD amount", flat[8].label)
check(flat[3].item.name == "Linen Cloth" and flat[3].rowPaintHeight == 26, "attachment row carries the saved item")

-- Collapse
local collapsed = { ["mail:Alpha-R"] = true }
local cflat = Mail.BuildMailFlatList(chars, collapsed, "", 0)
check(#cflat == 5 and cflat[1].isCollapsed == true and cflat[2].kind == "character",
    "collapsed character keeps only its header", #cflat)
local mflat = Mail.BuildMailFlatList(chars, { [flat[4].key] = true }, "", 0)
check(flat[4].key == "mail:Alpha-R:20:Bob", "mail key follows expiry + sender, not inbox position", flat[4].key)
check(#mflat == 8 and mflat[4].isCollapsed == true and mflat[5].kind == "character",
    "collapsed mail drops its attachment rows", #mflat)

-- Search
Mail.collapsed["mail:Alpha-R"] = true
local searchTbl = Mail.CollapseTableFor("ore")
check(searchTbl ~= Mail.collapsed and next(searchTbl) == nil, "a new query starts with every header open")
searchTbl["x"] = true
check(Mail.CollapseTableFor("ORE") == searchTbl, "same query keeps clicks made during the search")
check(next(Mail.CollapseTableFor("tin")) == nil, "another query starts open again")
check(Mail.CollapseTableFor("") == Mail.collapsed, "clearing the query returns to the browse state")
local sflat, _, sm, sa = Mail.BuildMailFlatList(chars, Mail.CollapseTableFor("ore"), "ore", 0)
local sshape = {}
for i = 1, #sflat do sshape[#sshape + 1] = sflat[i].type == "row" and sflat[i].item.name or sflat[i].kind end
check(table.concat(sshape, ",") == "character,mail,Copper Ore,Tin Ore",
    "attachment search keeps only matching attachments and opens collapsed headers", table.concat(sshape, ","))
check(sm == 1 and sa == 2, "search counts", sm .. "/" .. sa)
local bflat = Mail.BuildMailFlatList(chars, {}, "bob", 0)
check(#bflat == 4 and bflat[4].item.name == "Tin Ore", "sender search keeps the whole mail", #bflat)
local jflat, _, jm = Mail.BuildMailFlatList(chars, {}, "cod parcel", 0)
check(jm == 1 and jflat[1].char == beta, "subject search", jm)
local _, _, zm = Mail.BuildMailFlatList(chars, {}, "nothing here", 0)
check(zm == 0, "no match shows no mail", zm)

-- Totals for the gold / stats line
local mails, att, gold, last = Mail.SumMail(chars)
check(mails == 4 and att == 4 and gold == 5000 and last == 300, "totals: mails, attachments, gold, newest scan",
    table.concat({ mails, att, gold, last }, "/"))

-- Header click: rebuild the model and re-window the same list (no full results redraw from the
-- header's own OnClick; that path left the mail headers unclickable in game, 2026-12-07).
local function Frame()
    local f = { _shown = true, _h = 0 }
    return setmetatable(f, { __index = function(t, k)
        if k == "GetParent" then return function(self) return self._parent end end
        if k == "SetParent" then return function(self, p) self._parent = p end end
        if k == "SetHeight" then return function(self, h) self._h = h end end
        if k == "Show" then return function(self) self._shown = true end end
        if k == "Hide" then return function(self) self._shown = false end end
        if k == "IsShown" or k == "IsVisible" then return function(self) return self._shown end end
        if type(k) == "string" and k:match("^%u") then return function() end end
        return nil
    end })
end
local setupOpts, repaints, redraws = nil, 0, 0
ns.VirtualListModule = {
    ClearVirtualScroll = function() end,
    SetupVirtualList = function(_, container, _, flatList, opts)
        setupOpts = opts
        container._vlm_flatList = flatList
        return 1
    end,
    RepaintVisible = function() repaints = repaints + 1 end,
}
ns.UI_GetItemsSubTab = function() return "mail" end
ns.UI_GetIconFile = function() return 1 end
ns.UI_RebindCollapsibleHeader = function(h, _, _, onToggle) h._onToggle = onToggle end
ns.UI_CreateCollapsibleHeader = function(parent, _, _, _, onToggle)
    local h = Frame()
    h._parent = parent
    h._onToggle = onToggle
    return h, nil, nil
end
ns.ItemsUI._bind.SyncItemsTabScrollChrome = function() end
WN.UI = { mainFrame = Frame() }
WN.GetAllCharacters = function() return { alpha, beta } end
WN.RedrawItemsResultsOnly = function() redraws = redraws + 1 end
Mail.collapsed["mail:Alpha-R"] = nil
local results = Frame()
local drewOk, drewErr = pcall(WN.DrawMailResults, WN, results, 0, 800, "")
check(drewOk and setupOpts and setupOpts.virtualHeaders == true, "DrawMailResults sets up a virtual-header list", drewErr)
local before = #results._vlm_flatList
local bobEntry = results._vlm_flatList[4]
local hdr = setupOpts.acquireHeaderFn(results, bobEntry)
check(hdr and hdr._wnSectionPooled == true, "mail headers are pool-owned (not sent to the recycle bin)")
hdr._onToggle(false, hdr)
check(redraws == 0, "collapsing a mail does not redraw the whole results body", redraws)
check(repaints == 1 and #results._vlm_flatList == before - 2, "collapsing a mail re-windows the rebuilt model",
    repaints .. " repaint(s), " .. before .. " -> " .. #results._vlm_flatList)
hdr._onToggle(true, hdr)
check(#results._vlm_flatList == before and redraws == 0, "expanding it again brings its rows back", #results._vlm_flatList)
local emptyEntry = results._vlm_flatList[#results._vlm_flatList]
local chevron = Frame()
local ehdr = setupOpts.acquireHeaderFn(results, emptyEntry)
ehdr._wnCollExpandIcon = chevron
setupOpts.releaseHeaderFn(ehdr)
ehdr = setupOpts.acquireHeaderFn(results, emptyEntry)
check(emptyEntry.empty and chevron._shown == false, "a mail without attachments shows no chevron")
local repaintsBefore = repaints
ehdr._onToggle(false, ehdr)
check(repaints == repaintsBefore and ehdr._wnCollExpanded == true, "clicking a mail without attachments changes nothing")

-- Wiring
local items = ReadFile("Modules/UI/ItemsUI.lua")
check(items:find('{ key = "mail", label = (ns.L and ns.L["ITEMS_SUBTAB_MAIL"]) or "Mail", iconKey = "mail" }', 1, true),
    "Bank sub-tab bar lists Mail")
check(items:find('if currentItemsSubTab == "mail" then\n        if SearchResultsRenderer', 1, true)
    and items:find("return self:DrawMailResults(parent, yOffset, width, itemsSearchText)", 1, true),
    "results dispatch sends Mail to DrawMailResults")
check(items:find('return attachments, attachments, nil, lastScan,', 1, true), "stats line: attachments, no slot capacity")
check(select(2, items:gsub('currentItemsSubTab == "mail" then\n        local Mail', "")) == 2,
    "header gold chain shows mail gold (stats + gold)")
local storage = ReadFile("Modules/UI/ItemsUI_StorageDraw.lua")
check(storage:find('elseif currentItemsSubTab == "mail" then\n        local Mail', 1, true),
    "sub-tab switch gold display shows mail gold")
local toc = ReadFile("WarbandNexus.toc")
local a, b = toc:find("ItemsUI_StorageDraw.lua", 1, true), toc:find("ItemsUI_MailDraw.lua", 1, true)
check(a and b and b > a, "TOC loads the mail draw after the storage draw")

print(string.format("\ntest_items_mail_subtab: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
