// Generates Data.lua: what each consumable restores, from the game's own
// data tables (wago.tools), so the addon needs no tooltip text and works in
// every client language.
//
//   bun tools/gen-data.js            (product defaults to wowf, the live Forever client)
//   bun tools/gen-data.js <product>
//   bun tools/gen-data.js --no-hotfixes
//
// Blizzard also changes amounts between builds with hotfixes, which wago.tools
// leaves out of its tables. They come from the cache of the game this folder is
// installed in, so log in to the game before running this. Without them this
// stops, unless --no-hotfixes says the amounts of the build itself will do.

import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";

const args = process.argv.slice(2);
const NO_HOTFIXES = args.includes("--no-hotfixes");
const PRODUCT = args.find(a => !a.startsWith("--")) ?? "wowf";

function parseCSV(text) {
    const rows = [];
    let row = [], field = "", quoted = false;
    for (let i = 0; i < text.length; i++) {
        const c = text[i];
        if (quoted) {
            if (c === '"') {
                if (text[i + 1] === '"') { field += '"'; i++; } else quoted = false;
            } else field += c;
        } else if (c === '"') quoted = true;
        else if (c === ",") { row.push(field); field = ""; }
        else if (c === "\n") { row.push(field); rows.push(row); row = []; field = ""; }
        else if (c !== "\r") field += c;
    }
    if (field || row.length) { row.push(field); rows.push(row); }
    const head = rows.shift();
    return rows.map(r => Object.fromEntries(head.map((k, i) => [k, r[i]])));
}

async function download(path) {
    const res = await fetch(`https://wago.tools/${path}`);
    if (!res.ok) throw new Error(`${path}: HTTP ${res.status}`);
    return res;
}

// The product's newest build; every table comes from this one.
const BUILD = (await (await download("api/builds")).json())[PRODUCT]?.[0]?.version;
if (!BUILD) throw new Error(`wago.tools has no builds for product ${PRODUCT}`);

// columns: the ones used below. A renamed one would otherwise end up as wrong amounts.
async function table(name, columns) {
    const rows = parseCSV(await (await download(`db2/${name}/csv?build=${BUILD}`)).text());
    if (!rows.length) throw new Error(`${name}: no rows`);
    const missing = columns.filter(c => !(c in rows[0]));
    if (missing.length) throw new Error(`${name}: no column ${missing.join(", ")}`);
    return rows;
}

// The client's hotfix cache, or undefined when there is none for this build.
function hotfixCache() {
    for (let dir = import.meta.dir; dir !== dirname(dir); dir = dirname(dir)) {
        const path = join(dir, "Cache/ADB/enUS/DBCache.bin");
        if (!existsSync(path)) continue;
        const cache = readFileSync(path);
        const build = cache.readUInt32LE(8);
        if (BUILD.endsWith(`.${build}`)) return cache;
        console.warn(`${path} is for build ${build}`);
        return undefined;
    }
}

// SpellEffect columns used below -> where a hotfix record has them
const SPELL_EFFECT = {
    hash: 0xf04238a5, size: 136,
    ints: { EffectAura: 0, Effect: 8, EffectAuraPeriod: 20, EffectTriggerSpell: 56, EffectMiscValue_0: 96, SpellID: 132 },
    floats: { Variance: 72, EffectBasePointsF: 84 },
};
const HOTFIX = { valid: 1, deleted: 2 };

// The SpellEffect rows with the hotfixes in cache applied. After a file header
// of 44 bytes, each entry has a header of 32 bytes and then the whole new record.
function applyHotfixes(rows, cache) {
    const latest = new Map(); // record ID -> its entry with the highest push ID
    for (let at = 44; at < cache.length;) {
        if (cache.toString("latin1", at, at + 4) !== "XFTH") throw new Error(`hotfix cache: no entry at ${at}`);
        const push = cache.readInt32LE(at + 8), id = cache.readUInt32LE(at + 20), size = cache.readUInt32LE(at + 24);
        if (cache.readUInt32LE(at + 16) === SPELL_EFFECT.hash && !(latest.get(id)?.push > push)) {
            latest.set(id, { push, status: cache[at + 28], record: cache.subarray(at + 32, at + 32 + size) });
        }
        at += 32 + size;
    }
    if (!latest.size) throw new Error("hotfix cache: no SpellEffect entries");
    const byID = new Map(rows.map(r => [r.ID, r]));
    for (const [number, { status, record }] of latest) {
        const id = String(number);
        if (status === HOTFIX.deleted) byID.delete(id);
        if (status !== HOTFIX.valid) continue;
        const row = { ID: id };
        if (record.length !== SPELL_EFFECT.size) throw new Error(`hotfix cache: SpellEffect ${id} has ${record.length} bytes`);
        for (const [column, at] of Object.entries(SPELL_EFFECT.ints)) row[column] = String(record.readInt32LE(at));
        for (const [column, at] of Object.entries(SPELL_EFFECT.floats)) row[column] = String(record.readFloatLE(at));
        const old = byID.get(id);
        if (old && old.SpellID !== row.SpellID) throw new Error(`hotfix cache: SpellEffect ${id} has another layout`);
        byID.set(id, row);
    }
    return [...byID.values()];
}

function group(rows, key) {
    const m = new Map();
    for (const r of rows) {
        if (!m.has(r[key])) m.set(r[key], []);
        m.get(r[key]).push(r);
    }
    return m;
}

const [items, sparse, itemEffects, links, buildEffects, misc, durations, spellTexts, requirements] = await Promise.all([
    table("Item", ["ID", "ClassID", "SubclassID"]),
    table("ItemSparse", ["ID", "Display_lang", "Flags_0"]),
    table("ItemEffect", ["ID", "SpellID", "TriggerType"]),
    table("ItemXItemEffect", ["ItemID", "ItemEffectID"]),
    table("SpellEffect", ["ID", "SpellID", "Effect", "EffectAura", "EffectBasePointsF", "EffectMiscValue_0",
        "EffectTriggerSpell", "EffectAuraPeriod", "Variance"]),
    table("SpellMisc", ["SpellID", "DurationIndex"]),
    table("SpellDuration", ["ID", "Duration"]),
    table("Spell", ["ID", "Description_lang", "AuraDescription_lang"]),
    table("SpellCastingRequirements", ["SpellID", "RequiredAreasID"]),
]);

const hotfixes = NO_HOTFIXES ? undefined : hotfixCache();
if (!hotfixes && !NO_HOTFIXES) {
    throw new Error(`no hotfix cache for ${BUILD}: log in to the game first, or pass --no-hotfixes for outdated amounts`);
}
const effects = hotfixes ? applyHotfixes(buildEffects, hotfixes) : buildEffects;
const SOURCE = `${PRODUCT} ${BUILD} ${hotfixes ? "with" : "without"} hotfixes`;

const CONSUMABLE = "0";
const SUB = { potion: "1", food: "5", bandage: "7", other: "8" };
const EFFECT = { dummy: "3", applyAura: "6", heal: "10", energize: "30", triggerSpell: "64" };
const AURA = {
    periodicHeal: "8", spellDamage: "13", periodicTrigger: "23", stat: "29", regen: "84", powerRegen: "85",
    attackPower: "99", healing: "135", wellFed: "227",
};
const STATS = ["strength", "agility", "stamina", "intellect", "spirit"]; // by the stat aura's misc value
// Forever's zone food: the Well Fed aura only works in one zone. The server
// enforces that; the data names the zone in the aura text alone.
// Well Fed spell ID -> uiMapID
const ZONE_WELL_FED = new Map([
    ["1248688", 1436], // Westfall
    ["1294007", 2482], // Mount Hyjal
]);
const ITEM_FLAG_CONJURED = 0x2;
// Forever's "Well Fed XP Boost" (+5% kill XP) is applied by the server; no
// spell effect points at it. The food's use spell quotes its description.
const XP_BOOST_DESC = /\$@spelldesc1243969\b/;
const xpSpells = new Set(spellTexts.filter(r => XP_BOOST_DESC.test(r.Description_lang ?? "")).map(r => r.ID));
const spellTextByID = new Map(spellTexts.map(r => [r.ID, r]));
// A spell's description, with the descriptions it quotes filled in.
const description = (spellID, depth = 0) => (spellTextByID.get(spellID)?.Description_lang ?? "")
    .replace(/\$@spelldesc(\d+)/g, (_, id) => depth < 3 ? description(id, depth + 1) : "");
const areaBound = new Set(requirements.filter(r => r.RequiredAreasID !== "0").map(r => r.SpellID));

const sparseByID = new Map(sparse.map(r => [r.ID, r]));
const effectByID = new Map(itemEffects.map(r => [r.ID, r]));
const effectsBySpell = group(effects, "SpellID");
const miscBySpell = new Map(misc.map(r => [r.SpellID, r]));
const durationByID = new Map(durations.map(r => [r.ID, r]));
const spellsByItem = new Map();
for (const l of links) {
    const e = effectByID.get(l.ItemEffectID);
    if (!e || e.TriggerType !== "0") continue; // 0 = on use
    if (!spellsByItem.has(l.ItemID)) spellsByItem.set(l.ItemID, []);
    spellsByItem.get(l.ItemID).push(e.SpellID);
}

const duration = spellID => Number(durationByID.get(miscBySpell.get(spellID)?.DurationIndex)?.Duration ?? 0);

// Food and drink regen auras have no tick period in the data; the client's
// tooltip total ($o1) matches base * duration / 5200, rounded down.
const regenTotal = (base, ms) => Math.floor(base * ms / 5200);
// Instant heals roll base +- variance/2; rank by the low end, like the tooltip.
// Variance is a float32 (0.2 reads 0.20000000298), which can land just below a whole number.
const lowEnd = (base, variance) => Math.floor(base * (1 - variance / 2) + 1e-4);
// Discolored potions take part of the heal back as damage over time. The data
// has the percentage in a dummy effect, and only the text says what it is.
function keptShare(spellID) {
    if (!/suffer \$s2% of that amount/.test(description(spellID))) return 1;
    const lost = effectsBySpell.get(spellID).find(e => e.Effect === EFFECT.dummy);
    return 1 - Number(lost.EffectBasePointsF) / 100;
}

// The stat an effect of a Well Fed buff raises, as a BUFF_STATS key in
// BetterRations.lua; undefined for the rest, such as armor or fishing skill.
function buffStat(e) {
    switch (e.EffectAura) {
        case AURA.stat: return STATS[e.EffectMiscValue_0];
        case AURA.attackPower: return "attack";
        case AURA.spellDamage: return "spell";
        case AURA.healing: return "healing";
    }
}

// amount: what the food itself sets for the buff; without it the buff has its own amounts.
function addWellFed(info, buffSpellID, amount) {
    info.wellFed = true;
    for (const e of effectsBySpell.get(buffSpellID) ?? []) {
        const stat = buffStat(e);
        if (stat) info.buffs[stat] = amount ?? Number(e.EffectBasePointsF);
    }
}

function scan(spellID, info, depth = 0) {
    for (const e of effectsBySpell.get(spellID) ?? []) {
        const base = Number(e.EffectBasePointsF);
        if (e.Effect === EFFECT.triggerSpell && depth < 2) {
            // Buff food: the triggered spell is the plain food, the aura below is Well Fed.
            scan(e.EffectTriggerSpell, info, depth + 1);
        } else if (e.Effect === EFFECT.applyAura) {
            if (e.EffectAura === AURA.regen) info.health += regenTotal(base, duration(spellID));
            else if (e.EffectAura === AURA.powerRegen && e.EffectMiscValue_0 === "0") info.mana += regenTotal(base, duration(spellID));
            else if (e.EffectAura === AURA.periodicHeal && Number(e.EffectAuraPeriod) > 0) {
                info.periodic += base * Math.floor(duration(spellID) / Number(e.EffectAuraPeriod));
            } else if (e.EffectAura === AURA.wellFed) addWellFed(info, e.EffectTriggerSpell, base);
            else if (e.EffectAura === AURA.periodicTrigger) {
                const map = ZONE_WELL_FED.get(e.EffectTriggerSpell);
                if (map) info.wellFedMap = map;
                else if (/while in /i.test(spellTextByID.get(e.EffectTriggerSpell)?.AuraDescription_lang ?? "")) {
                    throw new Error(`spell ${e.EffectTriggerSpell} looks zone-bound: add it to ZONE_WELL_FED`);
                } else if (/well fed/i.test(description(spellID))) addWellFed(info, e.EffectTriggerSpell);
            }
        } else if (e.Effect === EFFECT.heal) {
            info.heal = Math.max(info.heal, lowEnd(base * keptShare(spellID), Number(e.Variance)));
        } else if (e.Effect === EFFECT.energize && e.EffectMiscValue_0 === "0") {
            info.energize = Math.max(info.energize, lowEnd(base, Number(e.Variance)));
        }
    }
}

const out = [];
for (const item of items) {
    // Raw fish and the like are Trade Goods, yet eating them is food all the same.
    const consumable = item.ClassID === CONSUMABLE;
    const spells = spellsByItem.get(item.ID);
    const s = sparseByID.get(item.ID);
    if (!spells || !s) continue;
    const info = { health: 0, mana: 0, periodic: 0, heal: 0, energize: 0, wellFed: false, wellFedMap: 0, buffs: {} };
    for (const sp of spells) scan(sp, info);
    // Some food, bandages and potions are filed under Other. Battleground rations
    // and potions are too, but those only work in their battleground, which the
    // table cannot express.
    const other = item.SubclassID === SUB.other && !spells.some(sp => areaBound.has(sp));
    const otherText = other ? spells.map(sp => description(sp)).join("\n") : "";
    const row = [0, 0, 0, 0, 0, 0];
    const name = s.Display_lang ?? "";
    if (name.startsWith("Deprecated")) continue; // removed from the game, no one carries them
    if (!consumable || item.SubclassID === SUB.food || /seated/.test(otherText)) {
        row[0] = info.health;
        row[1] = info.mana;
    } else if (item.SubclassID === SUB.bandage || /^Heals \$o1 damage over/.test(otherText)) {
        row[2] = info.periodic;
    } else if (/Healthstone/.test(name)) { // English names are fine here: this runs offline
        row[3] = info.heal;
    } else if (item.SubclassID === SUB.potion || (other && /Potion$/.test(name))) {
        row[4] = info.heal;
        row[5] = info.energize;
    }
    if (![...row, ...Object.values(info.buffs)].every(Number.isFinite)) {
        throw new Error(`item ${item.ID} (${name}): bad amount in ${JSON.stringify({ row, buffs: info.buffs })}`);
    }
    if (row.every(v => v === 0)) continue;
    const conjured = (Number(s.Flags_0) & ITEM_FLAG_CONJURED) !== 0;
    const xp = spells.some(sp => xpSpells.has(sp));
    out.push({ id: Number(item.ID), name, fields: [...row, info.wellFed, conjured, xp, info.wellFedMap], buffs: info.buffs });
}
out.sort((a, b) => a.id - b.id);

const lines = out.map(({ id, name, fields, buffs }) => {
    const stats = Object.entries(buffs).map(([stat, amount]) => `${stat} = ${amount}`);
    if (stats.length) fields.push(`{ ${stats.join(", ")} }`);
    return `    [${id}] = { ${fields.join(", ")} }, -- ${name}`;
});
const lua = `-- Generated by tools/gen-data.js from ${SOURCE}; do not edit by hand.
-- itemID = { health, mana, bandage, healthstone, healthPotion, manaPotion, wellFed, conjured, xp, wellFedMap, buffs }
-- wellFedMap: the uiMapID where the Well Fed buff works, 0 when it is not zone-bound
-- buffs: Well Fed stat -> amount, left out when it raises none of the BUFF_STATS in BetterRations.lua
local _, ns = ...
ns.DATA = {
${lines.join("\n")}
}
`;
await Bun.write(new URL("../Data.lua", import.meta.url), lua);
console.log(`wrote ${out.length} items from ${SOURCE} to Data.lua`);
