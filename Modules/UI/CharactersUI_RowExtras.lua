--[[
    Warband Nexus - Characters tab: last known location of a row.
    It is always in the tooltip of the name and Last Seen cells. It also gets a cell of its own in the space
    left between the last column and the right rail, on windows wide enough to have some: the other columns
    never shrink for it.
]]
local _, ns = ...
local CharactersUI = assert(ns.CharactersUI, "CharactersUI_RowExtras: load Modules/UI/CharactersUI.lua first")
local FontManager = ns.FontManager
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end

local LAYOUT = { gap = 8, locationMin = 90, locationMax = 170, hoverH = 40 }

local function ZoneText(char)
    local zone = char.zoneName
    return zone and zone ~= "" and zone or "--"
end

--- Width of the location cell in `free` pixels; 0 = no room.
---@return number
function CharactersUI.ComputeRowLocationWidth(free)
    local w = free - LAYOUT.gap
    if w < LAYOUT.locationMin then return 0 end
    return math.min(w, LAYOUT.locationMax)
end

local function OnEnter(self)
    local char = self._wnChar
    if not char then return end
    ns.UI_ShowTooltip(self, {
        type = "custom",
        title = ns.CharDisplayName(char),
        lines = { {
            left = (ns.L and ns.L["LOCATION_LABEL"]) or "Location:", right = ZoneText(char),
            leftColor = { ns.UI_GetTooltipLabelColor() }, rightColor = { ns.UI_GetTooltipBodyColor() },
        } },
    })
end

--- Hover only: clicks (the row's right-click menu) still reach the row.
local function EnsureHover(row, field, parent)
    local hover = row[field]
    if not hover then
        hover = CreateFrame("Frame", nil, parent)
        hover.isPersistentRowElement = true
        hover:SetScript("OnEnter", OnEnter)
        hover:SetScript("OnLeave", function() ns.UI_HideTooltip() end)
        hover:EnableMouse(true)
        if hover.SetMouseClickEnabled then hover:SetMouseClickEnabled(false) end
        row[field] = hover
    end
    hover:ClearAllPoints()
    return hover
end

--- Paint or re-place the location.
---@param row Frame a character row whose other columns are laid out
---@param startX number right edge of the last column
---@param rowW number
function CharactersUI.LayoutRowLocation(row, startX, rowW)
    local char = row._wnCharRowChar
    if not char then return end
    local rail = ns.UI_GetCharRowRightRailWidth() + (ns.UI_CHAR_ROW_RIGHT_MARGIN or 6)
    local width = CharactersUI.ComputeRowLocationWidth(rowW - rail - startX)

    local text = row.locationText
    if not text then
        text = FontManager:CreateFontString(row, "body", "OVERLAY")
        text:SetJustifyH("CENTER")
        text:SetWordWrap(false)
        text:SetMaxLines(1)
        row.locationText = text
    end
    text:SetShown(width > 0)
    if width > 0 then
        text:ClearAllPoints()
        text:SetPoint("LEFT", startX + LAYOUT.gap, 0)
        text:SetWidth(width)
        text:SetText(ZoneText(char))
        ns.UI_SetTextColorRole(text, "Normal")
    end

    local nameHover = EnsureHover(row, "_wnNameHover", row)
    nameHover._wnChar = char
    nameHover:SetPoint("LEFT", ns.UI_GetColumnOffset("name"), 0)
    nameHover:SetSize(ns.UI_CHAR_ROW_COLUMNS.name.width, LAYOUT.hoverH)
    if row._wnLastSeenHost then
        local seenHover = EnsureHover(row, "_wnLastSeenHover", row._wnLastSeenHost)
        seenHover._wnChar = char
        seenHover:SetAllPoints(row._wnLastSeenHost)
    end
end
