#!/usr/bin/env luajit
--[[
    Regression test: the four bank/mail popups reuse one persistent shell instead of leaking a
    whole window per open.

    A non-persistent ns.UI_CreateExternalWindow builds a new dialog (header, click-outside overlay,
    content) on every call and parks the old one in the recycle bin; WoW never frees frames, so every
    open of Mail Details / Gold Manager / Money Logs / Reagent Deposit leaked the full popup.
    Each popup now caches its shell, builds its static widgets once and repaints them per open;
    variable-length content (mail cards, item cells, money-log rows) is pooled by index.

    Loads the shipped popup files under a mock widget layer that counts every frame, FontString and
    texture created, then checks: no new widgets on reopen, the "already open" rule, onClose effects,
    per-open state (title, toggles, radios, group target) and pooled content hiding its extras.

    Run from the repo root:  luajit .github/scripts/test_popup_shell_reuse.lua
]]

local ROOT = os.getenv("WN_ROOT") or "."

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
local function check_eq(actual, expected, msg)
    check(actual == expected, string.format("%s (expected %s, got %s)", msg, tostring(expected), tostring(actual)))
end

-- ---------------------------------------------------------------------------
-- Mock widgets: every object made through here counts as one created widget.
-- ---------------------------------------------------------------------------
local created = 0
local function noop() end

local Frame = {}
local FrameMT = {
    __index = function(_, k)
        local m = Frame[k]
        if m then return m end
        -- Unknown Blizzard methods are no-ops; unknown fields (checkTexture, _wn*) stay nil.
        if type(k) == "string" and k:match("^[A-Z]") then return noop end
        return nil
    end,
}

local function NewFrame(parent, kind)
    created = created + 1
    local f = setmetatable({ _shown = true, _scripts = {}, _children = {}, _w = 0, _h = 0, _kind = kind }, FrameMT)
    if parent then f:SetParent(parent) end
    return f
end

function Frame:SetParent(p)
    local old = self._parent
    if old then
        for i = #old._children, 1, -1 do
            if old._children[i] == self then table.remove(old._children, i) end
        end
    end
    self._parent = p
    if p then p._children[#p._children + 1] = self end
end
function Frame:GetParent() return self._parent end
function Frame:GetChildren() return unpack(self._children) end
function Frame:Show()
    if self._shown then return end
    self._shown = true
    local fn = self._scripts.OnShow
    if fn then fn(self) end
end
function Frame:Hide()
    if not self._shown then return end
    self._shown = false
    local fn = self._scripts.OnHide
    if fn then fn(self) end
end
function Frame:SetShown(v) if v then self:Show() else self:Hide() end end
function Frame:IsShown() return self._shown end
function Frame:SetScript(name, fn) self._scripts[name] = fn end
function Frame:GetScript(name) return self._scripts[name] end
function Frame:HookScript(name, fn)
    local prev = self._scripts[name]
    self._scripts[name] = function(...)
        if prev then prev(...) end
        return fn(...)
    end
end
function Frame:SetText(t) self._text = t end
function Frame:GetText() return self._text end
function Frame:SetChecked(v) self._checked = v and true or false end
function Frame:GetChecked() return self._checked end
function Frame:SetWidth(w) self._w = w end
function Frame:SetHeight(h) self._h = h end
function Frame:SetSize(w, h) self._w, self._h = w, h end
function Frame:GetWidth() return self._w end
function Frame:GetHeight() return self._h end
function Frame:GetStringHeight() return 14 end
function Frame:GetFrameLevel() return 1 end
function Frame:SetTextColor(r, g, b) self._color = { r, g, b } end
function Frame:CreateTexture() return NewFrame(self, "texture") end
function Frame:CreateFontString() return NewFrame(self, "fontstring") end
function Frame:HasFocus() return self._focus end
function Frame:ClearFocus()
    if not self._focus then return end
    self._focus = false
    local fn = self._scripts.OnEditFocusLost
    if fn then fn(self) end
end
function Frame:SetScrollChild(c) self._scrollChild = c end
function Frame:GetScrollChild() return self._scrollChild end
function Frame:SetVerticalScroll(v) self._vscroll = v end
function Frame:GetCursorPosition() return 0 end
function Frame:Enable() self._enabled = true end
function Frame:Disable() self._enabled = false end
function Frame:Click() local fn = self._scripts.OnClick; if fn then fn(self) end end

local function CountShown(list)
    local n = 0
    for i = 1, #list do if list[i]:IsShown() then n = n + 1 end end
    return n
end

-- ---------------------------------------------------------------------------
-- Globals the popups read
-- ---------------------------------------------------------------------------
_G.UIParent = NewFrame(nil, "UIParent")
_G.CreateFrame = function(_, _, parent) return NewFrame(parent) end
_G.GameTooltip = setmetatable({}, FrameMT)
_G.GameFontHighlight = {}
_G.UnitName = function() return "Tester" end
_G.CopyTable = function(t)
    local out = {}
    for k, v in pairs(t) do out[k] = (type(v) == "table") and _G.CopyTable(v) or v end
    return out
end
_G.C_Timer = { After = noop }
_G.RAID_CLASS_COLORS = { WARRIOR = { r = 0.78, g = 0.61, b = 0.43 } }
_G.ITEM_QUALITY_COLORS = { [4] = { r = 0.64, g = 0.21, b = 0.93 } }
_G.issecretvalue = nil

-- ---------------------------------------------------------------------------
-- Addon namespace
-- ---------------------------------------------------------------------------
local handlers = {}
local sent = {}
local WN = {}
WN.db = {
    profile = { themeMode = "dark" },
    char = {},
    global = { characters = {} },
}
function WN:SendMessage(ev) sent[#sent + 1] = ev end
function WN.RegisterMessage(obj, ev, fn)
    handlers[ev] = handlers[ev] or {}
    handlers[ev][obj] = fn
end
function WN.UnregisterMessage(obj, ev)
    if handlers[ev] then handlers[ev][obj] = nil end
end
local function Fire(ev, payload)
    local list = {}
    for _, fn in pairs(handlers[ev] or {}) do list[#list + 1] = fn end
    for i = 1, #list do list[i](ev, payload) end
end
local function HandlerCount(ev)
    local n = 0
    for _ in pairs(handlers[ev] or {}) do n = n + 1 end
    return n
end

local windowsBuilt = 0
local recycle = NewFrame(nil, "recycle")

local function CreateExternalWindow(config)
    local globalName = "WarbandNexus_" .. config.name
    if config.preventDuplicates ~= false and _G[globalName] and _G[globalName]:IsShown() then
        return nil
    end
    windowsBuilt = windowsBuilt + 1
    local dialog = NewFrame(_G.UIParent, "dialog")
    local header = NewFrame(dialog)
    local titleText = NewFrame(header, "fontstring")
    titleText:SetText(config.title)
    dialog._wnTitleText = titleText
    local content = NewFrame(dialog, "content")
    content:SetSize(config.width, (config.height or 300) - 40)
    local overlay = NewFrame(_G.UIParent, "overlay")
    dialog._clickOutsideFrame = overlay
    local persistent = config.persistent == true
    local function Close()
        if persistent then
            if config.onClose then config.onClose() end
            dialog:Hide()
            return
        end
        overlay:Hide()
        overlay:SetParent(recycle)
        dialog._clickOutsideFrame = nil
        if config.onClose then config.onClose() end
        dialog:Hide()
        dialog:SetParent(recycle)
        _G[globalName] = nil
    end
    dialog:SetScript("OnHide", function() if dialog._clickOutsideFrame then dialog._clickOutsideFrame:Hide() end end)
    dialog:SetScript("OnShow", function() overlay:Show() end)
    dialog.Close = Close
    _G[globalName] = dialog
    return dialog, content, header
end

local function NewToggle(parent, on)
    local cb = NewFrame(parent, "toggle")
    local dot = NewFrame(cb, "texture")
    cb.innerDot, cb.checkTexture = dot, dot
    dot:SetShown(on and true or false)
    cb:SetChecked(on)
    return cb
end

local ns = {}
ns.WarbandNexus = WN
ns.L = {}
ns.Constants = { EVENTS = setmetatable({}, { __index = function(_, k) return k end }) }
ns.UI_RecycleBin = recycle
ns.UI_COLORS = {
    accent = { 0.4, 0.2, 0.9 }, accentDark = { 0.2, 0.1, 0.5 }, border = { 0.3, 0.3, 0.3 },
    bg = { 0, 0, 0, 1 }, bgCard = { 0.1, 0.1, 0.1, 1 }, textNormal = { 0.9, 0.9, 0.9 },
}
ns.UI_HEX = { dim = "|cff888888", muted = "|cffaaaaaa", bright = "|cffffffff" }
ns.UI_LAYOUT = {
    PAGE_STACK = { SIDE = 12, BOTTOM_PAD = 12 },
    MAIN_SHELL = {},
    TABLE = { HEADER_H = { text = 24 }, ROW_H = { compact = 22 }, CELL_PAD_X = 6 },
}
ns.FontManager = {
    CreateFontString = function(_, parent) return NewFrame(parent, "fontstring") end,
}
ns.UI_CreateFrame = _G.CreateFrame
ns.UI_CreateExternalWindow = CreateExternalWindow
-- The real shared helper (WindowFactory.lua AcquirePersistentWindow), cut out of the shipped
-- file and run against this mock window layer, so the popups are tested with the code they use.
do
    local root = os.getenv("WN_ROOT") or "."
    local fh = assert(io.open(root .. "/Modules/UI/WindowFactory.lua", "r"))
    local wf = fh:read("*a")
    fh:close()
    local a = assert(wf:find("local persistentShells = {}", 1, true), "AcquirePersistentWindow block missing")
    local fnAt = assert(wf:find("local function AcquirePersistentWindow(", a, true))
    local b = assert(wf:find("\nend\n", fnAt, true))
    local chunk = "local ns, CreateExternalWindow, COLORS = ...\n" .. wf:sub(a, b + 4)
        .. "\nreturn AcquirePersistentWindow, persistentShells\n"
    local acquire, shells = assert(loadstring(chunk, "=WindowFactory.AcquirePersistentWindow"))(
        ns, CreateExternalWindow, ns.UI_COLORS)
    ns.UI_AcquirePersistentWindow = acquire
    ns.UI_GetPersistentWindow = function(name) return shells[name] end
end
ns.UI_CreateButton = function(parent, w, h) local b = NewFrame(parent, "button"); b:SetSize(w, h); return b end
ns.UI_CreateThemedCheckbox = NewToggle
ns.UI_CreateThemedRadioButton = NewToggle
ns.UI_CreateCard = function(parent) return NewFrame(parent, "card") end
ns.UI_CreateIcon = function(parent)
    local f = NewFrame(parent, "icon")
    f:Hide()
    f.texture = f:CreateTexture()
    return f
end
ns.UI_RetextureIcon = function(frame, tex) frame._retextured = tex end
ns.UI_GetIconFile = function(key) return "Interface\\AddOns\\WarbandNexus\\Media\\" .. tostring(key) end
ns.UI_GetIconMarkup = function() return "|T0|t" end
ns.UI_FormatGold = function(c) return tostring(c) end
ns.UI_FormatNumber = function(n) return tostring(n) end
ns.UI_FormatMoney = function(c) return tostring(c) .. "c" end
ns.UI_GetTextRoleHex = function() return "|cffffffff" end
ns.UI_GetTextRoleRGB = function() return 1, 1, 1, 1 end
ns.UI_SetTextColorRole = function(fs, role) if fs then fs._role = role; fs._color = nil end end
ns.UI_SafeSetGameTooltipOwner = function() return false end
ns.UI_IsAddonMediaTexture = function() return true end
ns.UI = {
    Factory = setmetatable({
        CreateContainer = function(_, parent, w, h) local f = NewFrame(parent, "container"); f:SetSize(w or 0, h or 0); return f end,
        CreateButton = function(_, parent, w, h) local b = NewFrame(parent, "button"); b:SetSize(w, h); return b end,
        CreateEditBox = function(_, parent) return NewFrame(parent, "editbox") end,
        CreateScrollFrame = function(_, parent) local f = NewFrame(parent, "scroll"); f:SetSize(500, 400); return f end,
        CreateBareScrollBarColumn = function(_, parent) return NewFrame(parent, "barcolumn") end,
        CreateScrollBarColumn = function(_, parent) return NewFrame(parent, "barcolumn") end,
        CreateThemeDivider = function(_, parent) return NewFrame(parent, "divider") end,
    }, { __index = function() return noop end }),
}
-- Money log table kit: pooled rows by index (the shipped kit's contract).
ns.UI_TableKit = {
    ResolveWidths = function(cols)
        local w = 0
        for i = 1, #cols do w = w + cols[i].width end
        return w
    end,
    CreateRowPool = function() return { rows = {} } end,
    AcquireRow = function(pool, parent, index)
        local row = pool.rows[index]
        if not row then
            row = NewFrame(parent, "row")
            pool.rows[index] = row
        end
        row:Show()
        return row
    end,
    ReleaseRowsFrom = function(pool, from)
        for i = from, #pool.rows do pool.rows[i]:Hide() end
    end,
    PaintRowCells = noop,
    CreateHeaderStrip = function(parent) return NewFrame(parent, "strip") end,
}
setmetatable(ns, { __index = function(_, k)
    if type(k) == "string" and k:match("^UI_") then return noop end
    return nil
end })

local function Load(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk = assert(loadstring(src, "@" .. rel))
    chunk("WarbandNexus", ns)
end

Load("Modules/UI/MailDetailsPopup.lua")
Load("Modules/UI/GoldManagementPopup.lua")
Load("Modules/UI/WarbandBankDepositPopup.lua")
Load("Modules/UI/CharacterBankMoneyLogPopup.lua")

local function Dialog(name) return _G["WarbandNexus_" .. name] end

-- ---------------------------------------------------------------------------
-- Reagent Deposit
-- ---------------------------------------------------------------------------
print("Reagent deposit popup")
function WN:SupportsFeature() return true end
function WN:GetDefaultReagentCategories() return { herbs = true, mining = true } end
function WN:SetReagentDepositPerCharacter(on, seed)
    if on then self.db.char.reagentDeposit = _G.CopyTable(seed); self.db.char.reagentDeposit.perCharacter = true; return self.db.char.reagentDeposit end
    return nil
end
WN.bankIsOpen = false

WN:ShowReagentDepositPopup()
local d1 = Dialog("WarbandBankDepositPopup")
local afterFirst = created
d1.Close()
check_eq(sent[#sent], "REAGENT_DEPOSIT_CHANGED", "close sends REAGENT_DEPOSIT_CHANGED")
check(d1._clickOutsideFrame == nil or not d1._clickOutsideFrame:IsShown(), "close hides the click-outside overlay")

-- Settings table swapped between opens (profile reset): the reused handlers must follow it.
local oldSettings = WN.db.profile.reagentDeposit
WN.db.profile.reagentDeposit = { enabled = false, autoDepositOnOpen = true, ignoreFood = true, destination = "reagent",
    categories = { herbs = false, mining = true } }
WN.bankIsOpen = true
local builtBefore = windowsBuilt
WN:ShowReagentDepositPopup()
local d2 = Dialog("WarbandBankDepositPopup")
check_eq(created, afterFirst, "reopen creates no new widgets")
check_eq(windowsBuilt, builtBefore, "reopen builds no new window")
check(d2:IsShown() and d2._clickOutsideFrame and d2._clickOutsideFrame:IsShown(), "reopen shows dialog and overlay")
local function FindToggleNearLabel(content, text)
    local kids = { content:GetChildren() }
    for i = 1, #kids do
        if kids[i]._kind == "fontstring" and kids[i]._text == text then return i, kids end
    end
end
local _, kids = FindToggleNearLabel(d2._children[2], "Enable Deposit Manager")
local enabledCB = kids and kids[1]
check(enabledCB and enabledCB._kind == "toggle" and enabledCB:GetChecked() == false, "enable toggle repainted from new settings")
check(enabledCB and not enabledCB.innerDot:IsShown(), "enable toggle dot repainted")
if enabledCB then enabledCB:SetChecked(true); enabledCB:Click() end
check_eq(WN.db.profile.reagentDeposit.enabled, true, "click writes the settings of this open")
check(oldSettings.enabled ~= true or oldSettings.enabled == WN.db.profile.reagentDeposit.enabled, "previous open's settings table untouched")
local depositBtn
for _, k in ipairs({ d2._children[2]:GetChildren() }) do
    local label = k._children[1]
    if k._kind == "button" and label and label._text == "Deposit Items Now" then depositBtn = k end
end
check(depositBtn and depositBtn._enabled == true, "deposit button enabled while the bank is open")
check(depositBtn and depositBtn:GetScript("OnEnter") == nil and depositBtn:GetScript("OnLeave") == nil,
    "closed-bank tooltip scripts from the last open removed")
-- Re-open attempt while open: nothing happens.
local createdOpen = created
WN:ShowReagentDepositPopup()
check_eq(created, createdOpen, "open while already open creates nothing")
check_eq(windowsBuilt, builtBefore, "open while already open builds nothing")
d2.Close()

-- ---------------------------------------------------------------------------
-- Gold Manager (profile shell + section shell)
-- ---------------------------------------------------------------------------
print("Gold manager popup")
local sectionNames = { g1 = "Raiders", g2 = "Casuals" }
local sectionWrites = {}
ns.CharacterService = {
    GetCustomSectionName = function(_, _, id) return sectionNames[id] end,
    GetCustomSectionGoldSettings = function() return nil end,
    SetCustomSectionGoldSettings = function(_, _, id, settings) sectionWrites[#sectionWrites + 1] = { id = id, settings = settings } end,
}
function WN:GetEffectiveGoldSettings() return self.db.profile.goldManagement, "profile" end
function WN:SetGoldManagementPerCharacter() return nil end
WN.db.profile.goldManagement = { enabled = true, mode = "deposit", targetAmount = 50000 }

WN:ShowGoldManagementPopup()
local gp = Dialog("GoldManagementPopup")
local gAfterFirst = created
gp.Close()
check_eq(sent[#sent], "GOLD_MANAGEMENT_CHANGED", "profile close sends GOLD_MANAGEMENT_CHANGED")
WN.db.profile.goldManagement.mode = "withdraw"
builtBefore = windowsBuilt
WN:ShowGoldManagementPopup()
check_eq(created, gAfterFirst, "profile reopen creates no new widgets")
check_eq(windowsBuilt, builtBefore, "profile reopen builds no new window")
local dots = {}
local gc = gp._children[2]
for _, k in ipairs({ gc:GetChildren() }) do
    if k._kind == "toggle" and k._parent == gc and k.innerDot and k._w == 0 then dots[#dots + 1] = k end
end
-- Radios are the toggles after the two checkboxes: deposit, withdraw, both.
local radios = { dots[3], dots[4], dots[5] }
check(radios[1] and not radios[1].innerDot:IsShown(), "deposit radio cleared on reopen")
check(radios[2] and radios[2].innerDot:IsShown(), "withdraw radio selected on reopen")
gp.Close()

WN:ShowGoldManagementPopup(nil, "g1")
local gg = Dialog("GoldManagementGroupPopup")
check(gg ~= gp, "section popup is its own shell")
check_eq(gg._wnTitleText:GetText(), "Gold Target: Raiders", "section title for g1")
local ggAfterFirst = created
gg.Close()
check_eq(#sectionWrites, 0, "unchanged section draft is not written")
WN:ShowGoldManagementPopup(nil, "g2")
check_eq(created, ggAfterFirst, "section reopen creates no new widgets")
check_eq(gg._wnTitleText:GetText(), "Gold Target: Casuals", "section shell re-titled for g2")
-- Toggle Enable on the reused shell, close: the commit goes to g2, not g1.
local ggc = gg._children[2]
local ggEnable = ({ ggc:GetChildren() })[1]
ggEnable:SetChecked(not ggEnable:GetChecked())
ggEnable:Click()
gg.Close()
check_eq(#sectionWrites, 1, "changed section draft is written once")
check_eq(sectionWrites[1] and sectionWrites[1].id, "g2", "commit goes to the section of this open")

-- ---------------------------------------------------------------------------
-- Money logs
-- ---------------------------------------------------------------------------
print("Money log popup")
local logs = {
    { type = "deposit", amount = 100, timestamp = 1, characterName = "A" },
    { type = "withdraw", amount = 50, timestamp = 2, characterName = "B" },
    { type = "deposit", amount = 70, timestamp = 3, characterName = "C" },
}
function WN:GetCharacterBankMoneyLogs() return logs end
function WN:GetCharacterBankMoneyLogSummary() return { { charKey = "A", deposit = 100, withdraw = 0, net = 100 } } end

WN:ShowCharacterBankMoneyLogPopup()
local ml = Dialog("CharacterBankMoneyLogPopup")
check_eq(HandlerCount("CHARACTER_BANK_MONEY_LOG_UPDATED"), 1, "log update listener registered")
ml._moneyLogTab = "contributions"
local mlAfterFirst = created
ml.Close()
check_eq(HandlerCount("CHARACTER_BANK_MONEY_LOG_UPDATED"), 0, "close unregisters the listener")
builtBefore = windowsBuilt
WN:ShowCharacterBankMoneyLogPopup()
check_eq(created, mlAfterFirst, "money log reopen creates no new widgets")
check_eq(windowsBuilt, builtBefore, "money log reopen builds no new window")
check_eq(ml._moneyLogTab, "all", "reopen starts on the All tab")
check(ml._clickOutsideFrame and ml._clickOutsideFrame:IsShown(), "reopen shows the click-outside overlay")
check_eq(HandlerCount("CHARACTER_BANK_MONEY_LOG_UPDATED"), 1, "reopen registers the listener again")
logs[#logs + 1] = { type = "deposit", amount = 5, timestamp = 4, characterName = "D" }
Fire("CHARACTER_BANK_MONEY_LOG_UPDATED")
check_eq(created, mlAfterFirst + 1, "a new log entry adds exactly one pooled row")
ml.Close()

-- ---------------------------------------------------------------------------
-- Mail details
-- ---------------------------------------------------------------------------
print("Mail details popup")
ns.MailSnapshot = {
    CharHasPendingMail = function() return true end,
    NormalizeMailItem = function(it) return it end,
    SumMailSnapshotGold = function() return 0 end,
    ResolveDisplaySender = function(msg) return msg.sender end,
}
local function Item(name, ilvl) return { itemID = 1, link = "item:1", name = name, icon = "Interface\\Icons\\X", ilvl = ilvl, quality = 4 } end
local charA = { name = "Alt", mailSnapshot = { count = 5, scannedAt = 10, messages = {
    { sender = "S1", subject = "Hi", money = 100, items = { Item("I1", 400), Item("I2", 410), Item("I3", 420) } },
    { sender = "S2", items = { Item("I4", 400) } },
    { sender = "S3" },
} } }
local charB = { name = "Main", mailSnapshot = { messages = {
    { sender = "S9", items = { Item("Plain") } },
} } }

WN:ShowMailDetailsPopup(charA)
local md = Dialog("MailDetailsPopup")
local mdAfterFirst = created
WN:ShowMailDetailsPopup(charB)
check_eq(created, mdAfterFirst, "smaller inbox creates no new widgets")
check(Dialog("MailDetailsPopup") == md and md:IsShown(), "same shell shown again")
local scrollChild
for _, k in ipairs({ md._children[2]:GetChildren() }) do
    if k._kind == "scroll" then scrollChild = k:GetScrollChild() end
end
local cards = scrollChild and scrollChild._wnCards or {}
check_eq(CountShown(cards), 1, "only the one card of this inbox is shown")
local cell = cards[1] and cards[1]._wnListHost and cards[1]._wnListHost._wnItemCells
check_eq(cell and CountShown(cell), 1, "only the one item cell of this mail is shown")
check(cell and cell[1]._wnMetaFs and not cell[1]._wnMetaFs:IsShown(), "item meta line hidden when the item has none")
local subjectRow = cards[1] and cards[1]._wnFieldRows and cards[1]._wnFieldRows.subject
check(subjectRow and not subjectRow.row:IsShown(), "subject row from the last inbox hidden")

WN:ShowMailDetailsPopup(charA)
check_eq(created, mdAfterFirst, "bigger inbox again reuses pooled cards")
check_eq(CountShown(cards), 3, "all three cards shown again")
-- A mail update while open repaints in place.
Fire("CHARACTER_UPDATED", { dataType = "mail" })
check_eq(created, mdAfterFirst, "mail update while open creates no new widgets")
check(md:IsShown() and md._clickOutsideFrame:IsShown(), "dialog and overlay stay up after the update")
md.Close()

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
