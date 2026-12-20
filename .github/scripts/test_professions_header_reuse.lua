#!/usr/bin/env lua5.1
--[[
    Professions tab repaint must not leak header frames or allocate per-row script closures.

    UI_TabHost (PopulateContent) parks every fixedHeader child in the recycle bin on each full
    populate. DrawProfessionsTab must re-adopt its cached title card (with the sort + Columns buttons)
    instead of building a new set each paint, re-bind the per-paint subtitle, and rebuild only when
    the profile tables the sort button is bound to change (profile switch / reset).

    Row widgets (Open button, favorite star, row hover, Forever secondary-skill hit frames) must get
    the same shared script function on every paint, reading their per-row data from the frame.

    Loads the shipped ProfessionsUI.lua + ProfessionsUI_DrawTab.lua over an inert global stub (same
    approach as test_forever_professions_tab.lua).
]]

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print("  FAIL " .. msg)
    end
end

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load

local auto
auto = setmetatable({}, {
    __index = function() return auto end,
    __newindex = function() end,
    __call = function() return auto end,
    __concat = function() return "" end,
    __add = function() return 0 end, __sub = function() return 0 end,
    __mul = function() return 0 end, __div = function() return 0 end,
    __unm = function() return 0 end, __lt = function() return false end,
    __le = function() return false end, __len = function() return 0 end,
})

-- Minimal frame: records parent, shown state, scripts and the RIGHT anchor; other methods are no-ops.
local Frame = {}
local function noop() end
local function NewFrame(parent)
    return setmetatable({ _parent = parent, _shown = true, _scripts = {}, _points = {} }, Frame)
end
Frame.__index = function(_, k)
    local m = rawget(Frame, k)
    if m then return m end
    -- Unknown methods (PascalCase) are no-ops; unknown fields stay nil.
    if type(k) == "string" and k:match("^%u") then return noop end
    return nil
end
function Frame:SetParent(p) self._parent = p end
function Frame:GetParent() return self._parent end
function Frame:Show() self._shown = true end
function Frame:Hide() self._shown = false end
function Frame:IsShown() return self._shown end
function Frame:SetScript(k, fn) self._scripts[k] = fn end
function Frame:GetScript(k) return self._scripts[k] end
function Frame:SetText(t) self._text = t end
function Frame:GetText() return self._text end
function Frame:GetHeight() return 64 end
function Frame:GetWidth() return 800 end
function Frame:GetFrameLevel() return 1 end
function Frame:SetPoint(p, rel, relP, x, y) self._points[p] = { rel, relP, x, y } end
function Frame:ClearAllPoints() self._points = {} end

local function Load(forever)
    local env = {}
    for _, k in ipairs({ "string", "table", "math", "pairs", "ipairs", "type", "tostring", "tonumber",
        "select", "next", "pcall", "xpcall", "error", "assert", "setmetatable", "getmetatable", "rawget",
        "rawset", "rawequal", "unpack", "print", "coroutine", "os", "debug", "setfenv", "getfenv" }) do
        env[k] = _G[k]
    end
    env.unpack = env.unpack or table.unpack
    env.format = string.format
    env.issecretvalue = function() return false end
    env.table = setmetatable({ wipe = function(t) for k in pairs(t) do t[k] = nil end return t end }, { __index = table })
    env._G = env
    setmetatable(env, { __index = function() return auto end })

    local counts = { titleCard = 0, sortBtn = 0, columnsBtn = 0, commits = {}, tooltips = {} }
    local fixedHeader = NewFrame()
    local mf = NewFrame()
    mf.fixedHeader = fixedHeader
    local WN = setmetatable({
        db = { profile = { professionSort = {}, professionSectionFilter = { sectionKey = "all" } } },
        UI = { mainFrame = mf },
        GetAllCharacters = function() return {} end,
    }, { __index = function() return auto end })
    env.WarbandNexus = WN
    local ns = setmetatable({
        WarbandNexus = WN,
        Constants = { IS_FOREVER_BUILD = forever, EVENTS = setmetatable({}, { __index = function() return "WN_X" end }) },
        UI_GetCharKey = function(char) return char._key end,
        ProfessionsUI = {},
        ColumnOrder = false,
        UI_GetTextRoleHex = function() return "|cffaaaaaa" end,
        L = {},
        UI_ShowTooltip = function(owner, data) counts.tooltips[#counts.tooltips + 1] = { owner = owner, data = data } end,
        UI_HideTooltip = function() counts.hidden = (counts.hidden or 0) + 1 end,
        FontManager = setmetatable({
            GetFontSize = function() return 12 end,
            CreateFontString = function(_, parent) return NewFrame(parent) end,
        }, { __index = function() return auto end }),
        UI_LAYOUT = { PAGE_STACK = { FLUSH = 0, BODY_TOP = 16 } },
        UI_BeginTabChromeLayout = function()
            return { headerParent = fixedHeader, yOffset = 8, side = 12, metrics = { bodyWidth = 800, sideMargin = 12 } }
        end,
        UI_GetTitleCardToolbarMetrics = function() return { columnsW = 86, gap = 8, filterW = 96 } end,
        UI_ComputeTitleToolbarReserve = function() return 198 end,
        UI_CreateStandardTabTitleCard = function(parent, opts)
            counts.titleCard = counts.titleCard + 1
            local card = NewFrame(parent)
            card._shown = false
            local tc = NewFrame(card)
            tc._wnTitleContentPadH = 12
            tc._wnTitleFs = NewFrame(tc)
            tc._wnSubtitleFs = NewFrame(tc)
            tc._wnSubtitleFs:SetText(opts.subtitleText)
            tc:SetPoint("RIGHT", card, "RIGHT", -opts.textRightInset, 0)
            return card, NewFrame(card), tc, tc._wnTitleFs, tc._wnSubtitleFs
        end,
        UI_LayoutTitleCardTextStack = function() end,
        UI_CreateCharacterTabAdvancedFilterButton = function(parent, opts)
            counts.sortBtn = counts.sortBtn + 1
            local b = NewFrame(parent)
            b._dbSortTable = opts.dbSortTable
            return b
        end,
        UI_CreateTitleToolbarTextButton = function(parent, opts)
            counts.columnsBtn = counts.columnsBtn + 1
            local b = NewFrame(parent)
            b._onClick = opts.onClick
            return b
        end,
        UI_AnchorTitleToolbarControlRight = function() end,
        UI_ChainTitleToolbarControl = function() end,
        UI_AnchorTabTitleCard = function(card, chrome) card:ClearAllPoints(); card:SetPoint("TOPLEFT", chrome.headerParent) end,
        UI_PageStack_Place = function(chrome, frame) return (chrome.yOffset or 0) + frame:GetHeight() end,
        UI_CommitTabFixedHeader = function(_, y) counts.commits[#counts.commits + 1] = y end,
        UI_HideTitleCardExpandCollapseControls = function() end,
        Utilities = setmetatable({ IsModuleEnabled = function() return true end }, { __index = function() return auto end }),
    }, { __index = function() return auto end })

    for _, rel in ipairs({ "Modules/UI/ProfessionsUI.lua", "Modules/UI/ProfessionsUI_DrawTab.lua" }) do
        local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
        local src = fh:read("*a"):gsub("^\239\187\191", "")
        fh:close()
        local chunk = assert(loadstring(src, "@" .. rel))
        setfenv(chunk, env)
        local ok, err = pcall(chunk, "WarbandNexus", ns)
        assert(ok, "load failed (" .. rel .. "): " .. tostring(err))
    end

    local PUI
    for _, fn in pairs(rawget(ns, "ProfessionsUI") or {}) do
        if type(fn) == "function" and not PUI then
            for i = 1, 200 do
                local name, val = debug.getupvalue(fn, i)
                if not name then break end
                if name == "PUI" and type(val) == "table" then PUI = val break end
            end
        end
    end
    assert(PUI, "PUI not reachable from ns.ProfessionsUI")
    return { WN = WN, ns = ns, PUI = PUI, mf = mf, fixedHeader = fixedHeader, counts = counts }
end

-- ---------------------------------------------------------------- fixedHeader reuse
local T = Load(false)
local chunkEnv = T.ns.ProfessionsUI._drawChunk
local profChars = 3
chunkEnv.CategorizeCharacters = function() return {}, {}, {}, {}, {} end
chunkEnv.CountCharsWithProfessionData = function() return profChars end
chunkEnv.FormatNumber = function(n) return tostring(n) end
chunkEnv.GetAccentHexColor = function() return "ffffff" end

local recycleBin = NewFrame()
local function Populate()
    -- UI_TabHost teardown: every fixedHeader child is hidden and parked in the recycle bin.
    local cache = rawget(T.mf, "_profFixedHeaderCache")
    if cache and cache.titleCard and cache.titleCard:GetParent() == T.fixedHeader then
        cache.titleCard:Hide()
        cache.titleCard:SetParent(recycleBin)
    end
    -- Body paint past the header needs the full UI; only the header is under test here.
    pcall(T.WN.DrawProfessionsTab, T.WN, NewFrame())
end

Populate()
local c = T.counts
local cache1 = rawget(T.mf, "_profFixedHeaderCache")
check(c.titleCard == 1 and c.sortBtn == 1 and c.columnsBtn == 1, "first paint builds one title card, sort and Columns button")
check(#c.commits == 1, "first paint commits the fixedHeader height")
local firstCard = cache1 and cache1.titleCard
check(firstCard ~= nil, "first paint caches the title card on the main frame")

profChars = 5
Populate()
Populate()
check(c.titleCard == 1, "repaints re-adopt the cached title card (no new card per populate)")
check(c.sortBtn == 1, "repaints reuse the sort button")
check(c.columnsBtn == 1, "repaints reuse the Columns button")
local cache2 = rawget(T.mf, "_profFixedHeaderCache")
local card = cache2 and cache2.titleCard
check(card == firstCard, "same title card frame after repaint")
check(card and card:GetParent() == T.fixedHeader and card:IsShown(), "cached title card is re-parented to the fixedHeader and shown")
check(#c.commits == 3 and c.commits[3] == c.commits[1], "repaint commits the same fixedHeader height as the first paint")
local sub = cache2 and cache2.textContainer and cache2.textContainer._wnSubtitleFs
check(sub and sub:GetText() == "0 tracked - 5 with profession data", "repaint re-binds the subtitle counts")
local rightPt = cache2 and cache2.textContainer and cache2.textContainer._points.RIGHT
check(rightPt and rightPt[1] == card and rightPt[3] == -198, "repaint keeps the toolbar text reserve on the subtitle block")
check(card and card._points.TOPLEFT ~= nil, "repaint re-anchors the title card")

-- Profile switch / reset: the sort button is bound to the old tables, so the header is rebuilt.
T.WN.db.profile = { professionSort = {}, professionSectionFilter = { sectionKey = "all" } }
Populate()
local cache3 = rawget(T.mf, "_profFixedHeaderCache")
check(c.titleCard == 2 and c.sortBtn == 2, "profile table change rebuilds the header")
check(cache3 and cache3.sortBtn._dbSortTable == T.WN.db.profile.professionSort, "rebuilt sort button binds the new profile table")
Populate()
check(c.titleCard == 2, "rebuilt header is reused on the next paint")

-- Profile defaults are still applied on a cached paint.
T.WN.db.profile.professionExpansionFilter = nil
Populate()
check(T.WN.db.profile.professionExpansionFilter == "Midnight", "cached paint still pins the Midnight expansion filter")

-- ---------------------------------------------------------------- row script reuse
local PUI = T.PUI
local btn = NewFrame()
PUI.SetProfessionOpenButtonState(btn, true, "Tailoring")
local enter1, leave1 = btn:GetScript("OnEnter"), btn:GetScript("OnLeave")
PUI.SetProfessionOpenButtonState(btn, true, "Mining")
check(btn:GetScript("OnEnter") == enter1 and btn:GetScript("OnLeave") == leave1, "Open button gets the same scripts on repaint")
local nTip = #c.tooltips
btn:GetScript("OnEnter")(btn)
local tip = c.tooltips[nTip + 1]
check(tip and tip.owner == btn and tip.data.title == "Mining" and tip.data.type == "custom", "Open button tooltip shows the latest title")
PUI.SetProfessionOpenButtonState(btn, false, nil)
btn:GetScript("OnEnter")(btn)
tip = c.tooltips[nTip + 2]
check(tip and tip.data.title == "Open recipe list", "Open button tooltip falls back to the default title")

-- DrawProfessionRow: favorite star + row hover scripts.
T.WN.DrawProfessionLine = function() end
PUI.DrawSecondaryProfessionCells = function() end
PUI.ApplyProfessionColumnDividers = function() end
PUI.ColWidth = function() return 20 end
PUI.ColCenterX = function() return 10 end
PUI.ColOffset = function() return 0 end
PUI.GetCharacterProfessionForSlot = function() return nil end
PUI.GetLayout = function() return {} end
local row = NewFrame()
row.favBtn = NewFrame(row)
local okRow = pcall(T.WN.DrawProfessionRow, T.WN, NewFrame(), { _key = "A" }, 1, 800, 0, "A", row)
check(okRow, "DrawProfessionRow runs over the stub")
local fe, fl, fc, re, rl = row.favBtn:GetScript("OnEnter"), row.favBtn:GetScript("OnLeave"),
    row.favBtn:GetScript("OnClick"), row:GetScript("OnEnter"), row:GetScript("OnLeave")
pcall(T.WN.DrawProfessionRow, T.WN, NewFrame(), { _key = "B" }, 2, 800, 0, "A", row)
check(row.favBtn:GetScript("OnEnter") == fe and row.favBtn:GetScript("OnLeave") == fl
    and row.favBtn:GetScript("OnClick") == fc, "favorite star gets the same scripts on repaint")
check(row:GetScript("OnEnter") == re and row:GetScript("OnLeave") == rl, "row hover gets the same scripts on repaint")
nTip = #c.tooltips
row.favBtn:GetScript("OnEnter")(row.favBtn)
tip = c.tooltips[nTip + 1]
check(tip and tip.data.title == "Change favorites on the Character tab.", "favorite star tooltip text unchanged")
row.SetAlpha = function(self, a) self._alpha = a end
row:GetScript("OnEnter")(row)
check(row._alpha == 0.9, "row hover dims to 0.9")
row:GetScript("OnLeave")(row)
check(row._alpha == 1, "row leave restores alpha 1")
local hidden0 = c.hidden or 0
row.favBtn:GetScript("OnLeave")(row.favBtn)
check((c.hidden or 0) == hidden0 + 1, "favorite star leave hides the tooltip")

-- Forever secondary-skill hit frames: tooltip reads the current paint's character.
local F = Load(true)
local FP = F.PUI
local built = {}
FP.BuildForeverProfessionTooltip = function(charKey, sp, skill, maxSkill)
    built[#built + 1] = table.concat({ tostring(charKey), tostring(sp and sp.name), tostring(skill), tostring(maxSkill) }, ",")
    return { title = "t" }
end
FP.GetForeverSecondarySkill = function(char, key)
    local p = char.professions[key]
    if p then return p.skill, p.maxSkill end
end
FP.GetForeverSkillUpCount = function() return nil end
FP.FormatForeverSkill = function() return "x" end
FP.IsColumnVisible = function() return true end
FP.AnchorCellInColumn = function() end
FP.ColWidth = function() return 40 end
local hits = {}
FP.AcquireColumnHitFrame = function(r, key)
    hits[key] = hits[key] or NewFrame(r)
    hits[key]:Show()
    return hits[key]
end
local srow = NewFrame()
local charA = { _key = "A", professions = { cooking = { name = "Cooking", skill = 10, maxSkill = 75 } } }
local charB = { _key = "B", professions = { cooking = { name = "Cooking", skill = 42, maxSkill = 150 } } }
local okSec = pcall(FP.DrawSecondaryProfessionCells, srow, charA)
check(okSec, "DrawSecondaryProfessionCells runs over the stub")
local hit = hits["sec_cookingHit"]
local he, hl = hit and hit:GetScript("OnEnter"), hit and hit:GetScript("OnLeave")
pcall(FP.DrawSecondaryProfessionCells, srow, charB)
check(hit and hit:GetScript("OnEnter") == he and hit:GetScript("OnLeave") == hl, "secondary hit frame gets the same scripts on repaint")
if hit then hit:GetScript("OnEnter")(hit) end
check(built[#built] == "B,Cooking,42,150", "secondary tooltip uses the latest paint's character and skill")
local fTip = F.counts.tooltips[#F.counts.tooltips]
check(fTip and fTip.owner == hit and fTip.data.title == "t", "secondary tooltip is shown on the hit frame")

print(string.format("\ntest_professions_header_reuse: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
