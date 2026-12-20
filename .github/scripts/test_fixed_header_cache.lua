#!/usr/bin/env lua
--[[
    Regression test: Currency and Settings reuse their fixedHeader chrome across paints (2026-12-11).

    PopulateContent parks every fixedHeader child in the recycle bin before each tab draw
    (UI_TabHost.lua). WoW frames are never freed, so a tab that builds its header per paint leaks
    those frames for the session. Currency built a title card, a ShowZero toolbar button and a
    search box on every paint (each WN_CURRENCY_UPDATED while open, tab switch, resize); Settings
    built a title card. Both now cache the header on the main frame like Statistics / Reputation,
    re-place it every paint and re-bind the per-paint state (subtitle, ShowZero label + visibility,
    search text). A theme / Classic / accent change builds the header once more (Gear pattern).

    Loads the shipped CurrencyUI.lua and SettingsUI.lua under wow_stub.lua with fake frames and
    counts factory calls across simulated PopulateContent teardowns.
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
dofile(SCRIPT_DIR .. "/wow_stub.lua")

local function LoadFile(rel, ns)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    local chunk, err = loadstring((src:gsub("^\239\187\191", "")), "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

-- Fake frames: PascalCase methods not defined below are no-ops; data fields stay nil.
local noop = function() end
local Frame = {}
local FrameMT = { __index = function(_, k)
    local v = Frame[k]
    if v ~= nil then return v end
    if type(k) == "string" and k:match("^[A-Z]") then return noop end
    return nil
end }
local function NewFrame(parent)
    local f = setmetatable({ _children = {}, _shown = true, _h = 0, _w = 0, _scripts = {} }, FrameMT)
    if parent then f:SetParent(parent) end
    return f
end
function Frame:SetParent(p)
    local old = self._parent
    if old then
        for i = #old._children, 1, -1 do if old._children[i] == self then table.remove(old._children, i) end end
    end
    self._parent = p
    if p then p._children[#p._children + 1] = self end
end
function Frame:GetParent() return self._parent end
function Frame:GetChildren() return unpack(self._children) end
function Frame:GetRegions() return end
function Frame:Hide() self._shown = false end
function Frame:Show() self._shown = true end
function Frame:IsShown() return self._shown end
function Frame:SetHeight(h) self._h = h end
function Frame:GetHeight() return self._h end
function Frame:SetWidth(w) self._w = w end
function Frame:GetWidth() return self._w end
function Frame:SetScript(name, fn) self._scripts[name] = fn end
function Frame:GetScript(name) return self._scripts[name] end
function Frame:GetObjectType() return "Frame" end
function Frame:SetText(t) self._text = t end
function Frame:GetText() return self._text end
function Frame:GetStringWidth() return #(self._text or "") * 6 end
function Frame:HasFocus() return self._focus == true end

-- UI_TabHost PopulateContent teardown of the fixedHeader (UI_TabHost.lua: children -> recycle bin).
local function TeardownFixedHeader(fixedHeader, bin)
    local kids = { fixedHeader:GetChildren() }
    for i = 1, #kids do
        kids[i]:Hide()
        kids[i]:SetParent(bin)
    end
    fixedHeader:SetHeight(1)
end

local function CountShownChildren(f)
    local n = 0
    for i = 1, #f._children do if f._children[i]._shown then n = n + 1 end end
    return n
end

-- Shared chrome stubs; `counts` tracks every frame-building factory call.
local function StubChrome(ns, counts, theme)
    ns.UI_HEX = setmetatable({}, { __index = function() return "|cffffffff" end })
    ns.UI_COLORS = { accent = { 1, 0.5, 0 }, red = { 1, 0, 0 }, green = { 0, 1, 0 }, border = { 1, 1, 1 } }
    ns.UI_LAYOUT = { PAGE_STACK = { BODY_TOP = 8, SEARCH_HEIGHT = 32, BLOCK_GAP = 8 } }
    ns.FontManager = { CreateFontString = function(_, parent) return NewFrame(parent) end }
    ns.UI_SetTextColorRole = noop
    ns.UI_IsLightMode = function() return theme.light end
    ns.UI_IsClassicMode = function() return theme.classic end
    ns.UI_GetTextRoleHex = function(role) return "|cff" .. theme.hexPrefix .. role end
    ns.UI.Factory = { CreateContainer = function(_, parent) return NewFrame(parent) end }
    ns.UI_BeginTabChromeLayout = function(mf)
        return { headerParent = mf.fixedHeader, yOffset = 4, side = 12 }
    end
    ns.UI_PageStack_Place = function(chrome, frame, height)
        if frame:GetParent() ~= chrome.headerParent then frame:SetParent(chrome.headerParent) end
        if height then frame:SetHeight(height) end
        chrome.yOffset = chrome.yOffset + (height or frame:GetHeight() or 0) + 8
        return chrome.yOffset
    end
    ns.UI_CommitTabFixedHeader = function(mf, y) mf.fixedHeader:SetHeight(y) end
    ns.UI_CreateStandardTabTitleCard = function(headerParent, opts)
        counts.titleCard = counts.titleCard + 1
        local card = NewFrame(headerParent)
        card:SetHeight(64)
        card._tabKey = opts.tabKey
        local textContainer = NewFrame(card)
        local titleFs, subtitleFs = NewFrame(textContainer), NewFrame(textContainer)
        titleFs:SetText(opts.titleText)
        subtitleFs:SetText(opts.subtitleText)
        card._subtitleFs = subtitleFs
        return card, NewFrame(card), textContainer, titleFs, subtitleFs
    end
    ns.UI_LayoutTitleCardTextStack = function(textContainer) counts.relayout = counts.relayout + 1; return textContainer end
end

-- =====================================================================================
-- A phase that errors (e.g. no cache on the pre-fix code) counts as one failure; the next still runs.
local function RunPhase(title, fn)
    print(title)
    local ok, err = pcall(fn)
    if not ok then
        failed = failed + 1
        print("  FAIL phase aborted: " .. tostring(err))
    end
end

RunPhase("Phase 1: Currency header built once, re-placed and re-bound on every paint", function()
    local counts = { titleCard = 0, button = 0, searchBox = 0, relayout = 0 }
    local theme = { light = false, classic = false, hexPrefix = "aa" }
    local ns = { UI = {}, Constants = { EVENTS = { UI_MAIN_REFRESH_REQUESTED = "WN_UI_MAIN_REFRESH_REQUESTED" } } }
    StubChrome(ns, counts, theme)
    local sent = {}
    local WN = {
        db = { profile = { currencyShowZero = true, modulesEnabled = {} }, global = {} },
        RegisterMessage = noop,
        SendMessage = function(_, msg, payload) sent[#sent + 1] = { msg = msg, payload = payload } end,
    }
    ns.WarbandNexus = WN
    local query = ""
    ns.SearchStateManager = {
        GetQuery = function() return query end,
        SetSearchQuery = function(_, _, text) query = text end,
    }
    ns.SearchResultsRenderer = { PrepareContainer = noop }
    ns.UI_LIST_ROW_COLUMNS = { textGap = 4, currency = { nameLeft = 30, amountRightPad = 8 } }
    ns.UI_CreateDBVersionBadge = function(parent) return NewFrame(parent) end
    ns.UI_HideEmptyStateCard = noop
    ns.UI_PageStack_AnchorBody = noop
    ns.UI_SyncMainTabScrollChrome = noop
    ns.UI_AnchorTitleToolbarControlRight = noop
    ns.UI_CreateTitleToolbarTextButton = function(parent, opts)
        counts.button = counts.button + 1
        local btn = NewFrame(parent)
        btn._toolbarLabel = NewFrame(btn)
        btn._toolbarLabel:SetText(opts.text)
        return btn, btn._toolbarLabel
    end
    local searchCallbacks = {}
    ns.UI_CreateSearchBox = function(parent, _, _, onTextChanged, _, initialValue)
        counts.searchBox = counts.searchBox + 1
        local container = NewFrame(parent)
        local edit = NewFrame(container)
        edit:SetText(initialValue or "")
        container._wnSearchPlaceholder = NewFrame(edit)
        container._edit = edit
        searchCallbacks[#searchCallbacks + 1] = onTextChanged
        return container
    end
    LoadFile("Modules/UI/CurrencyUI.lua", ns)
    WN.DrawCurrencyList = function() return 10 end
    WN.RedrawCurrencyResultsOnly = noop

    local bin = NewFrame(nil)
    local mf = NewFrame(nil)
    mf.fixedHeader = NewFrame(mf)
    mf.scroll = NewFrame(mf)
    local sc = NewFrame(mf)
    sc.currencyUpdateHandler = true
    WN.UI = { mainFrame = mf }

    local function paint()
        TeardownFixedHeader(mf.fixedHeader, bin)
        return WN:DrawCurrencyTab(sc)
    end

    paint()
    local hc = mf._currencyFixedHeaderCache
    local headerH = mf.fixedHeader:GetHeight()
    assert_eq(counts.titleCard .. "/" .. counts.button .. "/" .. counts.searchBox, "1/1/1", "first paint builds title card, ShowZero button, search box")
    assert_eq(CountShownChildren(mf.fixedHeader), 2, "first paint: title card + search box shown in fixedHeader")

    for _ = 1, 5 do paint() end
    assert_eq(counts.titleCard .. "/" .. counts.button .. "/" .. counts.searchBox, "1/1/1", "five repaints build no new header frames")
    assert_eq(#bin._children, 0, "nothing left parked in the recycle bin after a repaint")
    assert_eq(CountShownChildren(mf.fixedHeader), 2, "repaint: same two header blocks shown")
    assert_eq(mf.fixedHeader:GetHeight(), headerH, "repaint: fixedHeader height matches the first paint")
    assert_eq(hc and hc.searchBox and hc.searchBox._shown, true, "cached search box shown again")

    -- ShowZero: click toggles the saved flag; the reused button keeps the matching label.
    local btn = hc and hc.showZeroBtn
    btn._scripts.OnClick(btn)
    assert_eq(WN.db.profile.currencyShowZero, false, "click 1: saved flag -> false")
    assert_eq(btn._toolbarLabel._text, "Show Empty", "click 1: label -> Show Empty")
    assert_eq(sent[#sent] and sent[#sent].payload.tab, "currency", "click 1: refresh requested for currency")
    paint()
    assert_eq(btn._toolbarLabel._text, "Show Empty", "repaint after click: label still Show Empty")
    assert_eq(btn._w, #"Show Empty" * 6 + 24, "repaint after click: width refit to the label (autoWidth)")
    btn._scripts.OnClick(btn)
    assert_eq(WN.db.profile.currencyShowZero, true, "click 2 on the reused button: saved flag -> true")
    paint()
    assert_eq(btn._toolbarLabel._text, "Hide Empty", "repaint after click 2: label Hide Empty")
    WN.db.profile.currencyShowZero = false
    paint()
    assert_eq(btn._toolbarLabel._text, "Show Empty", "flag changed elsewhere: label follows the saved flag")

    -- Subtitle carries theme text hex: re-set on reuse.
    theme.hexPrefix = "bb"
    paint()
    local sub = hc.titleCard._subtitleFs._text or ""
    assert_eq(sub:find("|cffbbDim", 1, true) ~= nil, true, "reused subtitle re-set with the current text hex")

    -- Module disabled: button hidden, search box not shown; re-enabled: both back, still no new frames.
    WN.db.profile.modulesEnabled.currencies = false
    ns.UI_CreateDisabledModuleCard = function() return 50 end
    paint()
    assert_eq(btn._shown, false, "module disabled: ShowZero button hidden")
    assert_eq(hc.searchBox._shown, false, "module disabled: search box hidden")
    WN.db.profile.modulesEnabled.currencies = nil
    paint()
    assert_eq(btn._shown and hc.searchBox._shown, true, "module re-enabled: button + search box shown")

    -- Direct draw while loading (ScheduleCurrencyLoadingDraw: no teardown) hides the cached search row.
    ns.CurrencyLoadingState = { isLoading = true }
    ns.UI_CreateLoadingStateCard = function() return 40 end
    WN:DrawCurrencyTab(sc)
    assert_eq(hc.searchBox._shown, false, "loading draw: cached search box hidden")
    ns.CurrencyLoadingState = nil
    paint()
    assert_eq(hc.searchBox._shown, true, "after loading: search box shown again")

    -- Search: callback still drives the query; reused box re-seeded from the saved query.
    searchCallbacks[1]("gold")
    assert_eq(query, "gold", "cached search box callback writes the currency query")
    hc.searchBox._edit:SetText("gol")   -- typed text whose debounce was cancelled by the teardown hide
    paint()
    assert_eq(hc.searchBox._edit._text, "gold", "reused search box shows the saved query (fresh-build parity)")
    hc.searchBox._edit:SetText("GOLD")
    paint()
    assert_eq(hc.searchBox._edit._text, "GOLD", "same query in other case: typed text kept")

    -- Theme / Classic / accent change rebuilds once.
    theme.light = true
    paint()
    assert_eq(counts.titleCard .. "/" .. counts.button .. "/" .. counts.searchBox, "2/2/2", "theme change: header rebuilt once")
    paint()
    assert_eq(counts.titleCard, 2, "after theme change: reused again")
    ns.UI_COLORS.accent = { 0, 1, 0 }
    paint()
    assert_eq(counts.titleCard, 3, "accent change: header rebuilt once")
    assert_eq(CountShownChildren(mf.fixedHeader), 2, "after rebuilds: still exactly two header blocks shown")
end)

-- =====================================================================================
RunPhase("Phase 2: Settings title card built once; subtitle follows the active panel", function()
    local counts = { titleCard = 0, button = 0, searchBox = 0, relayout = 0 }
    local theme = { light = false, classic = false, hexPrefix = "aa" }
    local ns = { UI = {}, Constants = { EVENTS = {} } }
    StubChrome(ns, counts, theme)
    ns.WarbandNexus = { db = { profile = {} } }
    ns.UI_LAYOUT.MAIN_SHELL = {}
    _G.LibStub = function() return nil end
    LoadFile("Modules/UI/SettingsUI.lua", ns)
    local panel = "general"
    ns.SettingsUI = ns.SettingsUI or {}
    ns.SettingsUI.GetActivePanel = function() return panel end
    ns.SettingsUI.PanelDescription = function(p) return "desc:" .. p end

    local bin = NewFrame(nil)
    local mf = NewFrame(nil)
    mf.fixedHeader = NewFrame(mf)
    _G.WarbandNexusFrame = mf
    -- Body build is out of scope: stop right after the header block.
    local parent = NewFrame(mf)
    parent.GetWidth = function() error("STOP_AFTER_HEADER", 0) end

    local function paint()
        TeardownFixedHeader(mf.fixedHeader, bin)
        local ok, err = pcall(ns.WarbandNexus.DrawSettingsTab, ns.WarbandNexus, parent)
        return ok or err == "STOP_AFTER_HEADER", err
    end

    local ok, err = paint()
    assert_eq(ok, true, "DrawSettingsTab reaches the body" .. (ok and "" or (": " .. tostring(err))))
    local hc = mf._settingsFixedHeaderCache
    local headerH = mf.fixedHeader:GetHeight()
    assert_eq(counts.titleCard, 1, "first paint builds one title card")
    for _ = 1, 5 do paint() end
    assert_eq(counts.titleCard, 1, "five repaints build no new title card")
    assert_eq(#bin._children, 0, "nothing left parked in the recycle bin")
    assert_eq(CountShownChildren(mf.fixedHeader), 1, "one title card shown")
    assert_eq(mf.fixedHeader:GetHeight(), headerH, "fixedHeader height matches the first paint")

    panel = "appearance"
    paint()
    assert_eq(hc and hc.subtitleFs and hc.subtitleFs._text, "desc:appearance", "panel switch: reused subtitle re-set")
    assert_eq(counts.relayout >= 1, true, "panel switch: text stack re-laid out")

    theme.classic = true
    paint()
    assert_eq(counts.titleCard, 2, "Classic change: title card rebuilt once")
    assert_eq(CountShownChildren(mf.fixedHeader), 1, "after rebuild: one title card shown")
    _G.WarbandNexusFrame = nil
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
