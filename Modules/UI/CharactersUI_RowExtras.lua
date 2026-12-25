--[[
    Warband Nexus - Characters tab: last known location of a row.
    Shown in the tooltip of the name and Last Seen cells; it has no column of its own.
]]
local _, ns = ...
local CharactersUI = assert(ns.CharactersUI, "CharactersUI_RowExtras: load Modules/UI/CharactersUI.lua first")
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end

local LAYOUT = { hoverH = 40 }

local function ZoneText(char)
    local zone = char.zoneName
    return zone and zone ~= "" and zone or "--"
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

--- Place the hover areas that show the location.
---@param row Frame a character row whose other columns are laid out
function CharactersUI.LayoutRowTooltips(row)
    local char = row._wnCharRowChar
    if not char then return end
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
