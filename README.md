# BetterRations

Self-updating macros for your best food, drink, bandage, XP food and buff food,
for World of Warcraft Forever, which runs the Retail addon API.

## Install

Put this folder in `_forever_/Interface/AddOns/BetterRations` and restart
the game. A `/reload` does not pick up changes to the `.toc` file.

## What it does

The addon creates five account-wide macros and keeps them up to date. Drag
them from the macro window (`/macro`) to your action bars. If you already have
a macro of your own with one of these names, or edit one of these, the addon
leaves it alone and tells you so. Rename or delete it to get the addon's macro.
Only a macro that reads exactly like one of the addon's, such as `#showtooltip`
with `/use item:117`, is taken for its own and updated.

| Macro        | Uses                                                   |
| ------------ | ------------------------------------------------------ |
| `BR Eat`     | The food that restores the most health                 |
| `BR Drink`   | The drink that restores the most mana                  |
| `BR Bandage` | The strongest bandage your First Aid allows            |
| `BR XP Food` | The strongest food or drink with the Well Fed XP Boost |
| `BR Buff Food` | The buff food or drink with the biggest bonus to your chosen Well Fed stat |

- Only items you can use count. The addon skips each item whose tooltip shows
  a requirement you do not meet, such as food above your level or a bandage
  above your First Aid skill.
- Conjured food and water win over anything that restores the same or less.
  Food that restores mana as well counts for both macros. Remaining ties go
  to the smallest stack, so your bags clear out.
- In combat, `BR Eat` uses your best healthstone instead of food. With
  potions turned on, `BR Drink` uses your best mana potion, and `BR Eat`
  steps through healthstone and healing potion: the first press in a fight
  uses the stone, the next three a potion each time it is off cooldown. After
  that the macro does nothing until the fight ends, which starts the order
  over. Without a healthstone, or with one still on cooldown when the
  fight starts, it uses the potion straight away.
  Healthstones and potions are only used in combat, also when you have no
  food or drink left. Discolored healing potions count for what is left after
  the damage they do, so a normal potion of the same level wins.
- Buff food and drink (Well Fed) are left out of `BR Eat` and `BR Drink`.
  Use `/br buff` to include them.
- Zone food, such as Sweetpaw Jam (Mount Hyjal) or Westfall Stew, has a buff
  that only works in its own zone. In that zone it counts as buff food, and
  `BR XP Food` picks it first, as does `BR Buff Food` with `any`. Elsewhere every macro saves it and only uses it
  when nothing else is left.
- `BR XP Food` only uses food and drink that also give the Forever Well Fed
  XP Boost (5% more experience from kills). The XP bonus is the same on all
  of them, so it picks the one that restores the most health and mana.
- `BR Buff Food` only uses food and drink that make you Well Fed. Choose the
  stat in the settings or with `/br buffstat`. With a stat chosen, the macro
  picks the biggest bonus to that stat. With `any`, the macro picks the buff
  food that restores the most.
- Macros cannot change in combat, so they update when combat ends. They also
  wait while the macro window is open, as an update would wipe text you have
  not saved there.
- With nothing to use, the macro stays on your bar and says so when clicked.

## Commands

- `/br` - show the chosen items
- `/br options` - open the settings (also under Options > AddOns)
- `/br buff` - toggle buff food and drink
- `/br buffstat <stat>` - set the Well Fed stat for `BR Buff Food`: any,
  stamina, spirit, strength, agility, intellect, attack, spell, healing
- `/br healthstone` - toggle the healthstone in combat
- `/br potions` - toggle potions in combat
- `/br perf` - scan count, timing and memory

The settings turn buff food and drink, the in-combat healthstone and potions on or off.
Potions are off by default.

## Limits

Items are recognised from a table built from the game's own data, so the
addon works in every client language. Items missing from the table are read
from their English tooltip, which only works on English clients. Battleground
rations and potions, and food that restores a percentage of your health, are
not in the table.

To rebuild the table after a game patch or hotfix, log in to the game once and
run `bun tools/gen-data.js` from the installed addon folder. The script reads
hotfixed amounts from the game's cache, and stops when there is none for the
latest build; `--no-hotfixes` builds the table without them. The first line of `Data.lua` names the
game build and says whether hotfixes are included.
