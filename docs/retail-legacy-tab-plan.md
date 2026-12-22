# Retail past-expansion tab: API research and plan

Research only, 2026-12-22. Target: Retail 12.1.7 (`120107`). No addon code was written.

- **Recommendation:** v1 tracks **Shadowlands Covenants per character**: active covenant, Renown, soulbind, Sanctum upgrades, what is missing.
- **Why:** nothing in the addon stores it, it differs per character, and the core of it has documented APIs and events.
- **Name:** the WoW Forever tab already owns "Legacy". The Retail tab needs its own internal key, `pastExpansions`.
- **Next:** v2 is Garrison / Order Hall missions and work orders. v3 is Heart of Azeroth and artifacts.
- **Not verified:** nothing was run in game. Section 6 lists the checks; v1 is designed to work whatever they show.

## 1. Sources and labels

| Label | Source |
|---|---|
| DOC | Blizzard generated API docs, `Blizzard_APIDocumentationGenerated`, [Gethe/wow-ui-source](https://github.com/Gethe/wow-ui-source) live, commit 1b7e7107, build 12.1.7 (71586) |
| UI | Blizzard's own interface code in the same commit: shows real use, not a documented contract |
| WIKI | [warcraft.wiki.gg](https://warcraft.wiki.gg/), page `API:<name>` |
| KETHO | [BlizzardInterfaceResources](https://github.com/Ketho/BlizzardInterfaceResources) live name list, 12.1.7 (71263): proves the name exists, nothing more |
| DS | [DataStore](https://github.com/Thaoky) addons: third-party evidence of what works in practice |
| UNVERIFIED | No source settles it. Section 6 has the `/dump` |

How to read the tables:

- `?` marks a value that can be nil. "May return nothing" means the call can return zero values (DOC `MayReturnNothing`).
- **Secrets:** none of the functions below is documented as returning secret values. Many refuse secret *arguments* from addon code. Keep the usual `issecretvalue` guard on every return.
- **Scope:** unless a row says otherwise, data is for the **logged-in character only**. Offline characters must render from SavedVariables.

## 2. What the repo has today

### The Forever Legacy tab

It shows Forever's account-wide Legacy System: points, reward tiers and challenges.

| Part | Where |
|---|---|
| Scan of faction 2802 and its achievement tree, stored in `db.global.legacy` | `Modules/LegacyService.lua` |
| View | `Modules/UI/LegacyUI.lua` |
| On for Forever, off elsewhere | `Modules/Capabilities.lua:167`, `:246` |
| Nav button not built without the capability | `Modules/UI/UI_MainShell.lua:1107` |
| Tab order and open guard | `Modules/UI.lua:107`, `:1551` |
| Message `WN_LEGACY_UPDATED` | `Modules/Constants.lua:152` |
| Slash command and texts | `Modules/CommandService.lua:697`, `Locales/enUS.lua:2537` |

It is off on Retail because the system it reads belongs to Forever, not because of a missing port.

**Name clash.** The key `legacy`, `db.global.legacy`, `LEGACY_*` and `WN_LEGACY_UPDATED` all mean the Forever system. Blizzard uses the name the same way (DOC `LegacyConsts`). Reusing them would mix account-wide Forever data with per-character Retail data.

**Reusable:** the layout patterns in `LegacyUI.lua` (header card, progress block, collapsible sections, delayed repaint). **Not reusable:** the service, which is tied to one faction and one achievement tree.

### Data already collected: do not collect twice

| Data | Owner |
|---|---|
| Every currency in the game's currency list, per character: Reservoir Anima, order resources, Timewarped Badges | `Modules/CurrencyCacheService.lua:1107` |
| Reputations, including Dragonflight and The War Within Renown | `Modules/ReputationCacheService.lua`, `Modules/ReputationScanner.lua` |
| Raid and dungeon lockouts, old raids included | `Modules/PvECacheService.lua:1185` |
| Mounts, pets, toys, achievements, transmog | Collections tab |

**Not collected anywhere:** covenants, soulbinds, Sanctum, garrison, order hall, azerite, artifacts, campaigns.

The saved data on this machine has Reservoir Anima (1813) on several characters, but none of the four per-covenant Renown currencies (1829 to 1832). The currency cache therefore cannot supply Renown.

## 3. API inventory

### 3.1 Shadowlands: covenant and Renown (v1)

| API or event | Returns / payload | Notes | Source |
|---|---|---|---|
| `C_Covenants.GetActiveCovenantID()` | `covenantID` | 0 = none. Also 0 for a moment during login and `/reload` | DOC, WIKI |
| `C_Covenants.GetCovenantIDs()` | `covenantID[]` | Static list | DOC |
| `C_Covenants.GetCovenantData(covenantID)` | `CovenantData?`: `ID`, `textureKit`, `name`, `soulbindIDs`, ... | Static, any covenant. Localized name | DOC |
| `C_CovenantSanctumUI.GetRenownLevel()` | `level` | Active covenant only. Blizzard's landing page reads it away from the Sanctum | DOC, UI |
| `C_CovenantSanctumUI.GetRenownLevels(covenantID)` | `{level, locked, isMilestone, isCapstone}[]` | Highest entry gives the maximum | DOC |
| `C_CovenantSanctumUI.GetRenownRewardsForLevel(covenantID, renownLevel)` | reward list: `itemID?`, `spellID?`, `mountID?`, `transmogID?`, `titleMaskID?`, `icon?`, `name?`, ... | "Next reward" line | DOC |
| `C_CovenantSanctumUI.HasMaximumRenown()` | `bool` | Active covenant | DOC |
| `C_CurrencyInfo.GetCurrencyInfo(type)` | `CurrencyInfo`: `quantity`, `maxQuantity`, `discovered`, `isAccountWide`, ... | IDs: Kyrian 1829, Venthyr 1830, Night Fae 1831, Necrolord 1832. May return nothing. Meaning for inactive covenants **UNVERIFIED** | DOC, WIKI |
| Event `COVENANT_CHOSEN` | `covenantID` | | DOC |
| Event `COVENANT_SANCTUM_RENOWN_LEVEL_CHANGED` | `newRenownLevel, oldRenownLevel` | | DOC |

`Enum.CovenantType`: None 0, Kyrian 1, Venthyr 2, NightFae 3, Necrolord 4.

Rules (WIKI): Renown runs 1 to 80. A character with 80 in any covenant can switch freely.

### 3.2 Shadowlands: soulbinds, conduits, Sanctum

| API or event | Returns / payload | Notes | Source |
|---|---|---|---|
| `C_Soulbinds.GetActiveSoulbindID()` | `soulbindID` | 0 = none | DOC |
| `C_Soulbinds.GetSoulbindData(soulbindID)` | `SoulbindData`: `ID`, `covenantID`, `name`, `unlocked`, `tree{editable, nodes}`, ... | Any soulbind ID | DOC |
| `C_Soulbinds.GetConduitCollection(conduitType)` | `{conduitID, conduitRank, conduitItemLevel, conduitType, covenantID?, conduitItemID, ...}[]` | DS reads it at the forge. Elsewhere **UNVERIFIED** | DOC, DS |
| `C_CovenantSanctumUI.GetFeatures()` | `{garrTalentTreeID, featureType, uiOrder}[]` | DS reads it at the Sanctum. Elsewhere **UNVERIFIED** | DOC, DS |
| `C_CovenantSanctumUI.CanAccessReservoir()` | `bool` | DS uses it as its "at the Sanctum" test | DOC, DS |
| `C_CovenantSanctumUI.GetAnimaInfo()` | `currencyID, maxDisplayableValue` | Amount itself is in the currency cache | DOC |
| `C_Garrison.GetTalentTreeInfo(treeID)` | tree with `talents[]`; each has `tier`, `talentAvailability`, `isBeingResearched`, `startTime`, `researchDuration`, ... | Upgrade tier = number of talents with `talentAvailability == UnavailableAlreadyHave` (7) | DOC, UI |
| Event `SOULBIND_ACTIVATED` | `soulbindID` | | DOC |
| Event `SOULBIND_NODE_LEARNED` | `nodeID` | | DOC |
| Event `GARRISON_TALENT_UPDATE` | `garrTypeID` | | DOC |
| Event `PLAYER_INTERACTION_MANAGER_FRAME_SHOW` | `type` | `Enum.PlayerInteractionType.CovenantSanctum` = 51 | DOC |

Feature types: Anima Diversion 1, Travel Portals 2, Adventures 3, Reservoir Upgrades 4, Sanctum Unique 5, Cyphers 8.

### 3.3 Shadowlands: the rest

| System | API | Limit | Source |
|---|---|---|---|
| Campaign | `C_CampaignInfo.GetAvailableCampaigns()` gives `campaignIDs[]`; `C_CampaignInfo.GetChapterIDs(campaignID)` gives `number[]?`; `C_CampaignInfo.GetState(campaignID)` gives Invalid 0, Complete 1, InProgress 2, Stalled 3 | Campaign IDs unsourced. Whether finished campaigns are listed is **UNVERIFIED** | DOC |
| Callings | `C_CovenantCallings.AreCallingsUnlocked()` gives `bool`; `C_CovenantCallings.RequestCallings()`; event `COVENANT_CALLINGS_UPDATED(callings)` | Asynchronous | DOC |
| Runecarver powers | `C_LegendaryCrafting.GetRuneforgePowers(baseItem?, filter?)` gives two ID lists; `C_LegendaryCrafting.GetRuneforgePowerInfo(runeforgePowerID)` gives `state`, `name`, ... | Account or character scope **UNVERIFIED** | DOC |
| Torghast | `IsInJailersTower()` gives `bool`; `GetJailersTowerLevel()` gives `number` | Works inside the tower only. **No wing-progress API found** | DOC, UI |
| Zereth Mortis Cypher | `C_Garrison.GetCurrentCypherEquipmentLevel()`, `C_Garrison.GetMaxCypherEquipmentLevel()` give `number` | Away from the console **UNVERIFIED** | DOC, DS |

### 3.4 Garrison, Order Hall, mission tables (v2)

One API serves Draenor garrisons, Legion order halls, the Battle for Azeroth table and Shadowlands Adventures. `Enum.GarrisonType`: 2, 3, 9, 111. `Enum.GarrisonFollowerType`: 1 (ships 2), 4, 22, 123.

| API or event | Returns / payload | Source |
|---|---|---|
| `C_Garrison.GetGarrisonInfo(garrisonType)` | `garrisonLevel?, mapTexture?, townHallX?, townHallY?` | WIKI |
| `C_Garrison.GetInProgressMissions(garrFollowerTypeID)` | `MissionInfo[]`: `missionID`, `name`, `missionEndTime`, `durationSeconds`, `completed`, ... | WIKI, UI |
| `C_Garrison.GetFollowers(followerType?)` | `{followerID, name, level, iLevel, quality, isCollected, ...}[]` | WIKI |
| `C_Garrison.GetLandingPageShipmentInfo(buildingID)` | `name, texture, shipmentCapacity, shipmentsReady, shipmentsTotal, creationTime, duration, timeleftString, itemName, itemIcon, itemQuality, itemID` | WIKI |
| `C_Garrison.GetTalentTreeIDsByClassID(garrType, classID)` | `treeIDs[]`, may return nothing | DOC |
| `C_Garrison.HasGarrison(garrType)` | used as a boolean; no documented signature | UI, KETHO |
| `C_Garrison.GetBuildings(garrType)` | list with `buildingID`, `plotID`; no documented signature | UI, KETHO |
| `C_Garrison.GetFollowerShipments(garrType)` | container IDs; no documented signature | UI, KETHO |
| `C_Garrison.RequestLandingPageShipmentInfo()` | answers with event `GARRISON_LANDINGPAGE_SHIPMENTS` | UI, KETHO |
| Event `GARRISON_MISSION_STARTED` | `garrFollowerTypeID, missionID` | DOC |
| Event `GARRISON_MISSION_FINISHED` | `followerTypeID, missionID` | DOC |
| Event `GARRISON_BUILDING_UPDATE` | `garrisonBuildingID, garrPlotInstanceID?` | DOC |

The landing page opens anywhere, so the current garrison is readable remotely. Reading *all* garrison types from anywhere is **UNVERIFIED**; DS does scan every follower type three seconds after login.

### 3.5 Battle for Azeroth and Legion (v3)

| System | API | Limit | Source |
|---|---|---|---|
| Heart of Azeroth | `C_AzeriteItem.FindActiveAzeriteItem()` gives an item location, may return nothing; `C_AzeriteItem.GetPowerLevel(azeriteItemLocation)` gives `powerLevel`; event `AZERITE_ITEM_POWER_LEVEL_CHANGED` | When the Heart is in the bank: **UNVERIFIED** | DOC |
| Essences | `C_AzeriteEssence.GetEssences()` gives `{ID, name, rank, unlocked, valid, icon}[]`, may return nothing; event `AZERITE_ESSENCE_CHANGED(essenceID, newRank)` | Heart powers only work in Battle for Azeroth content (WIKI) | DOC |
| War Campaign | `C_CampaignInfo`, field `isWarCampaign` | As in 3.3 | DOC |
| Warfronts | `C_ContributionCollector.GetState(contributionID)` gives `contributionState, contributionPercentageComplete, timeOfNextStateChange?, startTime` | World state, not character progress. IDs unsourced | DOC |
| Artifact weapon | `C_ArtifactUI.GetEquippedArtifactInfo()` gives `itemID, altItemID?, name, icon, xp, pointsSpent, quality, ...`, may return nothing | Equipped weapon only | DOC |
| Artifact looks | `C_ArtifactUI.GetAppearanceInfo(appearanceSetIndex, appearanceIndex)` gives `artifactAppearanceID, appearanceName, displayIndex, unlocked, ...` | Viewed artifact only. By ID without the window: **UNVERIFIED** | DOC, UI |
| Mage Tower | No dedicated API found | Achievements and transmog, already in Collections | - |

### 3.6 Dragonflight, The War Within and general

| System | API | Decision | Source |
|---|---|---|---|
| Renown | `C_MajorFactions.GetMajorFactionIDs(expansionID?)`, `C_MajorFactions.GetMajorFactionData(majorFactionID)` | Already in Reputations | DOC |
| Skyriding | `C_MountJournal.IsDragonridingUnlocked()` gives `bool` | Account-wide, nothing left to track | DOC, WIKI |
| Old raid lockouts | `GetSavedInstanceInfo(index)` | Already stored | WIKI |
| Old world bosses | `GetSavedWorldBossInfo(index)` gives `name, worldBossID, reset` | Small gap; belongs in the PvE tab | WIKI |
| Timewalking | Badge currency 1166 | Already in Currency | WIKI |
| Chromie Time (added) | `C_PlayerInfo.IsPlayerInChromieTime()` gives `bool`; `UnitChromieTimeID(unit)` gives `ID` | Leveling state, low value | DOC |
| Archaeology (added) | `GetNumArchaeologyRaces()` gives `numRaces`; `GetArchaeologyRaceInfo(raceIndex)` gives `raceName, raceTexture, raceItemID, numFragmentsCollected, numFragmentsRequired, maxFragments` | Per character. Candidate after v3 | WIKI, UI |

## 4. What is worth building

This ranking is a judgment, not usage data.

| Rank | Feature | Player question it answers | API risk | Release |
|---|---|---|---|---|
| 1 | Covenants | Which alt is in which covenant, at what Renown, and what is missing? | Low | **v1** |
| 2 | Missions and work orders | Which alt has something ready to collect? | Medium: key calls are undocumented | v2 |
| 3 | Heart, Essences, artifacts | Which alt has the finished item? | Medium: item must be reachable | v3 |
| 4 | Covenant campaign chapters | Which campaign did this alt finish? | High: IDs unsourced | After check 5 |
| - | Torghast wings, Warfronts, Mage Tower, Dragonflight and TWW Renown | - | No API, not character data, or already covered | Skip |

### v1 scope

In:

- One row per tracked character: covenant, Renown out of maximum, active soulbind.
- Expanded row: Renown for all four covenants as far as known, unlocked soulbinds, five Sanctum upgrade tiers, Reservoir Anima.
- A "missing" line: Renown below maximum, locked soulbinds, Sanctum upgrades not finished.
- Summary at the top: characters per covenant, and which covenants no character has at maximum Renown.

Out: conduits, callings, campaign, Runecarver powers, everything in v2 and v3.

## 5. Implementation plan

### Names

| Item | Value |
|---|---|
| Tab key and capability | `pastExpansions` (on for Retail, off for Forever) |
| Visible label | "Past Expansions"; the label alone can become "Legacy" on Retail, since the Forever tab is never built there |
| Character row field | `pastExpansions` |
| Message | Existing `CHARACTER_UPDATED` with `dataType = "pastExpansions"`; no new `WN_*` name |

### Stored data

```lua
db.global.characters[key].pastExpansions = {
    covenant = {
        active     = 3,                     -- 0 = confirmed none; nil = never read
        renown     = { [3] = 80, [1] = 42 },-- by covenantID; a missing key means unknown, not 0
        renownMax  = { [3] = 80, [1] = 80 },-- by covenantID, from GetRenownLevels
        soulbind   = 1,                     -- active soulbindID; 0 = confirmed none; nil = never read
        soulbinds  = { [1] = true, [2] = false }, -- by soulbindID: true unlocked, false locked, missing = unknown
        sanctum    = { [3] = { [1] = { tier = 3, max = 3 } } }, -- [covenantID][featureType]; max = number of talents in the tree
        readAt     = 0,                     -- time() of the last good core read
        sanctumAt  = { [3] = 0 },           -- time() of the last Sanctum read per covenant
    },
}
```

Names are not stored. The view model gets a name resolver (`GetCovenantData`, `GetSoulbindData`: static data, any character) and shows the ID if a name is not available. Everything else on screen, maximums included, comes from the stored row. Anima is read from the existing currency cache.

### Read rules

1. **A 0 never overwrites a known covenant or soulbind.** With nothing stored, 0 is saved only after the login retries end. A soulbind of another covenant is the one exception: after a confirmed switch it is cleared to unknown.
2. **Active Renown** comes from `GetRenownLevel()`. Other covenants keep the last value seen on this character, so the table fills as the character switches.
3. **Race on switching:** read the covenant ID before and after the Renown, soulbind and Sanctum reads, and store only if both match. Store a soulbind only if its `covenantID` is the active covenant. After `COVENANT_CHOSEN`, wait for the Renown event or a delayed rescan.
4. **Sanctum tiers** are read only at the Sanctum until check 3 proves that remote reads are right. Before that, the row says "Visit your Sanctum to record upgrades".
5. A failed, empty or secret read keeps the old value and its old timestamp.
6. Currencies 1829 to 1832 are added as a source only if checks 1 and 2 pass.
7. Untracked characters keep no data, as in `BagLayoutService`. The tab uses the same tracked-character banner as the other per-character tabs.
8. "Missing" lists only confirmed gaps. Unknown values never count as missing.

### Files

| File | Change |
|---|---|
| `Modules/PastExpansionsService.lua` (new, Retail only) | Reads, stores, merges; own event table; coalesced scan. Model: `Modules/BagLayoutService.lua` |
| `Modules/PastExpansionsViewModel.lua` (new, Retail only) | Rows, summary and "missing" list from stored data; no game frames |
| `Modules/UI/PastExpansionsUI.lua` (new, Retail only) | Draws through SharedWidgets and Factory; listens and repaints while visible |
| `Modules/Capabilities.lua` | New feature key |
| `Modules/UI.lua`, `Modules/UI/UI_MainShell.lua`, `Modules/UI/UI_TabHost.lua` | Tab order, label, capability guard, draw branch |
| `Modules/UI/SharedWidgets_Theme.lua:1557`, `Modules/VaultButton_Core.lua:689` | Second tab list; launcher capability map |
| `Modules/UI/SharedWidgets_TitleCard.lua:31` | Nav and header icon |
| `Modules/VaultButton.lua:765` | Add the `dataType` to the ignore list, so a scan does not refresh the launcher |
| `Core.lua:186`, `Modules/ModuleManager.lua:232`, `Modules/UI.lua:1814`, `Modules/UI/SettingsUI_Modules.lua` | Module toggle, on by default, like the other data tabs |
| `Modules/UI/SharedWidgets_EmptyState.lua`, `Modules/UI/InformationDialog.lua` | Empty state and help entry |
| `Modules/InitializationService.lua:509` | Start the service |
| `Modules/MigrationService.lua:1418` | Merge the field when duplicate character rows are joined |
| `Modules/DataService.lua:670` | Add to `ROSTER_NEUTRAL_UPDATES`, so a scan does not rebuild the roster |
| `Modules/UI/UI_RefreshRouter.lua:534` | Ignore this `dataType` on the other tabs |
| `WarbandNexus.toc`, `scripts/build_flavor_tocs.py:46` | Load order; add the new files to `RETAIL_ONLY`; regenerate the Forever TOCs |
| `Locales/*.lua` | New `PASTEXP_*` keys in every locale |

No migration version is needed: the field is new and optional. A full character save leaves it alone, because it is not in `FULL_SAVE_OWNED_KEYS` (`Modules/DataService.lua:1138`).

Files over 800 lines get wiring lines only, at most 40 each.

### Layout

```
Past Expansions
[ Kyrian 3 | Venthyr 1 | Night Fae 5 | Necrolord 0 | No covenant 4 ]   Missing at max: Necrolord

v Shadowlands
  Character      Covenant     Renown    Soulbind    Missing
  > Alt A        Night Fae    80 / 80   Niya        Sanctum 3 of 5 maxed
  v Alt B        Kyrian       42 / 80   Pelagos     Renown, soulbinds
      Renown     Kyrian 42 | Venthyr ? | Night Fae ? | Necrolord ?
      Sanctum    Visit your Sanctum to record upgrades
      Anima      18,738
```

Expansion sections are collapsible, so v2 and v3 add sections instead of tabs. `?` means never seen on this character and must not look like 0.

### Order of work

1. Run the checks in section 6 and record the results here.
2. Service with tests, then the view model with tests.
3. View, tab wiring, locales, TOC.
4. All gates, then the in-game pass below.

### Tests

New `.github/scripts/test_past_expansions.lua`, in the style of `test_bag_layout.lua`:

- Covenant 0 at login keeps the stored covenant; late 0 on an empty row is saved as "none".
- Missing API, error, empty and secret returns change nothing.
- Switching keeps the old covenant's Renown and never writes the old level to the new covenant.
- Sanctum data is not written away from the Sanctum.
- An offline character shows all values with every API stubbed out; only names fall back to IDs.
- A locked soulbind counts as missing; an unread one does not. A login 0 keeps the stored soulbind.
- Turning the module off stops scans and hides the tab.
- Row merge keeps the newer read; untracking removes the field.
- A repeated identical scan sends no message.
- Unknown Renown is shown as unknown, not as 0 or "missing".

Also extend the API lint tests (`test_api_call_shapes.lua`, `test_api_return_positions.lua`, `test_api_struct_fields.lua`), and run every gate, the full Lua test suite and `build_flavor_tocs.py --check`.

In game: fresh login, `/reload`, one covenant switch, one Sanctum visit, one offline alt, light and dark theme. On Forever, confirm that the tab is absent and the Legacy tab is unchanged.

## 6. In-game checks

Run on a character that has a covenant. Checks 1 to 3 matter for v1; none blocks it.

| # | Question | Command | If yes |
|---|---|---|---|
| 1 | Does the active covenant's currency equal its Renown? | `/dump C_CurrencyInfo.GetCurrencyInfo(1829).quantity, C_CovenantSanctumUI.GetRenownLevel()` (1829 Kyrian, 1830 Venthyr, 1831 Night Fae, 1832 Necrolord) | Currency is a valid source; note any offset |
| 2 | Do inactive covenants keep a value? | Same command with the other three IDs, on a character that has switched | All four Renown values at once, no waiting for a switch |
| 3 | Are Sanctum upgrades readable elsewhere? | In a capital city: `/dump C_CovenantSanctumUI.CanAccessReservoir(), C_CovenantSanctumUI.GetFeatures()` then `/dump C_Garrison.GetTalentTreeInfo(<garrTalentTreeID>)`; compare with the Sanctum | Drop the "visit your Sanctum" step |
| 4 | Are conduits readable away from the forge? | `/dump C_Soulbinds.GetConduitCollectionCount()` | Conduits can join a later release |
| 5 | Are finished campaigns listed? | `/dump C_CampaignInfo.GetAvailableCampaigns()` | Campaign chapters become possible |
| 6 | Are all garrisons readable from anywhere? (v2) | `/dump C_Garrison.HasGarrison(2), C_Garrison.GetGarrisonInfo(2)` and `/dump C_Garrison.GetInProgressMissions(1)`; repeat with types 3, 9, 111 and followers 4, 22, 123 | v2 needs no visit |
| 7 | Is the Heart readable in the bank? (v3) | `/dump C_AzeriteItem.HasActiveAzeriteItem()` with the Heart banked | v3 needs no visit |
| 8 | Are artifact looks readable without the window? (v3) | `/dump C_ArtifactUI.GetAppearanceInfoByID(<artifactAppearanceID>)`; the ID is return 8 of `C_ArtifactUI.GetEquippedArtifactInfo()` | Artifact looks can be scanned |
| 9 | Cypher level away from the console? | `/dump C_Garrison.GetCurrentCypherEquipmentLevel()` | Cypher line can be added |
| 10 | Are Runecarver powers shared by the account? | `/dump #C_LegendaryCrafting.GetRuneforgePowers()` (counts the first list only) on two characters of the same class | Store once per account |

## 7. Decision needed

Approve v1 as **Covenants only**, in a separate Retail tab? The alternative adds missions and work orders to v1, which makes the first release larger and dependent on check 6.
