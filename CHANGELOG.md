## v3.14.1 (2026-12-14)

Performance and memory fixes for long play sessions, plus a Gold Manager fix.

### Updated

- Windows, notifications and tab headers reuse what they already built instead of building new ones each time, so memory use stays flat over long sessions.
- Less background work when you change talents, specs or spells.
- The Professions, Currency and PvE tabs and the recipe window redraw faster.
- Saved data is smaller: a spell list that only WoW Forever uses is no longer stored for every character.

### Fixed

- Gold Manager: characters in a group with their own gold target no longer move gold to the account-wide target first.
- Fixed a possible error in the Bank Mail tab.
