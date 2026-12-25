--[[
    Warband Nexus - Currency Cache Service: category tree merge
    A scan lists only what the scanning character has discovered. The saved tree (currencyData.headers)
    serves every character, so categories and currencies found by others are carried into the new tree.
]]

local ADDON_NAME, ns = ...
local Tree = {}
ns.CurrencyTree = Tree

local function CollectPlaced(nodes, placed)
    for i = 1, #nodes do
        local ids = nodes[i].currencies or {}
        for j = 1, #ids do placed[ids[j]] = true end
        CollectPlaced(nodes[i].children or {}, placed)
    end
    return placed
end
Tree.CollectPlaced = CollectPlaced

--- Copy of a saved node (and its children) that holds only currencies `keep` accepts; nil if none is left.
local function PrunedCopy(node, depth, placed, keep)
    local copy = { name = node.name, depth = depth, currencies = {}, children = {} }
    local ids = node.currencies or {}
    for i = 1, #ids do
        local id = ids[i]
        if not placed[id] and keep(id) then
            placed[id] = true
            copy.currencies[#copy.currencies + 1] = id
        end
    end
    local kids = node.children or {}
    for i = 1, #kids do
        local kid = PrunedCopy(kids[i], depth + 1, placed, keep)
        if kid then copy.children[#copy.children + 1] = kid end
    end
    if #copy.currencies == 0 and #copy.children == 0 then return nil end
    return copy
end

local function MergeLevel(newNodes, savedNodes, depth, placed, keep)
    local byName = {}
    for i = 1, #newNodes do byName[newNodes[i].name] = newNodes[i] end
    for i = 1, #savedNodes do
        local saved = savedNodes[i]
        local node = byName[saved.name]
        if node then
            local ids = saved.currencies or {}
            for j = 1, #ids do
                local id = ids[j]
                if not placed[id] and keep(id) then
                    placed[id] = true
                    node.currencies[#node.currencies + 1] = id
                end
            end
            node.children = node.children or {}
            MergeLevel(node.children, saved.children or {}, depth + 1, placed, keep)
        else
            local copy = PrunedCopy(saved, depth, placed, keep)
            if copy then newNodes[#newNodes + 1] = copy end
        end
    end
end

--- Carry saved currencies into the tree of the current scan. An ID the scan listed stays where the
--- client puts it now; an ID it did not list keeps its saved category while `keep` accepts it.
---@param newTree table[] tree of the current scan (changed in place)
---@param savedTree table[]|nil currencyData.headers
---@param keep fun(currencyID: number): boolean
function Tree.MergeSaved(newTree, savedTree, keep)
    if type(savedTree) ~= "table" or #savedTree == 0 then return end
    MergeLevel(newTree, savedTree, 0, CollectPlaced(newTree, {}), keep)
end
