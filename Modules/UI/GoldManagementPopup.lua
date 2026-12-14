--[[
    Warband Nexus - Gold Management Popup
    Configures deposit/withdraw targets; monitors balances and notifies (no API to move gold).
]]

local ADDON_NAME, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local WarbandNexus = ns.WarbandNexus
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
local E = ns.Constants.EVENTS
local FontManager = ns.FontManager
local COLORS = ns.UI_COLORS

local issecretvalue = issecretvalue
local ApplyVisuals = ns.UI_ApplyVisuals
local CreateExternalWindow = ns.UI_CreateExternalWindow
local CreateButton = ns.UI_CreateButton
local UpdateBorderColor = ns.UI_UpdateBorderColor
local CreateThemedCheckbox = ns.UI_CreateThemedCheckbox
local CreateCard = ns.UI_CreateCard

local function ThemeTextHex(role)
    if ns.UI_GetTextRoleHex then
        return ns.UI_GetTextRoleHex(role)
    end
    if role == "Dim" then return HEX.dim end
    if role == "Muted" then return HEX.muted end
    return (ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Bright")) or HEX.bright
end

local function TooltipTextRGB(role)
    if ns.UI_GetTextRoleRGB then
        return ns.UI_GetTextRoleRGB(role)
    end
    return 1, 1, 1, 1
end
local L = ns.L

local MODE_LABELS = {
    deposit  = function() return L["GOLD_MANAGEMENT_MODE_DEPOSIT"]  or "Deposit Only" end,
    withdraw = function() return L["GOLD_MANAGEMENT_MODE_WITHDRAW"] or "Withdraw Only" end,
    both     = function() return L["GOLD_MANAGEMENT_MODE_BOTH"]     or "Both" end,
}

local MODE_SHORT = {
    deposit  = function() return L["GOLD_MGMT_MODE_SHORT_DEPOSIT"]  or "Deposit" end,
    withdraw = function() return L["GOLD_MGMT_MODE_SHORT_WITHDRAW"] or "Withdraw" end,
    both     = function() return L["GOLD_MGMT_MODE_SHORT_BOTH"]     or "Both" end,
}

local MAX_GOLD = 9999999

---Control chrome + accent border, read from the live theme tables (re-run on theme toggle).
local function ApplyClearButtonChrome(btn)
    if not btn or not ApplyVisuals then return end
    local ac = COLORS.accent
    local chromeBg = (ns.UI_GetControlChromeBackdrop and ns.UI_GetControlChromeBackdrop()) or COLORS.bgCard
    ApplyVisuals(btn, chromeBg, { ac[1], ac[2], ac[3], 0.6 })
end

local FormatGoldDisplay = ns.UI_FormatGold
local FormatNumberSep = ns.UI_FormatNumber

-- Strip dots/spaces/commas â†’ pure digit string (never string ops on secret GetText)
local function StripFormatting(str)
    if issecretvalue and issecretvalue(str) then return "" end
    if str == nil or type(str) ~= "string" then return "" end
    return str:gsub("[^%d]", "")
end

--[[
    One persistent shell per popup name, built once and re-shown (same pattern as
    CharacterSystemsPopup's Shell).

    A non-persistent external window builds a whole new dialog (header, overlay, content) on every
    open and parks the old one in the recycle bin; frames are never freed, so each open leaked the
    whole popup. The shells keep their widgets and each open repaints their state. A theme change
    rebuilds a shell once, because its chrome and content were coloured at build time.
]]
-- One persistent shell per window name: ns.UI_AcquirePersistentWindow (WindowFactory.lua).
local Shell = {}
function Shell.Acquire(config) return ns.UI_AcquirePersistentWindow(config) end

local function SetToggle(cb, on)
    on = on and true or false
    cb:SetChecked(on)
    if cb.checkTexture then cb.checkTexture:SetShown(on) end
end

local function CopperToGoldString(copper)
    return FormatNumberSep(math.floor((copper or 0) / 10000))
end

local function GoldStringToCopper(str)
    local digits = StripFormatting(str)
    local num = tonumber(digits)
    if not num or num < 0 then return 0 end
    return num * 10000
end

local PROFILE_DEFAULTS = {
    enabled = false,
    mode = "both",
    targetAmount = 100000,
}

--- Static widgets, built once per shell. Handlers read the per-open state on `s`
--- (settings, groupId, groupName, groupBaseline, groupCleared, charName), which each open re-points.
local function BuildGoldContent(addon, s)
    local self = addon
    local dialog, contentFrame = s.dialog, s.content
    local CS = ns.CharacterService
    local groupMode = s.groupMode
    local profileDefaults = PROFILE_DEFAULTS
    local clearBtnRef     -- section mode only; theme refresh re-applies its chrome

    -- One side pad for every popup (UI_LAYOUT.PAGE_STACK.SIDE); body starts one pad below the header.
    local pageStack = (ns.UI_LAYOUT and ns.UI_LAYOUT.PAGE_STACK) or {}
    local PADDING = pageStack.SIDE or 12
    local yOffset = PADDING
    local contentWidth = contentFrame:GetWidth()

    -- Enabled checkbox (using shared themed widget)
    local enabledCB = CreateThemedCheckbox(contentFrame, s.settings.enabled)
    enabledCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.enabledCB = enabledCB

    local enabledLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    enabledLabel:SetPoint("LEFT", enabledCB, "RIGHT", 8, 0)
    enabledLabel:SetText(L["GOLD_MANAGEMENT_ENABLE"] or "Enable Gold Management")
    ns.UI_SetTextColorRole(enabledLabel, "Bright")

    yOffset = yOffset + 32

    -- "Only For This Character" checkbox (using shared themed widget; state + name painted per open)
    local perCharCB = CreateThemedCheckbox(contentFrame, false)
    perCharCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.perCharCB = perCharCB

    local perCharLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    perCharLabel:SetPoint("LEFT", perCharCB, "RIGHT", 8, 0)
    ns.UI_SetTextColorRole(perCharLabel, "Bright")
    s.perCharLabel = perCharLabel

    -- Tooltip for per-char checkbox
    local perCharTooltip = L["GOLD_MANAGEMENT_CHAR_ONLY_DESC"] or "Use separate gold management settings for this character only. Other characters will use the shared profile settings."
    perCharCB:SetScript("OnEnter", function(self)
        local tr, tg, tb = TooltipTextRGB("Bright")
        if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_TOP") then
            GameTooltip:SetText(perCharTooltip, tr, tg, tb, 1)
            GameTooltip:Show()
        end
    end)
    perCharCB:SetScript("OnLeave", function() ns.UI_SafeHideGameTooltip() end)

    -- Per-char toggle: switch which settings table the UI edits
    -- db.char writes live in WarbandBankDepositService (2026-10-22).
    local function SwitchToPerChar()
        -- First time: the service copies the settings this character was actually using as the
        -- starting point -- its section's when it follows one, otherwise the profile's.
        local seed = s.settings
        if self.GetEffectiveGoldSettings then
            local effSettings, effSource = self:GetEffectiveGoldSettings()
            if effSource == "group" and effSettings then seed = effSettings end
        end
        s.settings = self:SetGoldManagementPerCharacter(true, seed) or s.settings
    end

    local function SwitchToProfile()
        -- Preserve char settings (just deactivate, don't destroy)
        s.settings = self:SetGoldManagementPerCharacter(false) or self.db.profile.goldManagement
    end

    local syncUIToSettings  -- forward-declared, assigned after inputBox + radios exist
    local updateSummary     -- forward-declared, assigned after summary card exists

    perCharCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        if checked then
            SwitchToPerChar()
        else
            SwitchToProfile()
        end
        enabledCB:SetChecked(s.settings.enabled)
        if enabledCB.checkTexture then enabledCB.checkTexture:SetShown(s.settings.enabled) end
        if syncUIToSettings then syncUIToSettings() end
    end)

    -- Section mode: the per-character row becomes a "clear section settings" action.
    if groupMode then
        perCharCB:Hide()
        perCharLabel:Hide()
        local clearBtn = CreateButton(contentFrame, contentWidth - PADDING * 2, 24)
        clearBtn:SetPoint("TOPLEFT", PADDING, -yOffset)
        clearBtnRef = clearBtn
        ApplyClearButtonChrome(clearBtn)
        if ns.UI and ns.UI.Factory and ns.UI.Factory.ApplyHighlight then
            ns.UI.Factory:ApplyHighlight(clearBtn)
        end
        local clearLabel = FontManager:CreateFontString(clearBtn, "body", "OVERLAY")
        clearLabel:SetPoint("CENTER")
        clearLabel:SetText(L["GOLD_MANAGEMENT_GROUP_CLEAR"] or "Clear Section Settings")
        ns.UI_SetTextColorRole(clearLabel, "Bright")
        local clearTooltip = L["GOLD_MANAGEMENT_GROUP_CLEAR_DESC"]
            or "Remove this section's gold settings. Its characters go back to the shared profile settings."
        clearBtn:SetScript("OnEnter", function(b)
            local tr, tg, tb = TooltipTextRGB("Bright")
            if ns.UI_SafeSetGameTooltipOwner(b, "ANCHOR_TOP") then
                GameTooltip:SetText(clearTooltip, tr, tg, tb, 1)
                GameTooltip:Show()
            end
        end)
        clearBtn:SetScript("OnLeave", function() ns.UI_SafeHideGameTooltip() end)
        clearBtn:SetScript("OnClick", function()
            s.groupCleared = true
            CS:SetCustomSectionGoldSettings(self, s.groupId, nil)
            if dialog.Close then dialog.Close() else dialog:Hide() end
        end)
    end

    yOffset = yOffset + 32

    -- Mode selection (Radio buttons) - more compact
    local modeLabel = FontManager:CreateFontString(contentFrame, "subtitle", "OVERLAY")
    modeLabel:SetPoint("TOPLEFT", PADDING, -yOffset)
    modeLabel:SetText(L["GOLD_MANAGEMENT_MODE"] or "Management Mode")
    ns.UI_SetTextColorRole(modeLabel, "Bright")

    yOffset = yOffset + 28  -- Increased spacing between title and options

    -- Radio button helper (selection lives on s.selectedModeBtn; each open re-picks it)
    local RADIO_INDENT = 0
    local modeBtns = {}
    s.modeBtns = modeBtns

    local RADIO_ROW_HEIGHT = 26

    local function CreateModeRadio(mode, label, description, yPos)
        local radioButton = ns.UI_CreateThemedRadioButton(contentFrame, s.settings.mode == mode)
        radioButton:SetPoint("TOPLEFT", PADDING + RADIO_INDENT, -yPos)

        local btn = CreateButton(contentFrame, contentWidth - PADDING * 2, 20, nil, nil, true)
        btn:SetPoint("TOPLEFT", PADDING, -yPos)
        btn.radioButton = radioButton
        btn._wnMode = mode
        modeBtns[#modeBtns + 1] = btn

        local labelText = FontManager:CreateFontString(btn, "body", "OVERLAY")
        labelText:SetPoint("LEFT", radioButton, "RIGHT", 6, 0)
        labelText:SetText(label)
        ns.UI_SetTextColorRole(labelText, "Bright")

        btn:SetScript("OnClick", function(self)
            local selectedModeBtn = s.selectedModeBtn
            if selectedModeBtn and selectedModeBtn ~= self then
                selectedModeBtn.radioButton.innerDot:Hide()
            end
            self.radioButton.innerDot:Show()
            s.selectedModeBtn = self
            s.settings.mode = mode
            if updateSummary then updateSummary() end
        end)

        btn:SetScript("OnEnter", function(self)
            if UpdateBorderColor then
                local radio = self.radioButton
                UpdateBorderColor(radio, radio.hoverBorderColor)
            end
            local tr, tg, tb = TooltipTextRGB("Bright")
            if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_TOP") then
                GameTooltip:SetText(description, tr, tg, tb, 1)
                GameTooltip:Show()
            end
        end)

        btn:SetScript("OnLeave", function(self)
            if UpdateBorderColor then
                local radio = self.radioButton
                UpdateBorderColor(radio, radio.defaultBorderColor)
            end
            ns.UI_SafeHideGameTooltip()
        end)

        return RADIO_ROW_HEIGHT
    end

    CreateModeRadio(
        "deposit",
        L["GOLD_MANAGEMENT_MODE_DEPOSIT"] or "Deposit Only",
        L["GOLD_MANAGEMENT_MODE_DEPOSIT_DESC"] or "If you have more than X gold, you'll be notified to deposit the excess to warband bank.",
        yOffset
    )
    yOffset = yOffset + RADIO_ROW_HEIGHT

    CreateModeRadio(
        "withdraw",
        L["GOLD_MANAGEMENT_MODE_WITHDRAW"] or "Withdraw Only",
        L["GOLD_MANAGEMENT_MODE_WITHDRAW_DESC"] or "If you have less than X gold, you'll be notified to withdraw from warband bank.",
        yOffset
    )
    yOffset = yOffset + RADIO_ROW_HEIGHT

    CreateModeRadio(
        "both",
        L["GOLD_MANAGEMENT_MODE_BOTH"] or "Both (Maintain)",
        L["GOLD_MANAGEMENT_MODE_BOTH_DESC"] or "Automatically notify you to keep exactly X gold on your character (deposit if over, withdraw if under).",
        yOffset
    )
    yOffset = yOffset + RADIO_ROW_HEIGHT + 16

    -- Target amount input
    local targetLabel = FontManager:CreateFontString(contentFrame, "subtitle", "OVERLAY")
    targetLabel:SetPoint("TOPLEFT", PADDING, -yOffset)
    targetLabel:SetText(L["GOLD_MANAGEMENT_TARGET"] or "Target Gold Amount")
    ns.UI_SetTextColorRole(targetLabel, "Bright")

    yOffset = yOffset + 28  -- Increased spacing between title and input

    -- Input box for gold amount
    local Factory = ns.UI and ns.UI.Factory
    local inputBox = (Factory and Factory.CreateEditBox and Factory:CreateEditBox(contentFrame))
        or CreateFrame("EditBox", nil, contentFrame)
    inputBox:SetSize(140, 32)
    inputBox:SetPoint("TOPLEFT", PADDING, -yOffset)
    inputBox:SetAutoFocus(false)
    inputBox:SetMaxLetters(15)
    inputBox:SetNumeric(false)
    -- Factory:CreateEditBox is bare; shared input chrome (border quartet, theme-refreshed).
    if ns.UI_ApplyInputChrome then
        ns.UI_ApplyInputChrome(inputBox)
    end
    if not Factory or not Factory.CreateEditBox then
        inputBox:SetFontObject(GameFontHighlight)
        if FontManager and FontManager.ApplyFontToEditBox then
            FontManager:ApplyFontToEditBox(inputBox, "body")
            FontManager:RegisterManagedEditBox(inputBox, "body")
        end
    end
    inputBox:SetTextInsets(8, 8, 0, 0)
    ns.UI_SetTextColorRole(inputBox, "Bright")
    s.inputBox = inputBox

    -- Gold icon next to input
    local goldIcon = contentFrame:CreateTexture(nil, "ARTWORK")
    goldIcon:SetSize(18, 18)
    goldIcon:SetPoint("LEFT", inputBox, "RIGHT", 8, 0)
    ns.UI_SetIcon(goldIcon, "money_gold")

    -- Tooltip for target input
    local targetTooltip = L["GOLD_MANAGEMENT_HELPER"] or "Enter the amount of gold you want to keep on this character. The addon will notify you when you need to move gold."
    inputBox:SetScript("OnEnter", function(self)
        local tr, tg, tb = TooltipTextRGB("Bright")
        if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_TOP") then
            GameTooltip:SetText(targetTooltip, tr, tg, tb, 1)
            GameTooltip:Show()
        end
    end)
    inputBox:SetScript("OnLeave", function() ns.UI_SafeHideGameTooltip() end)

    inputBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)

    inputBox:SetScript("OnEscapePressed", function(self)
        self:SetText(CopperToGoldString(s.settings.targetAmount))
        self:ClearFocus()
    end)

    -- Live thousand-separator formatting as the user types
    inputBox:SetScript("OnTextChanged", function(self, userInput)
        if not userInput then return end

        local text = self:GetText()
        if (issecretvalue and issecretvalue(text)) or text == nil then return end
        if type(text) ~= "string" then return end
        local cursor = self:GetCursorPosition()

        -- Count pure digits before cursor position
        local digitsBefore = 0
        for i = 1, cursor do
            if text:sub(i, i):match("%d") then
                digitsBefore = digitsBefore + 1
            end
        end

        local digits = StripFormatting(text)
        if digits == "" then return end
        local num = tonumber(digits) or 0
        if num > MAX_GOLD then num = MAX_GOLD end
        local formatted = FormatNumberSep(num)

        -- Restore cursor: advance through formatted string until we pass the same digit count
        local newCursor = 0
        local count = 0
        for i = 1, #formatted do
            if formatted:sub(i, i):match("%d") then
                count = count + 1
            end
            newCursor = i
            if count >= digitsBefore then break end
        end
        if digitsBefore == 0 then newCursor = 0 end

        self:SetText(formatted)
        self:SetCursorPosition(newCursor)
    end)

    yOffset = yOffset + 42

    local SUMMARY_PAD = 10
    local SUMMARY_ROW_GAP = 6

    local summaryCard = CreateCard(contentFrame, 1)
    summaryCard:SetPoint("TOPLEFT", PADDING, -yOffset)
    summaryCard:SetPoint("TOPRIGHT", -PADDING, -yOffset)
    s.summaryCard = summaryCard

    local halfWidth = math.floor((contentWidth - PADDING * 2 - SUMMARY_PAD * 3) / 2)

    local leftCol = (Factory and Factory.CreateContainer and Factory:CreateContainer(summaryCard, halfWidth, 1, false))
        or CreateFrame("Frame", nil, summaryCard)
    leftCol:SetPoint("TOPLEFT", SUMMARY_PAD, -SUMMARY_PAD)
    leftCol:SetWidth(halfWidth)

    local rightCol = (Factory and Factory.CreateContainer and Factory:CreateContainer(summaryCard, halfWidth, 1, false))
        or CreateFrame("Frame", nil, summaryCard)
    rightCol:SetPoint("TOPRIGHT", -SUMMARY_PAD, -SUMMARY_PAD)
    rightCol:SetWidth(halfWidth)

    -- Profile column (left)
    local profileTitle = FontManager:CreateFontString(leftCol, "small", "OVERLAY")
    profileTitle:SetPoint("TOPLEFT", leftCol, "TOPLEFT", 0, 0)
    profileTitle:SetWidth(halfWidth)
    profileTitle:SetJustifyH("LEFT")

    local profileInfo = FontManager:CreateFontString(leftCol, "small", "OVERLAY")
    profileInfo:SetPoint("TOPLEFT", profileTitle, "BOTTOMLEFT", 0, -SUMMARY_ROW_GAP)
    profileInfo:SetWidth(halfWidth)
    profileInfo:SetJustifyH("LEFT")

    -- Vertical separator
    local Factory = ns.UI and ns.UI.Factory
    local sep = Factory and Factory.CreateThemeDivider and Factory:CreateThemeDivider(summaryCard, {
        orientation = "vertical",
        variant = "section",
        thickness = 1,
    })
    if sep then
        sep:SetPoint("TOP", summaryCard, "TOP", 0, -SUMMARY_PAD)
        sep:SetPoint("BOTTOM", summaryCard, "BOTTOM", 0, SUMMARY_PAD)
        sep:SetPoint("CENTER", summaryCard, "CENTER", 0, 0)
    end

    -- Character column (right)
    local charTitle = FontManager:CreateFontString(rightCol, "small", "OVERLAY")
    charTitle:SetPoint("TOPLEFT", rightCol, "TOPLEFT", 0, 0)
    charTitle:SetWidth(halfWidth)
    charTitle:SetJustifyH("LEFT")

    local charInfo = FontManager:CreateFontString(rightCol, "small", "OVERLAY")
    charInfo:SetPoint("TOPLEFT", charTitle, "BOTTOMLEFT", 0, -SUMMARY_ROW_GAP)
    charInfo:SetWidth(halfWidth)
    charInfo:SetJustifyH("LEFT")

    local function LayoutSummaryCardHeights()
        local titleH = math.max(profileTitle:GetStringHeight() or 0, charTitle:GetStringHeight() or 0, 12)
        local infoH = math.max(profileInfo:GetStringHeight() or 0, charInfo:GetStringHeight() or 0, 12)
        local contentH = titleH + SUMMARY_ROW_GAP + infoH
        leftCol:SetHeight(contentH)
        rightCol:SetHeight(contentH)
        summaryCard:SetHeight(SUMMARY_PAD * 2 + contentH)
    end

    local function FitDialogToContent()
        LayoutSummaryCardHeights()
        local mainShellLayout = ns.UI_LAYOUT and ns.UI_LAYOUT.MAIN_SHELL or {}
        local extDlgHeaderH = mainShellLayout.HEADER_BAR_HEIGHT
            or mainShellLayout.EXTERNAL_DIALOG_HEADER_HEIGHT
            or 40
        local bodyH = yOffset + summaryCard:GetHeight() + (pageStack.BOTTOM_PAD or 12)
        dialog:SetHeight(extDlgHeaderH + bodyH)
    end

    local function UpdateSummaryCard()
        local settings = s.settings
        local groupName = s.groupName
        local charName = s.charName
        local ac = ns.UI_COLORS and ns.UI_COLORS.accent or COLORS.accent
        local hexColor = string.format("%02x%02x%02x", ac[1] * 255, ac[2] * 255, ac[3] * 255)
        local brightHex = ThemeTextHex("Bright")
        local dimHex = ThemeTextHex("Dim")

        local profSettings = self.db.profile.goldManagement or profileDefaults
        local charSettings = self.db.char.goldManagement
        local usingChar = charSettings and charSettings.perCharacter

        local checkMark = ns.UI_GetIconMarkup("status_ok", 12, 12, 0, 0) .. " "
        local crossMark = ns.UI_GetIconMarkup("status_fail", 12, 12, 0, 0) .. " "

        -- Profile column
        local profLabel = (L and L["GOLD_MGMT_PROFILE_TITLE"]) or "Profile"
        local profIcon = profSettings.enabled and checkMark or crossMark
        profileTitle:SetText(profIcon .. "|cff" .. hexColor .. profLabel .. "|r")

        local profMode = MODE_SHORT[profSettings.mode or "both"]
        local profModeStr = profMode and profMode() or "Both"
        local profGold = FormatGoldDisplay(profSettings.targetAmount or 0)
        profileInfo:SetText(brightHex .. profModeStr .. "  " .. profGold .. "|r")

        -- Character column (the edited section in section mode)
        local effSource, effGroupId
        if not groupMode and self.GetEffectiveGoldSettings then
            local _
            _, effSource, effGroupId = self:GetEffectiveGoldSettings()
        end
        local effGroupSettings = (effSource == "group" and CS and CS.GetCustomSectionGoldSettings)
            and CS:GetCustomSectionGoldSettings(self, effGroupId) or nil
        if groupMode then
            local grpIcon = settings.enabled and checkMark or crossMark
            charTitle:SetText(grpIcon .. "|cff" .. hexColor .. groupName .. "|r")
            local grpMode = MODE_SHORT[settings.mode or "both"]
            local grpModeStr = grpMode and grpMode() or "Both"
            charInfo:SetText(brightHex .. grpModeStr .. "  " .. FormatGoldDisplay(settings.targetAmount or 0) .. "|r")
        elseif effGroupSettings then
            -- No per-character override: this character follows its section, not the profile.
            local grpIcon = effGroupSettings.enabled and checkMark or crossMark
            charTitle:SetText(grpIcon .. "|cff" .. hexColor .. charName .. "|r")
            local grpName = CS:GetCustomSectionName(self, effGroupId) or effGroupId
            local usingGroup = string.format(L["GOLD_MGMT_USING_GROUP"] or "Using section: %s", grpName)
            local grpMode = MODE_SHORT[effGroupSettings.mode or "both"]
            local grpModeStr = grpMode and grpMode() or "Both"
            -- The controls above edit the profile, which this character ignores: say so.
            local notApplied = L["GOLD_MGMT_PROFILE_NOT_APPLIED"]
                or "Profile changes do not apply to this character. Edit the section from the Characters tab."
            charInfo:SetText(dimHex .. usingGroup .. "|r\n" .. brightHex .. grpModeStr .. "  "
                .. FormatGoldDisplay(effGroupSettings.targetAmount or 0) .. "|r\n"
                .. dimHex .. notApplied .. "|r")
        elseif charSettings and charSettings.perCharacter then
            local charIcon = charSettings.enabled and checkMark or crossMark
            charTitle:SetText(charIcon .. "|cff" .. hexColor .. charName .. "|r")

            local charMode = MODE_SHORT[charSettings.mode or "both"]
            local charModeStr = charMode and charMode() or "Both"
            local charGold = FormatGoldDisplay(charSettings.targetAmount or 0)
            charInfo:SetText(brightHex .. charModeStr .. "  " .. charGold .. "|r")
        else
            charTitle:SetText(crossMark .. "|cff" .. hexColor .. charName .. "|r")
            local usingProfileLabel = (L and L["GOLD_MGMT_USING_PROFILE"]) or "Using profile"
            charInfo:SetText(dimHex .. usingProfileLabel .. "|r")
        end
        FitDialogToContent()
    end

    updateSummary = UpdateSummaryCard
    s.updateSummary = UpdateSummaryCard

    syncUIToSettings = function()
        local settings = s.settings
        inputBox:SetText(CopperToGoldString(settings.targetAmount or 100000))
        enabledCB:SetChecked(settings.enabled)
        if enabledCB.checkTexture then enabledCB.checkTexture:SetShown(settings.enabled) end
        if s.selectedModeBtn then
            s.selectedModeBtn.radioButton.innerDot:Hide()
            s.selectedModeBtn = nil
        end
        UpdateSummaryCard()
    end

    enabledCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        s.settings.enabled = checked
        UpdateSummaryCard()
    end)

    -- Hook input box to update summary on save
    inputBox:SetScript("OnEditFocusLost", function(self)
        local raw = self:GetText()
        if (issecretvalue and issecretvalue(raw)) or raw == nil then return end
        if type(raw) ~= "string" then return end
        local value = GoldStringToCopper(raw)
        local maxCopper = MAX_GOLD * 10000
        if value > maxCopper then value = maxCopper end
        if value <= 0 then value = 10000 end
        self:SetText(CopperToGoldString(value))
        s.settings.targetAmount = value
        UpdateSummaryCard()
    end)

    dialog._wnGoldThemeRefresh = function()
        local ac = COLORS.accent
        ns.UI_SetTextColorRole(modeLabel, "Bright")
        ns.UI_SetTextColorRole(targetLabel, "Bright")
        if inputBox and ns.UI_ApplyInputChrome then
            ns.UI_ApplyInputChrome(inputBox)
        end
        if clearBtnRef then
            ApplyClearButtonChrome(clearBtnRef)
        end
        if sep and sep.Show then
            sep:Show()
        end
        if updateSummary then updateSummary() end
    end
end

---Shows the Gold Management configuration popup
---@param anchorFrame Frame|nil Optional frame to anchor near (default: center screen)
---@param groupId string|nil Custom character section to edit instead of the profile / this character
function WarbandNexus:ShowGoldManagementPopup(anchorFrame, groupId)
    local CS = ns.CharacterService
    local groupName = (groupId and groupId ~= "" and CS and CS.GetCustomSectionName)
        and CS:GetCustomSectionName(self, groupId) or nil
    local groupMode = groupName ~= nil
    -- Group edits stay in a draft and go through CharacterService on close, only when a value
    -- differs from what the popup opened with (toggling Enable twice saves nothing).
    local groupBaseline = nil

    -- Determine which settings to edit: per-character or profile
    local isPerChar = self.db.char.goldManagement and self.db.char.goldManagement.perCharacter or false

    local profileDefaults = PROFILE_DEFAULTS

    -- Ensure profile settings exist
    if not self.db.profile.goldManagement then
        self.db.profile.goldManagement = profileDefaults
    end

    -- Resolve which settings table to edit
    local settings
    if groupMode then
        -- A section without its own settings starts from the profile values.
        local seed = CS:GetCustomSectionGoldSettings(self, groupId) or self.db.profile.goldManagement
        settings = {
            enabled = seed.enabled == true,
            mode = seed.mode or "both",
            targetAmount = seed.targetAmount or profileDefaults.targetAmount,
        }
        groupBaseline = { enabled = settings.enabled, mode = settings.mode, targetAmount = settings.targetAmount }
    elseif isPerChar then
        settings = self.db.char.goldManagement
    else
        settings = self.db.profile.goldManagement
    end

    local windowTitle = L["GOLD_MANAGEMENT_TITLE"] or "Gold Manager"
    if groupMode then
        windowTitle = string.format(L["GOLD_MANAGEMENT_GROUP_TITLE"] or "Gold Target: %s", groupName)
    end

    -- Persistent external window (one per mode); onClose reads the open's state from the shell.
    local s
    local fresh
    s, fresh = Shell.Acquire({
        name = groupMode and "GoldManagementGroupPopup" or "GoldManagementPopup",
        title = windowTitle,
        icon = ns.UI_GetIconFile("money_gold"),
        width = 440,
        height = 352,
        preventDuplicates = true,
        onClose = function()
            if s.groupMode then
                -- An amount typed without Enter is still focused: ClearFocus runs OnEditFocusLost,
                -- which writes it into the draft before the commit below.
                local targetInputRef = s.inputBox
                if targetInputRef and targetInputRef.HasFocus and targetInputRef:HasFocus() then
                    targetInputRef:ClearFocus()
                end
                -- CharacterService writes the section and emits WN_GOLD_MANAGEMENT_CHANGED.
                local cur, base = s.settings, s.groupBaseline
                local changed = base and (cur.enabled ~= base.enabled
                    or cur.mode ~= base.mode
                    or cur.targetAmount ~= base.targetAmount)
                if changed and not s.groupCleared then
                    CS:SetCustomSectionGoldSettings(self, s.groupId, cur)
                end
                return
            end
            -- Settings are already written to the correct DB table (profile or char)
            -- via direct reference; just notify the service
            if self.SendMessage then
                self:SendMessage(E.GOLD_MANAGEMENT_CHANGED)
            end
        end
    })

    if not s then return end  -- Already open or creation failed

    s.groupMode = groupMode
    s.groupId = groupId
    s.groupName = groupName
    s.groupBaseline = groupBaseline
    s.groupCleared = false
    s.settings = settings
    local un = (ns.Utilities and ns.Utilities.GetLivePlayerDisplayName and ns.Utilities:GetLivePlayerDisplayName())
        or UnitName("player")
    s.charName = (un and not (issecretvalue and issecretvalue(un))) and un or "?"

    if fresh then BuildGoldContent(self, s) end

    -- Per-open paint: every control the last open (or a click) may have left changed.
    SetToggle(s.enabledCB, settings.enabled)
    SetToggle(s.perCharCB, isPerChar)
    s.perCharLabel:SetText(string.format(L["GOLD_MANAGEMENT_CHAR_ONLY"] or "Only For This Character (%s)", s.charName))
    s.selectedModeBtn = nil
    for i = 1, #s.modeBtns do
        local btn = s.modeBtns[i]
        local on = settings.mode == btn._wnMode
        btn.radioButton.innerDot:SetShown(on)
        if on then s.selectedModeBtn = btn end
    end
    s.inputBox:SetText(CopperToGoldString(settings.targetAmount))

    s.summaryCard:Show()
    s.updateSummary()

    s.dialog:Show()
end

ns.GoldManagementPopup = ns.GoldManagementPopup or {}
local GOLD_POPUP_GLOBALS = { "WarbandNexus_GoldManagementPopup", "WarbandNexus_GoldManagementGroupPopup" }
function ns.GoldManagementPopup.RefreshTheme()
    for i = 1, #GOLD_POPUP_GLOBALS do
        local d = _G[GOLD_POPUP_GLOBALS[i]]
        if d and d:IsShown() and ns.UI_ApplyStandardCardElevatedChrome then
            ns.UI_ApplyStandardCardElevatedChrome(d)
        end
        if d and d._wnGoldThemeRefresh then
            d._wnGoldThemeRefresh()
        end
    end
end

-- (Popup opens through WarbandNexus:ShowGoldManagementPopup — see ItemsUI.)
