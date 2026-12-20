--[[
    Warband Nexus - Profession Info Window
    Read-only detail window showing profession data for any character from DB.
    No API calls â€” all data comes from db.global.characters[charKey].

    Shows: expansion skills, concentration, knowledge (spec tabs with node details),
    equipment, recipe list, weekly knowledge progress, cooldowns.

    Opened via the Info column in ProfessionsUI (character row identity: fav, class, name, Open).
    If no data exists for the character: shows "Please login and open Profession window" message.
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
local ProfessionInfoEvents = {} -- Unique AceEvent identity for this module

local Utilities = ns.Utilities
local issecretvalue = issecretvalue
local function SafeLower(s)
    return Utilities and Utilities.SafeLower and Utilities:SafeLower(s) or ""
end
local COLORS = ns.UI_COLORS or { accent = { 0.5, 0.4, 0.7 }, accentDark = { 0.25, 0.2, 0.35 } }
local ApplyVisuals = ns.UI_ApplyVisuals
local CreateButton = ns.UI_CreateButton
local function RoleColor(role)
    local c = COLORS["text" .. role] or COLORS.textNormal or { 0.85, 0.85, 0.85 }
    return { c[1], c[2], c[3] }
end
local function SemanticGreen()
    if ns.UI_IsLightMode and ns.UI_IsLightMode() then
        return { 0.22, 0.55, 0.32 }
    end
    return { 0.3, 0.9, 0.3 }
end
local function SemanticYellow()
    local g = COLORS.gold or { 1, 0.82, 0 }
    return { g[1], g[2], g[3] }
end
local function ChromeBorder(alpha)
    alpha = alpha or 0.6
    return { COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], alpha }
end
local function GetFactory()
    return ns.UI and ns.UI.Factory
end

-- Layout constants (main shell chrome tokens from SharedWidgets `MAIN_SHELL`)
local PROF_MS = ns.UI_LAYOUT and ns.UI_LAYOUT.MAIN_SHELL or {}
local HEADER_HEIGHT = PROF_MS.HEADER_BAR_HEIGHT or 40
local PROF_CHROME_INSET = PROF_MS.FRAME_CONTENT_INSET or 2
local PROF_EDGE_PAD = PROF_CHROME_INSET * 2
--- SharedWidgets scrollbar column + gap (parity with main window MAIN_SCROLL).
local PROF_SB_COL_W = (ns.UI_GetScrollbarColumnWidth and ns.UI_GetScrollbarColumnWidth()) or 26
local PROF_SCROLL_RIGHT_RESERVE = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve())
    or (PROF_SB_COL_W + 2)
local PADDING = 12
local SECTION_GAP = 10
local LINE_HEIGHT = 18
local NODE_LINE_HEIGHT = 16
local LABEL_WIDTH = 132
local DEFAULT_WIDTH = 440
local DEFAULT_HEIGHT = 560
local MIN_WIDTH = 350
local MIN_HEIGHT = 400
local MAX_WIDTH = 600
local MAX_HEIGHT = 900
local CONTENT_WIDTH = DEFAULT_WIDTH - PADDING * 2 - PROF_SCROLL_RIGHT_RESERVE -- Updated dynamically when frame is resized

-- Tree node layout
local TREE_NODE_HEIGHT = 24                               -- each tree node row height
local TREE_NODE_GAP = 2                                   -- gap between rows
local TREE_INDENT = 16                                    -- indentation per tree depth level
local TREE_CONNECTOR_WIDTH = 2                            -- width of tree branch lines
local PROGRESS_BAR_HEIGHT = 12

-- Semantic accents (resolved at call time via helpers above)

local function NodeSurface(kind)
    if kind == "maxed" then
        local bg, border
        if ns.UI_GetSemanticPositiveCard then
            bg, border = ns.UI_GetSemanticPositiveCard(false)
        end
        if bg and border then
            return { bg[1], bg[2], bg[3], 0.9 }, { border[1], border[2], border[3], 0.6 }
        end
        local g = SemanticGreen()
        return { g[1] * 0.4, g[2] * 0.4, g[3] * 0.4, 0.9 }, { g[1], g[2], g[3], 0.6 }
    end
    if kind == "partial" then
        local surf = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("rowEven"))
            or COLORS.surfaceRowEven or COLORS.bgLight
        return { surf[1], surf[2], surf[3], 0.9 }, ChromeBorder(0.5)
    end
    local surf = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("rowOdd"))
        or COLORS.surfaceRowOdd or COLORS.bg
    local br = COLORS.border or { 0.25, 0.25, 0.3 }
    return { surf[1], surf[2], surf[3], 0.7 }, { br[1], br[2], br[3], 0.4 }
end

local format = string.format
local infoFrame = nil

-- POSITION / SIZE (db.global.professionInfo)

-- Created / written through WindowManager (no View writes into db.global; 2026-10-22).
local PROF_INFO_DB_DEFAULTS = {
    point = "CENTER", relativePoint = "CENTER", x = 0, y = 0,
    width = DEFAULT_WIDTH, height = DEFAULT_HEIGHT,
}

local function GetProfInfoDB()
    local WM = ns.WindowManager
    if not WM or not WM.GetFloatingWindowState then return nil end
    return WM:GetFloatingWindowState("professionInfo", PROF_INFO_DB_DEFAULTS)
end

local function SaveProfInfoPosition(frame)
    if not frame then return end
    local db = GetProfInfoDB()
    if not db then return end
    if frame:GetNumPoints() < 1 then return end
    ns.WindowManager:SaveFloatingWindowGeometry("professionInfo", frame, true)
end

local function RestoreProfInfoPosition(frame)
    local db = GetProfInfoDB()
    if not db then return end
    frame:ClearAllPoints()
    frame:SetPoint(db.point or "CENTER", UIParent, db.relativePoint or "CENTER", db.x or 0, db.y or 0)
    local w = db.width or DEFAULT_WIDTH
    local h = db.height or DEFAULT_HEIGHT
    if w < MIN_WIDTH then w = DEFAULT_WIDTH end
    if h < MIN_HEIGHT then h = DEFAULT_HEIGHT end
    if h > MAX_HEIGHT then h = MAX_HEIGHT end
    if w > MAX_WIDTH then w = MAX_WIDTH end
    frame:SetSize(w, h)
end

local MIDNIGHT_SKILLLINE_IDS = {
    [2906] = true, [2907] = true, [2909] = true, [2910] = true, [2912] = true, [2913] = true,
    [2914] = true, [2915] = true, [2916] = true, [2917] = true, [2918] = true,
}

-- Midnight-only filter (per WN-VERSION-midnight-policy.mdc)
-- Prefer skillLineID matching to avoid locale-dependent name checks.
local function IsMidnightExpansion(name, skillLineID)
    if skillLineID and MIDNIGHT_SKILLLINE_IDS[skillLineID] then
        return true
    end
    return name and type(name) == "string" and not (issecretvalue and issecretvalue(name))
        and name:find("Midnight", 1, true)
end

-- HELPERS

local function ColorText(text, color)
    if not color then
    local hex = (ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Bright")) or HEX.bright
        return hex .. tostring(text) .. "|r"
    end
    return format("|cff%02x%02x%02x%s|r", color[1]*255, color[2]*255, color[3]*255, tostring(text))
end

local function ValueMax(current, maximum, color)
    if not current or not maximum or maximum <= 0 then return ColorText("--", RoleColor("Muted")) end
    color = color or RoleColor("Bright")
    return ColorText(current, color) .. " / " .. ColorText(maximum, color)
end

local function ProgressColor(current, maximum)
    if not current or not maximum or maximum <= 0 then return RoleColor("Bright") end
    if current >= maximum then return SemanticGreen() end
    if current > 0 then return SemanticYellow() end
    return RoleColor("Bright")
end

local function AccentHex()
    return (ns.UI_GetAccentHexColor and ns.UI_GetAccentHexColor()) or "9966cc"
end

local function NormalizeProfessionKey(name)
    if not name or type(name) ~= "string" then return name end
    if issecretvalue and issecretvalue(name) then return name end
    return name
        :gsub("^Midnight ", "")
        :gsub("^Khaz Algar ", "")
        :gsub("^Dragon Isles ", "")
        :gsub("^Shadowlands ", "")
end

local function ResolveProfessionEquipment(charData, profName)
    if not charData or type(charData.professionEquipment) ~= "table" then return nil end
    local eqByProf = charData.professionEquipment
    local eqKey = NormalizeProfessionKey(profName) or profName
    local eqData = eqByProf[profName] or eqByProf[eqKey]

    if not eqData and (profName or eqKey) then
        for k, v in pairs(eqByProf) do
            if k ~= "_legacy" and type(v) == "table" and (v.tool or v.accessory1 or v.accessory2) then
                local norm = NormalizeProfessionKey(k)
                local kSafe = type(k) == "string" and not (issecretvalue and issecretvalue(k))
                local eqSafe = eqKey and not (issecretvalue and issecretvalue(eqKey))
                if norm == eqKey or (eqSafe and kSafe and k:find(eqKey, 1, true)) then
                    eqData = v
                    break
                end
            end
        end
    end

    return eqData
end

-- SCROLL CONTENT BUILDER

-- Ordered per-role region pools on the scroll child. Regions are never freed, so each PopulateContent
-- re-binds the regions of the previous paint (same role, same index) instead of creating new ones and
-- parking the old ones in the recycle bin. Every role has one parent, draw layer / font category and
-- set of calls, so a re-used region gets each of its properties set again; extras stay hidden.
local function BeginContentPools(scrollChild)
    local pools = scrollChild._wnProfPools
    if not pools then
        pools = {}
        scrollChild._wnProfPools = pools
    end
    for _, pool in pairs(pools) do
        pool.n = 0
        for i = 1, #pool do
            pool[i]:Hide()
        end
    end
end

--- kind "text": FontString of font category `spec`; otherwise a texture on draw layer `spec`.
local function AcquireRegion(scrollChild, role, kind, spec)
    local pools = scrollChild._wnProfPools
    local pool = pools[role]
    if not pool then
        pool = { n = 0 }
        pools[role] = pool
    end
    local n = pool.n + 1
    pool.n = n
    local region = pool[n]
    if not region then
        if kind == "text" then
            region = FontManager:CreateFontString(scrollChild, spec, "OVERLAY")
        else
            region = scrollChild:CreateTexture(nil, spec)
        end
        pool[n] = region
    end
    region:ClearAllPoints()
    region:Show()
    return region
end

local function AddSectionHeader(scrollChild, yOffset, text)
    yOffset = yOffset + SECTION_GAP
    local header = AcquireRegion(scrollChild, "sectionHeader", "text", "body")
    header:SetPoint("TOPLEFT", PADDING, -yOffset)
    header:SetWidth(CONTENT_WIDTH)
    header:SetJustifyH("LEFT")
    header:SetText("|cff" .. AccentHex() .. text .. "|r")
    yOffset = yOffset + LINE_HEIGHT + 2

    local line = AcquireRegion(scrollChild, "sectionRule", "texture", "ARTWORK")
    line:SetPoint("TOPLEFT", PADDING, -yOffset)
    line:SetSize(CONTENT_WIDTH, 1)
    line:SetColorTexture(COLORS.border[1], COLORS.border[2], COLORS.border[3], 0.35)
    yOffset = yOffset + 4
    return yOffset
end

local function AddLine(scrollChild, yOffset, label, value, indent)
    indent = indent or 0
    local lbl = AcquireRegion(scrollChild, "lineLabel", "text", "body")
    lbl:SetPoint("TOPLEFT", PADDING + indent, -yOffset)
    lbl:SetWidth(LABEL_WIDTH - indent)
    lbl:SetJustifyH("LEFT")
    lbl:SetWordWrap(false)
    lbl:SetText(ColorText(label, RoleColor("Muted")))

    local val = AcquireRegion(scrollChild, "lineValue", "text", "body")
    val:SetPoint("TOPLEFT", PADDING + LABEL_WIDTH + 5, -yOffset)
    val:SetPoint("RIGHT", scrollChild, "RIGHT", -PADDING, 0)
    val:SetJustifyH("LEFT")
    val:SetWordWrap(false)
    val:SetText(value or ColorText("--", RoleColor("Muted")))

    return yOffset + LINE_HEIGHT
end

local function AddFullWidthLine(scrollChild, yOffset, text, indent)
    indent = indent or 0
    local fs = AcquireRegion(scrollChild, "fullLine", "text", "small")
    fs:SetPoint("TOPLEFT", PADDING + indent, -yOffset)
    fs:SetWidth(CONTENT_WIDTH - indent)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    fs:SetText(text)
    return yOffset + NODE_LINE_HEIGHT
end

local function AddEmptyMessage(scrollChild, yOffset, message)
    yOffset = yOffset + 20
    local msg = AcquireRegion(scrollChild, "emptyMessage", "text", "body")
    msg:SetPoint("TOPLEFT", PADDING, -yOffset)
    msg:SetWidth(CONTENT_WIDTH)
    msg:SetJustifyH("CENTER")
    msg:SetWordWrap(true)
    msg:SetText(ColorText(message, SemanticYellow()))
    return yOffset + LINE_HEIGHT * 3
end

-- TALENT TREE VISUAL HELPERS

-- Create a small progress bar
local function AddProgressBar(scrollChild, yOffset, current, maximum, barColor, indent)
    indent = indent or 0
    local barWidth = CONTENT_WIDTH - indent
    local barX = PADDING + indent

    -- Background
    local bg = AcquireRegion(scrollChild, "barBg", "texture", "BACKGROUND")
    bg:SetPoint("TOPLEFT", barX, -yOffset)
    bg:SetSize(barWidth, PROGRESS_BAR_HEIGHT)
    local barBg = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("rowOdd"))
        or COLORS.surfaceRowOdd or COLORS.bg
    bg:SetColorTexture(barBg[1], barBg[2], barBg[3], barBg[4] or 1)

    -- Fill
    if maximum and maximum > 0 and current and current > 0 then
        local fill = AcquireRegion(scrollChild, "barFill", "texture", "ARTWORK")
        fill:SetPoint("TOPLEFT", barX, -yOffset)
        local fillW = math.max(1, math.floor(barWidth * math.min(1, current / maximum)))
        fill:SetSize(fillW, PROGRESS_BAR_HEIGHT)
        fill:SetColorTexture(barColor[1], barColor[2], barColor[3], 0.6)
    end

    -- Border lines (top, bottom, left, right)
    local progressBarEdges = {
        { "TOPLEFT", "TOPRIGHT", barWidth, 1, 0, 0 },
        { "BOTTOMLEFT", "BOTTOMRIGHT", barWidth, 1, 0, 0 },
        { "TOPLEFT", "BOTTOMLEFT", 1, PROGRESS_BAR_HEIGHT, 0, 0 },
        { "TOPRIGHT", "BOTTOMRIGHT", 1, PROGRESS_BAR_HEIGHT, 0, 0 },
    }
    for ei = 1, #progressBarEdges do
        local edge = progressBarEdges[ei]
        local line = AcquireRegion(scrollChild, "barEdge", "texture", "OVERLAY")
        line:SetPoint(edge[1], bg, edge[1], edge[5], edge[6])
        line:SetSize(edge[3], edge[4])
        line:SetColorTexture(COLORS.border[1], COLORS.border[2], COLORS.border[3], 0.35)
    end

    -- Text overlay
    local txt = AcquireRegion(scrollChild, "barText", "text", "small")
    txt:SetPoint("CENTER", bg, "CENTER", 0, 0)
    txt:SetText(ColorText(tostring(current or 0) .. " / " .. tostring(maximum or 0), RoleColor("Bright")))

    return yOffset + PROGRESS_BAR_HEIGHT + 4
end

-- Create a tab header bar with badge
local function AddTabHeader(scrollChild, yOffset, tabName, isUnlocked, spentRanks, totalRanks, allocatedNodes, totalNodes)
    local barX = PADDING + 10
    local barWidth = CONTENT_WIDTH - 10

    -- Background bar
    local bg = AcquireRegion(scrollChild, "tabBg", "texture", "BACKGROUND")
    bg:SetPoint("TOPLEFT", barX, -yOffset)
    bg:SetSize(barWidth, 24)
    if isUnlocked then
        bg:SetColorTexture(COLORS.accentDark[1], COLORS.accentDark[2], COLORS.accentDark[3], 0.7)
    else
        local locked = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("rowOdd"))
            or COLORS.surfaceRowOdd or COLORS.bg
        bg:SetColorTexture(locked[1], locked[2], locked[3], 0.7)
    end

    -- Tab name
    local name = AcquireRegion(scrollChild, "tabName", "text", "body")
    name:SetPoint("LEFT", bg, "LEFT", 8, 0)
    name:SetWidth(barWidth * 0.5)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    name:SetText(ColorText(tabName, isUnlocked and RoleColor("Bright") or RoleColor("Dim")))

    -- Status badge
    local badge = AcquireRegion(scrollChild, "tabBadge", "text", "small")
    badge:SetPoint("RIGHT", bg, "RIGHT", -8, 0)
    badge:SetJustifyH("RIGHT")
    if isUnlocked then
        local alloc = RoleColor("Bright")
        local dim = RoleColor("Dim")
        local summaryStr = ColorText(allocatedNodes .. "/" .. totalNodes, alloc)
            .. ColorText(" nodes  ", dim)
            .. ColorText(spentRanks .. "/" .. totalRanks, alloc)
            .. ColorText(" pts", dim)
        badge:SetText(summaryStr)
    else
        badge:SetText(ColorText((ns.L and ns.L["PROF_INFO_LOCKED"]) or "Locked", RoleColor("Dim")))
    end

    -- Bottom border
    local line = AcquireRegion(scrollChild, "tabLine", "texture", "ARTWORK")
    line:SetPoint("BOTTOMLEFT", bg, "BOTTOMLEFT", 0, 0)
    line:SetSize(barWidth, 1)
    line:SetColorTexture(COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 0.3)

    return yOffset + 26
end

-- TREE LAYOUT ENGINE

-- Build a tree structure from flat node list using edges and positions
local function BuildTreeHierarchy(nodes)
    if not nodes or #nodes == 0 then return {} end

    -- Index nodes by nodeID
    local byID = {}
    for i = 1, #nodes do
        local n = nodes[i]
        if n.nodeID then
            byID[n.nodeID] = n
        end
    end

    -- Build parentâ†’children map from edges
    local children = {}    -- parentID â†’ { childNode, ... }
    local hasParent = {}   -- nodeID â†’ true if this node is a child of another
    for i = 1, #nodes do
        local n = nodes[i]
        if n.edges and n.nodeID then
            for e = 1, #n.edges do
                local targetID = n.edges[e]
                if byID[targetID] then
                    if not children[n.nodeID] then children[n.nodeID] = {} end
                    children[n.nodeID][#children[n.nodeID] + 1] = byID[targetID]
                    hasParent[targetID] = true
                end
            end
        end
    end

    -- Roots = nodes with no parent
    local roots = {}
    for i = 1, #nodes do
        local n = nodes[i]
        if n.nodeID and not hasParent[n.nodeID] then
            roots[#roots + 1] = n
        end
    end

    -- If no edges or all nodes are roots, fall back to position-based tiers
    if #roots == #nodes or #roots == 0 then
        return nil -- signal to use tier-based layout
    end

    -- Sort roots by posX
    table.sort(roots, function(a, b) return (a.posX or 0) < (b.posX or 0) end)

    -- Sort children by posX
    for _, childList in pairs(children) do
        table.sort(childList, function(a, b) return (a.posX or 0) < (b.posX or 0) end)
    end

    return roots, children
end

-- Flatten tree into display order with depth info
local function FlattenTree(roots, children, result, depth)
    result = result or {}
    depth = depth or 0
    for i = 1, #roots do
        local node = roots[i]
        result[#result + 1] = { node = node, depth = depth }
        local childList = children and children[node.nodeID]
        if childList then
            FlattenTree(childList, children, result, depth + 1)
        end
    end
    return result
end

-- Build tier-based layout from positions (fallback when no edge data)
local function BuildTierLayout(nodes)
    if not nodes or #nodes == 0 then return {} end

    -- Group by posY into tiers
    local tiers = {}
    local tierKeys = {}
    for i = 1, #nodes do
        local n = nodes[i]
        local y = n.posY or 0
        if not tiers[y] then
            tiers[y] = {}
            tierKeys[#tierKeys + 1] = y
        end
        tiers[y][#tiers[y] + 1] = n
    end

    -- Sort tiers by Y (top to bottom)
    table.sort(tierKeys)

    -- Sort nodes within each tier by X
    for tki = 1, #tierKeys do
        local y = tierKeys[tki]
        table.sort(tiers[y], function(a, b) return (a.posX or 0) < (b.posX or 0) end)
    end

    -- Flatten with depth based on tier index
    local result = {}
    for tierIdx = 1, #tierKeys do
        local y = tierKeys[tierIdx]
        local depth = tierIdx - 1
        local tierNodes = tiers[y]
        for ni = 1, #tierNodes do
            local node = tierNodes[ni]
            result[#result + 1] = { node = node, depth = depth }
        end
    end
    return result
end

-- Draw a single tree node row with branch indicators
local function AddTreeNodeRow(scrollChild, yOffset, node, depth, isLastInGroup, hasChildren)
    local indent = PADDING + 10 + depth * TREE_INDENT
    local rowWidth = CONTENT_WIDTH - 10 - depth * TREE_INDENT
    local currentRank = node.currentRank or 0
    local maxRanks = node.maxRanks or 1
    local isMaxed = currentRank >= maxRanks
    local isAllocated = currentRank > 0

    -- Row background
    local bg = AcquireRegion(scrollChild, "nodeBg", "texture", "BACKGROUND")
    bg:SetPoint("TOPLEFT", indent, -yOffset)
    bg:SetSize(rowWidth, TREE_NODE_HEIGHT)
    local nodeBg, nodeBorder
    if isMaxed then
        nodeBg, nodeBorder = NodeSurface("maxed")
    elseif isAllocated then
        nodeBg, nodeBorder = NodeSurface("partial")
    else
        nodeBg, nodeBorder = NodeSurface("empty")
    end
    bg:SetColorTexture(nodeBg[1], nodeBg[2], nodeBg[3], nodeBg[4])

    -- Tree branch connector (for depth > 0)
    if depth > 0 then
        local connectorX = indent - TREE_INDENT + 6
        -- Vertical line
        local vline = AcquireRegion(scrollChild, "nodeVLine", "texture", "ARTWORK")
        vline:SetPoint("TOPLEFT", connectorX, -(yOffset - TREE_NODE_GAP))
        vline:SetSize(TREE_CONNECTOR_WIDTH, TREE_NODE_HEIGHT / 2 + TREE_NODE_GAP)
        local connColor = isAllocated and { 0.4, 0.7, 1, 0.4 } or { 0.3, 0.3, 0.35, 0.3 }
        vline:SetColorTexture(connColor[1], connColor[2], connColor[3], connColor[4])

        -- Horizontal line
        local hline = AcquireRegion(scrollChild, "nodeHLine", "texture", "ARTWORK")
        hline:SetPoint("TOPLEFT", connectorX, -(yOffset + TREE_NODE_HEIGHT / 2 - 1))
        hline:SetSize(TREE_INDENT - 8, TREE_CONNECTOR_WIDTH)
        hline:SetColorTexture(connColor[1], connColor[2], connColor[3], connColor[4])
    end

    -- Left indicator bar
    local indicator = AcquireRegion(scrollChild, "nodeIndicator", "texture", "ARTWORK")
    indicator:SetSize(3, TREE_NODE_HEIGHT - 4)
    indicator:SetPoint("LEFT", bg, "LEFT", 2, 0)
    if isMaxed then
        local g = SemanticGreen()
        indicator:SetColorTexture(g[1], g[2], g[3], 0.9)
    elseif isAllocated then
        local ac = COLORS.accent
        indicator:SetColorTexture(ac[1], ac[2], ac[3], 0.9)
    else
        local dim = RoleColor("Dim")
        indicator:SetColorTexture(dim[1], dim[2], dim[3], 0.5)
    end

    -- Node name
    local nameText = AcquireRegion(scrollChild, "nodeName", "text", "small")
    nameText:SetPoint("LEFT", bg, "LEFT", 9, 0)
    nameText:SetWidth(rowWidth - 55)
    nameText:SetJustifyH("LEFT")
    nameText:SetWordWrap(false)
    local nameColor = isMaxed and RoleColor("Bright") or (isAllocated and RoleColor("Bright") or RoleColor("Dim"))
    nameText:SetText(ColorText(node.name or "?", nameColor))

    -- Rank badge
    local rankText = AcquireRegion(scrollChild, "nodeRank", "text", "small")
    rankText:SetPoint("RIGHT", bg, "RIGHT", -6, 0)
    rankText:SetJustifyH("RIGHT")
    local rankColor = isMaxed and SemanticGreen() or (isAllocated and SemanticYellow() or RoleColor("Dim"))
    rankText:SetText(ColorText(currentRank .. "/" .. maxRanks, rankColor))

    -- Subtle border
    local borderColor = nodeBorder
    local treeRowEdges = {
        { "TOPLEFT", rowWidth, 1 },
        { "BOTTOMLEFT", rowWidth, 1 },
        { "TOPLEFT", 1, TREE_NODE_HEIGHT },
    }
    for ei = 1, #treeRowEdges do
        local edge = treeRowEdges[ei]
        local bline = AcquireRegion(scrollChild, "nodeEdge", "texture", "OVERLAY")
        bline:SetPoint(edge[1], bg, edge[1], 0, 0)
        bline:SetSize(edge[2], edge[3])
        bline:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4])
    end
    -- Right border
    local rbline = AcquireRegion(scrollChild, "nodeEdge", "texture", "OVERLAY")
    rbline:SetPoint("TOPRIGHT", bg, "TOPRIGHT", 0, 0)
    rbline:SetSize(1, TREE_NODE_HEIGHT)
    rbline:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4])

    return yOffset + TREE_NODE_HEIGHT + TREE_NODE_GAP
end

-- Render the full talent tree for a spec tab
local function AddTalentTree(scrollChild, yOffset, nodes)
    if not nodes or #nodes == 0 then return yOffset end

    -- Try to build tree hierarchy from edges
    local roots, childrenMap = BuildTreeHierarchy(nodes)
    local displayList

    if roots and childrenMap then
        -- Edge-based tree
        displayList = FlattenTree(roots, childrenMap)
    else
        -- Fallback: position-based tier layout
        displayList = BuildTierLayout(nodes)
    end

    if not displayList or #displayList == 0 then
        -- Final fallback: flat alphabetical list
        displayList = {}
        local sorted = {}
        for i = 1, #nodes do sorted[#sorted + 1] = nodes[i] end
        table.sort(sorted, function(a, b) return SafeLower(a.name) < SafeLower(b.name) end)
        for i = 1, #sorted do
            displayList[i] = { node = sorted[i], depth = 0 }
        end
    end

    -- Determine which entries have children (for visual hints)
    local hasChildAtDepth = {}
    for i = 1, #displayList do
        local nextDepth = displayList[i + 1] and displayList[i + 1].depth or 0
        hasChildAtDepth[i] = nextDepth > displayList[i].depth
    end

    -- Render each node
    for i = 1, #displayList do
        local entry = displayList[i]
        local isLast = not displayList[i + 1] or displayList[i + 1].depth <= entry.depth
        yOffset = AddTreeNodeRow(scrollChild, yOffset, entry.node, entry.depth, isLast, hasChildAtDepth[i])
    end

    return yOffset
end

-- POPULATE WINDOW CONTENT

local function PopulateContent(scrollChild, charData, charKey, profName, profSlot)
    -- Update content width from current frame size (for resizable window)
    local frame = scrollChild:GetParent() and scrollChild:GetParent():GetParent()
    if frame and frame.GetWidth then
        local w = frame:GetWidth()
        if w and w > 0 then
            CONTENT_WIDTH = w - PADDING * 2 - PROF_SCROLL_RIGHT_RESERVE
        end
    end
    scrollChild:SetWidth(CONTENT_WIDTH + PADDING * 2)

    -- Clear previous content: hide every pooled region; this paint re-acquires what it shows.
    BeginContentPools(scrollChild)

    local yOffset = PADDING

    -- Find relevant skillLineIDs for Midnight only
    local relevantSkillLines = {}
    local midnightExpansions = {}
    if charData.professionExpansions and charData.professionExpansions[profName] then
        local profExpansions = charData.professionExpansions[profName]
        for exi = 1, #profExpansions do
            local exp = profExpansions[exi]
            if IsMidnightExpansion(exp.name, exp.skillLineID) then
                if exp.skillLineID then
                    relevantSkillLines[#relevantSkillLines + 1] = exp.skillLineID
                end
                midnightExpansions[#midnightExpansions + 1] = exp
            end
        end
    end

    -- Check data availability (Midnight only)
    local hasExpansions = #midnightExpansions > 0
    local hasConcentration = false
    local hasKnowledge = false
    local hasRecipes = false
    local hasEquipment = false
    local hasCooldowns = false

    -- Check data availability
    if charData.concentration then
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            if charData.concentration[slID] then hasConcentration = true; break end
        end
    end
    if charData.knowledgeData then
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            if charData.knowledgeData[slID] then hasKnowledge = true; break end
        end
    end
    if charData.recipes then
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            if charData.recipes[slID] then hasRecipes = true; break end
        end
    end

    local eqData = ResolveProfessionEquipment(charData, profName)
    hasEquipment = eqData and (eqData.tool or eqData.accessory1 or eqData.accessory2) or false

    if charData.professionCooldowns then
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            if charData.professionCooldowns[slID] and next(charData.professionCooldowns[slID]) then
                hasCooldowns = true; break
            end
        end
    end

    local hasAnyData = hasExpansions or hasConcentration or hasKnowledge or hasRecipes or hasEquipment or hasCooldowns

    if not hasAnyData then
        yOffset = AddEmptyMessage(scrollChild, yOffset,
            (ns.L and ns.L["PROF_INFO_NO_DATA"]) or "No profession data available.\nPlease login on this character and open the Profession window (K) to collect data.")
        scrollChild:SetHeight(yOffset + PADDING)
        return
    end

    if hasExpansions then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["PROF_INFO_SKILLS"]) or "Expansion Skills")
        for exi = 1, #midnightExpansions do
            local exp = midnightExpansions[exi]
            local cur = exp.skillLevel or 0
            local mx = exp.maxSkillLevel or 0
            local color = ProgressColor(cur, mx)
            yOffset = AddLine(scrollChild, yOffset, exp.name or "?", ValueMax(cur, mx, color))
        end
    end

    if hasConcentration then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["CONCENTRATION"]) or "Concentration")
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            local concData = charData.concentration[slID]
            if concData and concData.max and concData.max > 0 then
                local current = concData.current or 0
                if WarbandNexus.GetEstimatedConcentration then
                    local estOk, estVal = pcall(WarbandNexus.GetEstimatedConcentration, WarbandNexus, concData)
                    if estOk and type(estVal) == "number" then current = estVal end
                end
                local concMax = concData.max or 0
                local color = ProgressColor(current, concMax)
                local expLabel = concData.expansionName or concData.professionName or ("SkillLine " .. slID)
                yOffset = AddLine(scrollChild, yOffset, expLabel, ValueMax(current, concMax, color))

                -- Recharge time
                if current < concMax and WarbandNexus.GetConcentrationTimeToFull then
                    local tsOk, ts = pcall(WarbandNexus.GetConcentrationTimeToFull, WarbandNexus, concData)
                    if tsOk and ts and ts ~= "" and ts ~= "Full" then
                        yOffset = AddLine(scrollChild, yOffset, (ns.L and ns.L["RECHARGE"]) or "Recharge", ColorText(ts, SemanticYellow()), 10)
                    end
                end
            end
        end
    end

    if hasKnowledge then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["KNOWLEDGE"]) or "Knowledge")
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            local kd = charData.knowledgeData[slID]
            if kd then
                local spent = kd.spentPoints or 0
                local unspent = kd.unspentPoints or 0
                local maxPts = kd.maxPoints or 0
                local current = spent + unspent
                local label = kd.expansionName or kd.professionName or ("SkillLine " .. slID)

                -- Knowledge progress bar
                local barColor = ProgressColor(current, maxPts)
                yOffset = AddLine(scrollChild, yOffset, label, ValueMax(current, maxPts, barColor))
                yOffset = AddProgressBar(scrollChild, yOffset, current, maxPts, barColor, 10)

                if unspent > 0 then
                    yOffset = AddLine(scrollChild, yOffset, (ns.L and ns.L["UNSPENT_POINTS"]) or "Unspent", ColorText(unspent, SemanticYellow()), 10)
                end

                -- Specialization Tabs: only tab-level summary (spent/total pts), no inner node list
                if kd.specTabs and #kd.specTabs > 0 then
                    yOffset = yOffset + 4
                    for sti = 1, #kd.specTabs do
                        local tab = kd.specTabs[sti]
                        local stateTxt = tab.state or "?"
                        local stateLower = (type(stateTxt) == "string" and not (issecretvalue and issecretvalue(stateTxt)))
                            and stateTxt:lower() or ""
                        local isUnlocked = (stateTxt == "1" or stateLower == "unlocked")
                        local allocatedCount, totalRanks, spentRanks, totalNodes =
                            tab.allocatedNodes, tab.totalRanks, tab.spentRanks, tab.totalNodes
                        if totalRanks == nil and tab.nodes then
                            allocatedCount, totalRanks, spentRanks, totalNodes = 0, 0, 0, 0
                            for ni = 1, #tab.nodes do
                                local node = tab.nodes[ni]
                                if node then
                                    totalRanks = totalRanks + (node.maxRanks or 0)
                                    spentRanks = spentRanks + (node.currentRank or 0)
                                    if (node.currentRank or 0) > 0 then
                                        allocatedCount = allocatedCount + 1
                                    end
                                    totalNodes = totalNodes + 1
                                end
                            end
                        end
                        allocatedCount = allocatedCount or 0
                        totalRanks = totalRanks or 0
                        spentRanks = spentRanks or 0
                        totalNodes = totalNodes or 0

                        -- Tab header bar with summary (e.g. Alchemical Mastery: 15/30 pts)
                        yOffset = AddTabHeader(scrollChild, yOffset, tab.name or "?",
                            isUnlocked, spentRanks, totalRanks, allocatedCount, totalNodes)

                        yOffset = yOffset + 2
                    end
                end
            end
        end
    end

    if hasEquipment then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["EQUIPMENT"]) or "Equipment")
        local slotLabels = {
            tool = (ns.L and ns.L["PROF_INFO_TOOL"]) or "Tool",
            accessory1 = (ns.L and ns.L["PROF_INFO_ACC1"]) or "Accessory 1",
            accessory2 = (ns.L and ns.L["PROF_INFO_ACC2"]) or "Accessory 2",
        }
        local equipSlotKeys = { "tool", "accessory1", "accessory2" }
        for ski = 1, #equipSlotKeys do
            local slotKey = equipSlotKeys[ski]
            local item = eqData[slotKey]
            if item then
                local iconStr = item.icon and format("|T%s:0|t ", tostring(item.icon)) or ""
                yOffset = AddLine(scrollChild, yOffset, slotLabels[slotKey], iconStr .. ColorText(item.name or "Unknown", RoleColor("Bright")))
            end
        end
    end

    if hasRecipes then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["RECIPES"]) or "Recipes")
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            local rd = charData.recipes[slID]
            if rd then
                -- Summary line
                local label = rd.expansionName or rd.professionName or ("SkillLine " .. slID)
                local knownColor = ProgressColor(rd.knownCount or 0, rd.totalCount or 0)
                yOffset = AddLine(scrollChild, yOffset, label .. " " .. ((ns.L and ns.L["PROF_INFO_KNOWN"]) or "Known"),
                    ValueMax(rd.knownCount or 0, rd.totalCount or 0, knownColor))

                if rd.firstCraftTotalCount and rd.firstCraftTotalCount > 0 then
                    local fcColor = ProgressColor(rd.firstCraftDoneCount or 0, rd.firstCraftTotalCount)
                    yOffset = AddLine(scrollChild, yOffset, (ns.L and ns.L["FIRST_CRAFT"]) or "First Craft",
                        ValueMax(rd.firstCraftDoneCount or 0, rd.firstCraftTotalCount, fcColor), 10)
                end

                -- Recipe list (detailed)
                if rd.recipeList and #rd.recipeList > 0 then
                    yOffset = yOffset + 4
                    -- Sort: learned first, then alphabetical
                    local sorted = {}
                    for idx = 1, #rd.recipeList do
                        local recipe = rd.recipeList[idx]
                        if not (recipe and not recipe.learned and ns.IsScrappedOrUnobtainableRecipe and ns.IsScrappedOrUnobtainableRecipe(recipe.recipeID, nil, recipe.name)) then
                            sorted[#sorted + 1] = recipe
                        end
                    end
                    table.sort(sorted, function(a, b)
                        -- learned is true or absent (nil) since 2026-10-22; older rows may still hold false.
                        local aL, bL = a.learned == true, b.learned == true
                        if aL ~= bL then return aL end
                        return SafeLower(a.name) < SafeLower(b.name)
                    end)

                    for ri = 1, #sorted do
                        local recipe = sorted[ri]
                        local iconStr = recipe.icon and format("|T%s:14:14:0:0|t ", tostring(recipe.icon)) or ""
                        local nameColor = recipe.learned and RoleColor("Bright") or RoleColor("Dim")
                        local statusStr = recipe.learned and "" or ("  " .. ColorText("(" .. ((ns.L and ns.L["PROF_INFO_UNLEARNED"]) or "Unlearned") .. ")", RoleColor("Dim")))
                        yOffset = AddFullWidthLine(scrollChild, yOffset, iconStr .. ColorText(recipe.name or "?", nameColor) .. statusStr, 10)
                    end
                end
            end
        end
    end

    local hasWeeklyProgress = false
    local weeklyData = {}
    for sli = 1, #relevantSkillLines do
        local slID = relevantSkillLines[sli]
        local progress = ns.GetCharacterWeeklyKnowledge and ns.GetCharacterWeeklyKnowledge(charData, slID)
        if not progress then
            local bucket = charData.professionData and charData.professionData.bySkillLine and charData.professionData.bySkillLine[slID]
            progress = bucket and bucket.weeklyKnowledge
            if not progress and charData.professionWeeklyKnowledge then
                progress = charData.professionWeeklyKnowledge[slID]
            end
            if progress and ns.ProfessionService and ns.ProfessionService.SanitizeWeeklyKnowledgeProgress then
                progress = ns.ProfessionService:SanitizeWeeklyKnowledgeProgress(progress)
            end
        end
        if progress then
            weeklyData[slID] = progress
            hasWeeklyProgress = true
        end
    end

    if hasWeeklyProgress then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["PROF_INFO_WEEKLY"]) or "Weekly Knowledge Progress")
        local sourceKeys = { "uniques", "treatise", "weeklyQuest", "treasure", "gathering", "catchUp" }
        local sourceLabels = {
            uniques = (ns.L and ns.L["UNIQUES"]) or "Uniques",
            treatise = (ns.L and ns.L["TREATISE"]) or "Treatise",
            weeklyQuest = (ns.L and ns.L["WEEKLY_QUEST_CAT"]) or "Weekly Quest",
            treasure = (ns.L and ns.L["SOURCE_TYPE_TREASURE"]) or "Treasure",
            gathering = (ns.L and ns.L["GATHERING"]) or "Gathering",
            catchUp = (ns.L and ns.L["CATCH_UP"]) or "Catch Up",
        }
        for _, progress in pairs(weeklyData) do
            for ski = 1, #sourceKeys do
                local key = sourceKeys[ski]
                local entry = progress[key]
                if entry and entry.total and entry.total > 0 then
                    local color = ProgressColor(entry.current or 0, entry.total)
                    yOffset = AddLine(scrollChild, yOffset, sourceLabels[key] or key,
                        ValueMax(entry.current or 0, entry.total, color))
                end
            end
            break -- Only show first matching skillLine's weekly data
        end
    end

    if hasCooldowns then
        yOffset = AddSectionHeader(scrollChild, yOffset, (ns.L and ns.L["PROF_INFO_COOLDOWNS"]) or "Cooldowns")
        local now = time()
        for sli = 1, #relevantSkillLines do
            local slID = relevantSkillLines[sli]
            local cdTable = charData.professionCooldowns[slID]
            if cdTable then
                for recipeID, cd in pairs(cdTable) do
                    local iconStr = cd.recipeIcon and format("|T%s:0|t ", tostring(cd.recipeIcon)) or ""
                    local statusText
                    if cd.cooldownEnd and cd.cooldownEnd > now then
                        local remaining = cd.cooldownEnd - now
                        local hours = math.floor(remaining / 3600)
                        local minutes = math.floor((remaining % 3600) / 60)
                        if hours > 0 then
                            statusText = ColorText(format("%dh %dm", hours, minutes), SemanticYellow())
                        else
                            statusText = ColorText(format("%dm", math.max(1, minutes)), SemanticYellow())
                        end
                    else
                        statusText = ColorText((ns.L and ns.L["PROF_INFO_READY"]) or "Ready", SemanticGreen())
                    end
                    yOffset = AddLine(scrollChild, yOffset, iconStr .. (cd.recipeName or "Unknown"), statusText)
                end
            end
        end
    end

    yOffset = yOffset + SECTION_GAP
    local lastUpdate = 0
    if charData.professionData and charData.professionData.lastUpdate then
        lastUpdate = charData.professionData.lastUpdate
    end
    if lastUpdate > 0 then
        local elapsed = time() - lastUpdate
        local timeStr
        if elapsed < 60 then timeStr = "< 1m ago"
        elseif elapsed < 3600 then timeStr = format("%dm ago", math.floor(elapsed / 60))
        elseif elapsed < 86400 then timeStr = format("%dh ago", math.floor(elapsed / 3600))
        else timeStr = format("%dd ago", math.floor(elapsed / 86400))
        end
        yOffset = AddLine(scrollChild, yOffset, (ns.L and ns.L["PROF_INFO_LAST_UPDATE"]) or "Last Updated", ColorText(timeStr, RoleColor("Muted")))
    end

    scrollChild:SetHeight(yOffset + PADDING)
    local factory = GetFactory()
    local scrollFrame = scrollChild:GetParent()
    if factory and factory.UpdateScrollBarVisibility and scrollFrame then
        factory:UpdateScrollBarVisibility(scrollFrame)
    end
end

-- CREATE / SHOW WINDOW

local function CreateInfoFrame()
    if infoFrame then return infoFrame end

    local factory = GetFactory()
    if not factory or not factory.CreateContainer then return nil end

    local frame = factory:CreateContainer(UIParent, DEFAULT_WIDTH, DEFAULT_HEIGHT, false, "WarbandNexus_ProfessionInfo")
    if not frame then return nil end
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:SetResizable(true)
    frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    if frame.SetMinResize then
        frame:SetMinResize(MIN_WIDTH, MIN_HEIGHT)
    end
    if frame.SetMaxResize then
        frame:SetMaxResize(MAX_WIDTH, MAX_HEIGHT)
    end
    frame:SetClampedToScreen(true)
    RestoreProfInfoPosition(frame)

    if ns.UI_RegisterScaledFrame then
        ns.UI_RegisterScaledFrame(frame)
    elseif ns.UI_ApplyAddonUIScale then
        ns.UI_ApplyAddonUIScale(frame)
    end

    -- WindowManager: standardized strata/level + ESC + combat hide
    if ns.WindowManager then
        ns.WindowManager:ApplyStrata(frame, ns.WindowManager.PRIORITY.FLOATING)
        ns.WindowManager:Register(frame, ns.WindowManager.PRIORITY.FLOATING)
        ns.WindowManager:InstallESCHandler(frame)
    else
        frame:SetFrameStrata("HIGH")
        frame:SetFrameLevel(120)
    end

    if ns.UI_ApplyFloatingWindowShellChrome then
        ns.UI_ApplyFloatingWindowShellChrome(frame)
    elseif ns.UI_ApplyStandardCardElevatedChrome then
        ns.UI_ApplyStandardCardElevatedChrome(frame)
    elseif ApplyVisuals then
        ApplyVisuals(frame, {0.03, 0.03, 0.05, 0.98}, {COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 0.8})
    end

    -- Header (Factory shell; width synced on resize â€” no TOPRIGHT anchor)
    local header = factory:CreateContainer(frame, math.max(1, frame:GetWidth() - PROF_EDGE_PAD), HEADER_HEIGHT, false)
    if not header then return nil end
    frame._profInfoHeaderShell = header
    header:SetPoint("TOPLEFT", PROF_CHROME_INSET, -PROF_CHROME_INSET)
    header:SetFrameLevel(frame:GetFrameLevel() + 10)
    if ApplyVisuals then
        if ns.UI_ApplyFloatingWindowHeaderChrome then
            ns.UI_ApplyFloatingWindowHeaderChrome(header)
        else
            ApplyVisuals(header, { COLORS.accentDark[1], COLORS.accentDark[2], COLORS.accentDark[3], 1 }, ChromeBorder(0.6))
        end
    end

    -- Combat-safe, scale-correct drag handler
    header:EnableMouse(true)
    if ns.WindowManager and ns.WindowManager.InstallDragHandler then
        ns.WindowManager:InstallDragHandler(header, frame, function()
            SaveProfInfoPosition(frame)
        end)
    else
        header:RegisterForDrag("LeftButton")
        header:SetScript("OnDragStart", function() frame:StartMoving() end)
        header:SetScript("OnDragStop", function()
            frame:StopMovingOrSizing()
            SaveProfInfoPosition(frame)
        end)
    end

    -- Icon
    frame.headerIcon = header:CreateTexture(nil, "ARTWORK")
    frame.headerIcon:SetSize(24, 24)
    frame.headerIcon:SetPoint("LEFT", 12, 0)

    -- Title
    frame.titleText = FontManager:CreateFontString(header, FontManager:GetFontRole("windowChromeTitle"), "OVERLAY")
    frame.titleText:SetPoint("LEFT", frame.headerIcon, "RIGHT", 8, 0)
    frame.titleText:SetPoint("RIGHT", header, "RIGHT", -40, 0)
    frame.titleText:SetJustifyH("LEFT")
    ns.UI_SetTextColorRole(frame.titleText, "Bright")

    -- Close button
    local closeBg = (ns.UI_GetCloseButtonBackdrop and ns.UI_GetCloseButtonBackdrop()) or COLORS.bgCard
    local closeBtn = CreateButton(header, 24, 24, closeBg, ChromeBorder(0.6), false)
    closeBtn:SetPoint("RIGHT", -8, 0)
    local closeIcon = closeBtn:CreateTexture(nil, "ARTWORK")
    closeIcon:SetSize(14, 14)
    closeIcon:SetPoint("CENTER")
    ns.UI_SetIcon(closeIcon, "close")
    closeIcon:SetVertexColor(1, 1, 1, 0.75)
    closeBtn:SetScript("OnEnter", function()
        closeIcon:SetVertexColor(1, 1, 1, 1)
    end)
    closeBtn:SetScript("OnLeave", function()
        closeIcon:SetVertexColor(1, 1, 1, 0.75)
    end)
    closeBtn:SetScript("OnClick", function() frame:Hide() end)

    local scrollFrame
    if factory and factory.CreateScrollFrame then
        scrollFrame = factory:CreateScrollFrame(frame, "UIPanelScrollFrameTemplate", true)
    else
        scrollFrame = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    end
    scrollFrame:SetPoint("TOPLEFT", PROF_EDGE_PAD, -(HEADER_HEIGHT + PROF_EDGE_PAD))
    scrollFrame:SetPoint("BOTTOMRIGHT", -(PROF_SCROLL_RIGHT_RESERVE + PROF_EDGE_PAD), PROF_EDGE_PAD)

    local scrollChild = factory:CreateContainer(scrollFrame, CONTENT_WIDTH + PADDING * 2, 512, false)
    if not scrollChild then
        scrollChild = CreateFrame("Frame", nil, scrollFrame)
        scrollChild:SetWidth(CONTENT_WIDTH + PADDING * 2)
    end
    scrollFrame:SetScrollChild(scrollChild)

    if factory and scrollFrame.ScrollBar then
        local scrollBarColumn = factory.CreateBareScrollBarColumn and factory:CreateBareScrollBarColumn(frame, PROF_SB_COL_W)
            or factory:CreateScrollBarColumn(frame, PROF_SB_COL_W, 0, 0)
        frame.scrollBarColumn = scrollBarColumn
        -- Dynamic lane: the column only keeps its space while the content overflows, so a
        -- window whose text fits uses its full width instead of leaving an empty right strip.
        if scrollBarColumn and factory.WireScrollLaneWithInsets then
            factory:WireScrollLaneWithInsets(scrollFrame, frame, scrollBarColumn, {
                left = PROF_EDGE_PAD, top = HEADER_HEIGHT + PROF_EDGE_PAD,
                right = PROF_EDGE_PAD, bottom = PROF_EDGE_PAD, gap = 2,
            })
        elseif scrollBarColumn and factory.EnsureScrollBarColumnSync then
            factory:EnsureScrollBarColumnSync(scrollFrame, scrollBarColumn, { width = PROF_SB_COL_W, gap = 2 })
        elseif scrollBarColumn and factory.SyncScrollBarColumnToViewport then
            factory:SyncScrollBarColumnToViewport(scrollFrame, scrollBarColumn, { width = PROF_SB_COL_W, gap = 2 })
        elseif scrollBarColumn and factory.PositionScrollBarInContainer then
            factory:PositionScrollBarInContainer(scrollFrame.ScrollBar, scrollBarColumn, 0)
        end
    end

    frame.scrollFrame = scrollFrame
    frame.scrollChild = scrollChild

    -- Resize grip (bottom-right): plain button chrome; Blizzard grabber textures
    local resizer = CreateButton(frame, 16, 16, nil, nil, true)
    resizer:SetPoint("BOTTOMRIGHT", -PROF_CHROME_INSET, PROF_CHROME_INSET)
    resizer:SetNormalTexture(ns.UI_GetIconFile("resize_grip"))
    resizer:SetHighlightTexture(ns.UI_GetIconFile("resize_grip"))
    resizer:SetPushedTexture(ns.UI_GetIconFile("resize_grip"))
    resizer:EnableMouse(true)
    resizer:SetFrameStrata(frame:GetFrameStrata())
    resizer:SetFrameLevel(frame:GetFrameLevel() + 50)
    resizer:SetScript("OnMouseDown", function()
        if not InCombatLockdown() then frame:StartSizing("BOTTOMRIGHT") end
    end)
    resizer:SetScript("OnMouseUp", function()
        frame:StopMovingOrSizing()
        SaveProfInfoPosition(frame)
        if frame.scrollChild and frame._charData and frame._profName then
            PopulateContent(frame.scrollChild, frame._charData, frame._charKey, frame._profName, frame._profSlot)
        end
    end)

    frame:SetScript("OnSizeChanged", function()
        if frame._profInfoHeaderShell then
            frame._profInfoHeaderShell:SetWidth(math.max(1, frame:GetWidth() - PROF_EDGE_PAD))
        end
        if frame.scrollFrame and frame.scrollChild then
            frame.scrollChild:SetWidth(frame.scrollFrame:GetWidth())
        end
    end)

    frame:SetScript("OnShow", function()
        if frame.scrollFrame and frame.scrollChild then
            frame.scrollChild:SetWidth(frame.scrollFrame:GetWidth())
        end
    end)

    frame:SetScript("OnHide", function()
        SaveProfInfoPosition(frame)
    end)

    -- ESC handled by WindowManager (no UISpecialFrames to avoid taint)

    infoFrame = frame
    return frame
end

-- PUBLIC API

function WarbandNexus:ShowProfessionInfo(charKey, profName, profSlot)
    if not charKey or not profName then return end
    if not self.db or not self.db.global or not self.db.global.characters then return end

    local charData = self.db.global.characters[charKey]
    if not charData then return end

    local frame = CreateInfoFrame()
    if not frame then return end

    -- Update header
    local charName = ns.CharDisplayName(charData, charKey)
    local classColor = RAID_CLASS_COLORS[charData.classFile] or { r = 1, g = 1, b = 1 }
    local coloredName = format("|cff%02x%02x%02x%s|r", classColor.r*255, classColor.g*255, classColor.b*255, charName)
    frame.titleText:SetText(coloredName .. " - " .. profName)

    -- Update icon
    if profSlot and profSlot.icon then
        frame.headerIcon:SetTexture(profSlot.icon)
        frame.headerIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        frame.headerIcon:Show()
    else
        frame.headerIcon:Hide()
    end

    -- Store for resize-triggered repopulate
    frame._charData = charData
    frame._charKey = charKey
    frame._profName = profName
    frame._profSlot = profSlot

    -- Populate content
    PopulateContent(frame.scrollChild, charData, charKey, profName, profSlot)

    frame:Show()
end

local function RefreshVisibleProfessionInfo(updatedCharKey)
    local frame = infoFrame
    if not frame or not frame:IsShown() then return end
    if not frame._charKey or not frame._profName then return end
    if updatedCharKey and updatedCharKey ~= frame._charKey then return end
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.global or not WarbandNexus.db.global.characters then return end

    local latestCharData = WarbandNexus.db.global.characters[frame._charKey]
    if not latestCharData then return end

    frame._charData = latestCharData
    PopulateContent(frame.scrollChild, latestCharData, frame._charKey, frame._profName, frame._profSlot)
end

if WarbandNexus and WarbandNexus.RegisterMessage then
    WarbandNexus.RegisterMessage(ProfessionInfoEvents, E.PROFESSION_EQUIPMENT_UPDATED, function(_, charKey)
        RefreshVisibleProfessionInfo(charKey)
    end)
    WarbandNexus.RegisterMessage(ProfessionInfoEvents, E.PROFESSION_DATA_UPDATED, function(_, charKey)
        RefreshVisibleProfessionInfo(charKey)
    end)
    WarbandNexus.RegisterMessage(ProfessionInfoEvents, E.FONT_CHANGED, function()
        if ns.ProfessionInfoWindow and ns.ProfessionInfoWindow.RefreshTheme then
            ns.ProfessionInfoWindow.RefreshTheme()
        end
    end)
end

ns.ProfessionInfoWindow = ns.ProfessionInfoWindow or {}
function ns.ProfessionInfoWindow.RefreshTheme()
    local frame = infoFrame
    if not frame or not frame:IsShown() then return end
    if ns.UI_ApplyFloatingWindowShellChrome then
        ns.UI_ApplyFloatingWindowShellChrome(frame)
    elseif ns.UI_ApplyStandardCardElevatedChrome then
        ns.UI_ApplyStandardCardElevatedChrome(frame)
    end
    local header = frame._profInfoHeaderShell
    if header then
        if ns.UI_ApplyFloatingWindowHeaderChrome then
            ns.UI_ApplyFloatingWindowHeaderChrome(header)
        elseif ApplyVisuals then
            ApplyVisuals(header, { COLORS.accentDark[1], COLORS.accentDark[2], COLORS.accentDark[3], 1 }, ChromeBorder(0.6))
        end
    end
    if frame.titleText then
        ns.UI_SetTextColorRole(frame.titleText, "Bright")
    end
    RefreshVisibleProfessionInfo(nil)
end
