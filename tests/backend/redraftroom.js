/* The re-draft in the draft room (2026-11-05). A keeper league's roll-over used
   to end on a screen of its own with no pick clock, so one absent member held
   up everyone. Now the cut hands over to the real draft room: the same snake,
   pick clock, auto-draft and commissioner controls as the first draft, with
   every team's keepers already on its roster.

   Played the way Chanko Boogie plays: four teams, 8 active + 2 bench + 4 farm,
   keep 5 Makuuchi and 4 Juryo. A real first draft (56 picks through makePick),
   then the roll-over onto a banzuke where men have moved, then the re-draft.
   Real sumo-fantasy.gs in a Node vm over a fake Sheet and a fake sumo-api. */
const fs = require('fs'), vm = require('vm'), assert = require('assert');
const GS = process.env.GG_GS || require('path').join(__dirname, '..', '..', 'sumo-fantasy.gs');
const SRC = fs.readFileSync(GS, 'utf8');

function makeSheet(name, rows){
  return { name, rows,
    getName(){ return name; }, getLastRow(){ return this.rows.length; },
    getLastColumn(){ return this.rows.reduce((m, r) => Math.max(m, r.length), 0); },
    getDataRange(){ const s = this; return { getValues(){ return s.rows.map(r => r.slice()); } }; },
    getRange(r, c, nr, nc){ const s = this; nr = nr || 1; nc = nc || 1; return {
      getValues(){ const o = []; for (let i = 0; i < nr; i++){ const row = s.rows[r-1+i] || []; o.push(row.slice(c-1, c-1+nc)); } return o; },
      setValues(v){ for (let i = 0; i < nr; i++){ while (s.rows.length < r-1+i+1) s.rows.push([]);
        for (let j = 0; j < nc; j++) s.rows[r-1+i][c-1+j] = v[i][j]; } },
      setValue(v){ while (s.rows.length < r) s.rows.push([]); s.rows[r-1][c-1] = v; },
      getValue(){ const row = s.rows[r-1] || []; return row[c-1]; } }; },
    deleteRow(r){ this.rows.splice(r-1, 1); },
    deleteRows(r, n){ this.rows.splice(r-1, n); },
    appendRow(row){ this.rows.push(row.slice()); } };
}

/* Two banzuke. Mk01..Mk44 and Jr01..Jr20 at Aki; for Kyushu Mk44 drops to
   Juryo, Jr01 goes up to Makuuchi, and Jr20 leaves the top two divisions. */
const pad = n => String(n).padStart(2, '0');
const AKI = { makuuchi: Array.from({ length:44 }, (_, i) => 'Mk' + pad(i + 1)),
              juryo:    Array.from({ length:20 }, (_, i) => 'Jr' + pad(i + 1)) };
const KYU = { makuuchi: AKI.makuuchi.filter(n => n !== 'Mk44').concat(['Jr01']),
              juryo:    ['Mk44'].concat(AKI.juryo.filter(n => n !== 'Jr01' && n !== 'Jr20')) };
let BZ = AKI;

/* sumo-api's shape: East then West, each with rank and rankValue. Position i
   in our list is rank floor(i/2)+1 on side i%2, so banzuke order is the list. */
function apiRows(list, juryo){
  const rows = list.map((n, i) => ({ shikonaEn:n, side: i % 2 ? 'West' : 'East',
    rank: (juryo ? 'Juryo ' : 'Maegashira ') + (Math.floor(i / 2) + 1) + (i % 2 ? ' West' : ' East'),
    rankValue: (juryo ? 600 : 500) + Math.floor(i / 2) + 1 }));
  return { east: rows.filter(r => r.side === 'East'), west: rows.filter(r => r.side === 'West') };
}

/* startDraft shuffles the order with Math.random: seed it, so every run drafts alike */
function seededMath(seed){
  const m = Object.create(Math);
  let a = seed >>> 0;
  m.random = () => { a = (a + 0x6D2B79F5) >>> 0; let t = Math.imul(a ^ a >>> 15, 1 | a);
    t = (t + Math.imul(t ^ t >>> 7, 61 | t)) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; };
  return m;
}
function makeCtx(){
  const store = {};
  const ss = { getSheetByName(n){ return store[n] || null; },
               insertSheet(n){ store[n] = makeSheet(n, []); return store[n]; },
               getSheets(){ return Object.keys(store).map(k => store[k]); } };
  const props = {}, cache = {};
  const ctx = { SpreadsheetApp:{ getActiveSpreadsheet(){ return ss; } },
    PropertiesService:{ getScriptProperties(){ return {
      getProperty(k){ if (props[k] !== undefined) return props[k]; return k === 'ADMIN_KEY' ? 'test' : null; },
      setProperty(k, v){ props[k] = v; }, deleteProperty(k){ delete props[k]; } }; } },
    LockService:{ getScriptLock(){ return { waitLock(){}, tryLock(){ return true; }, releaseLock(){} }; } },
    UrlFetchApp:{ fetch(url){
      const body = (code, obj) => ({ getResponseCode:() => code, getContentText:() => JSON.stringify(obj) });
      const m = url.match(/\/banzuke\/(\w+)/);
      if (m) return body(200, m[1] === 'Juryo' ? apiRows(BZ.juryo, true) : apiRows(BZ.makuuchi, false));
      return body(404, {});
    } },
    CacheService:{ getScriptCache(){ return { get(k){ return cache[k] || null; }, put(k, v){ cache[k] = v; },
      getAll(ks){ const o = {}; ks.forEach(k => { if (cache[k]) o[k] = cache[k]; }); return o; }, remove(k){ delete cache[k]; } }; } },
    ContentService:{ createTextOutput(t){ return { t, setMimeType(){ return this; }, getContent(){ return t; } }; }, MimeType:{ JSON:'json' } },
    Utilities:{ formatDate(){ return ''; } },
    console, JSON, Math:seededMath(7), Date, Number, String, Object, Array, isNaN, parseInt, parseFloat, RegExp, Error,
    __store:store, __cache:cache };
  vm.createContext(ctx); vm.runInContext(SRC, ctx, { filename:'sumo-fantasy.gs' });
  ctx.setup();
  return ctx;
}

const WHO = ['sean', 'mika', 'dave', 'ace'];
const AUTH = { sean:'h0', mika:'h1', dave:'h2', ace:'h3' };
const as = (h, extra) => Object.assign({ handle:h, auth:AUTH[h] }, extra || {});
function ok(r, m){ assert.ok(r && r.ok, m + ' :: ' + JSON.stringify(r)); return r; }
function no(r, m){ assert.ok(r && !r.ok, m + ' — expected refusal, got ' + JSON.stringify(r)); return r; }
const L = (c, id) => c.leagueRow(id);
const setCell = (c, id, col, v) => c.sh_('Leagues').getRange(L(c, id).row, col).setValue(v);
const expire = (c, id) => setCell(c, id, 18, new Date(Date.now() - 1000).toISOString());   // the clock has run out
const picksRows = (c, id) => c.__store.DraftPicks.rows.slice(1).filter(r => String(r[0]) === id);
function roster(c, id, h){ const r = c.keeperRostersOf(id)[h] || { makuuchi:[], juryo:[], active:[] };
  return { mk:r.makuuchi.slice(), jr:r.juryo.slice(), active:r.active.slice() }; }

/* A Chanko Boogie: created, joined, and drafted for real. Each member takes
   the first man left in the phase's banzuke order. */
function draftedLeague(){
  BZ = AKI;
  const c = makeCtx();
  WHO.forEach(h => ok(c.register({ handle:h, auth:AUTH[h], name:h }), 'register ' + h));
  const cr = ok(c.createLeague(as('sean', { name:'Chanko Boogie', mode:'keepers', rosterSize:8, benchSize:2, farmSize:4 })), 'create');
  WHO.slice(1).forEach(h => ok(c.joinLeague(as(h, { code:cr.inviteCode })), h + ' joins'));
  ok(c.startDraft(as('sean', { id:cr.id, pickClock:600, pool:AKI })), 'start the first draft');
  for (let guard = 0; guard < 80; guard++){
    const st = c.draftState(cr.id, 'sean');
    if (st.league.draftStatus !== 'active') break;
    const taken = new Set(st.pickedNames.map(n => n.toLowerCase()));
    const name = AKI[st.turn.phase].find(n => !taken.has(n.toLowerCase()));
    ok(c.makePick(as(st.turn.handle, { id:cr.id, rikishi:name })), 'first-draft pick ' + st.turn.pickIdx);
  }
  assert.strictEqual(L(c, cr.id).draftStatus, 'complete', 'the first draft finished');
  return { c, id:cr.id };
}
/* Keep 5 + 4. sean keeps a full farm, mika and dave keep three farm hands
   each, ace never declares (he keeps his best by wins: nobody has any, so
   his roster order). Then Kyushu's banzuke, and the window closes. */
function rolledOver(){
  const { c, id } = draftedLeague();
  ok(c.setLeagueKeepers(as('sean', { id, keepMk:5, keepJr:4 })), 'limits 5 + 4');
  ok(c.openKeeperWindow(as('sean', { id })), 'open declarations');
  const r0 = h => roster(c, id, h);
  ok(c.declareKeepers(as('sean', { id, keep: r0('sean').mk.slice(0, 5).concat(r0('sean').jr.slice(0, 4)) })), 'sean declares 5 + 4');
  ok(c.declareKeepers(as('mika', { id, keep: r0('mika').mk.slice(0, 5).concat(r0('mika').jr.slice(0, 3)) })), 'mika declares 5 + 3');
  ok(c.declareKeepers(as('dave', { id, keep: r0('dave').mk.slice(0, 5).concat(r0('dave').jr.slice(0, 3)) })), 'dave declares 5 + 3');
  BZ = KYU;
  c.setMeta_('basho', 'Kyushu 2026'); c.setMeta_('rankedBasho', 'Aki 2026');
  c.setMeta_('bashoId', '202611');
  const close = ok(c.closeKeeperWindow(as('sean', { id })), 'close the window');
  return { c, id, close };
}

let pass = 0, fail = 0;
function t(n, fn){ try { fn(); console.log('  ok   ' + n); pass++; }
  catch (e){ console.log('  FAIL ' + n + '\n         ' + e.message); fail++; } }
function section(s){ console.log('\n— ' + s + ' —'); }

/* ================================================================= */
section('draftTurn is unchanged for a first draft');
const draftTurnOnly = makeCtx();
t('equal needs give exactly the old snake, for every league shape', () => {
  for (let N = 2; N <= 6; N++) for (let mk = 1; mk <= 10; mk++) for (let farm = 0; farm <= 4; farm++){
    const c = draftTurnOnly; const order = Array.from({ length:N }, (_, i) => 'p' + i);
    const plan = { active:mk, bench:0, farm:farm, mk:mk }, needs = {};
    order.forEach(h => { needs[h] = { mk:mk, jr:farm }; });
    const total = N * (mk + farm);
    for (let i = 0; i <= total; i++){
      const a = c.draftTurn(order, plan, i), b = c.draftTurn(order, plan, i, needs);
      ['phase', 'handle', 'round', 'pickInRound', 'total'].forEach(k =>
        assert.strictEqual(b[k], a[k], `N${N} mk${mk} farm${farm} pick ${i}: ${k} ${b[k]} vs ${a[k]}`));
    }
  }
});

section('the cut hands over to the draft room');
const R = rolledOver(), c = R.c, id = R.id;
t('the league is in the draft room, not the old re-draft screen', () => {
  assert.strictEqual(L(c, id).draftStatus, 'active');
  assert.strictEqual(L(c, id).redraft.gen, 'Kyushu 2026');
});
t('Jr20, off the banzuke, was released; Jr01 and Mk44 changed division', () => {
  const all = WHO.map(h => roster(c, id, h));
  assert.ok(!all.some(r => r.jr.concat(r.mk).indexOf('Jr20') >= 0), 'Jr20 is on nobody’s roster');
  const own = c.ownedBy_(id);
  if (own.jr01) assert.ok(roster(c, id, own.jr01).mk.indexOf('Jr01') >= 0, 'Jr01 is in Makuuchi now');
  if (own.mk44) assert.ok(roster(c, id, own.mk44).jr.indexOf('Mk44') >= 0, 'Mk44 is in Juryo now');
});
t('every team is owed what it is short: 10 Makuuchi and 4 Juryo in all', () => {
  const needs = L(c, id).redraft.needs;
  WHO.forEach(h => {
    const r = roster(c, id, h);
    assert.strictEqual(needs[h].mk, 10 - r.mk.length, h + ' Makuuchi need');
    assert.strictEqual(needs[h].jr, 4 - r.jr.length, h + ' Juryo need');
  });
  assert.ok(WHO.some(h => needs[h].jr === 0) && WHO.some(h => needs[h].jr > 0),
    'some teams are full in Juryo and some are not: ' + JSON.stringify(needs));
});
t('the pick clock is the league’s own, and it is already running', () => {
  assert.strictEqual(L(c, id).pickClock, 600);
  const left = new Date(L(c, id).pickDeadline).getTime() - Date.now();
  assert.ok(left > 590000 && left <= 600000, 'about ten minutes on the clock, got ' + left);
  assert.strictEqual(L(c, id).draftPaused, null);
});
t('the fallback board is the new banzuke, in banzuke order', () => {
  assert.deepStrictEqual(Array.from(L(c, id).defaultOrder.makuuchi), KYU.makuuchi);
  assert.deepStrictEqual(Array.from(L(c, id).defaultOrder.juryo), KYU.juryo);
});
t('the draft date is spent once draft day arrives', () => assert.strictEqual(L(c, id).draftDate, ''));

section('turns: a snake, worst first, passing over full teams');
const order = Array.from(L(c, id).draftOrder);
t('the order is the standings, worst first (nobody scored: alphabetical)', () =>
  assert.deepStrictEqual(order, ['ace', 'dave', 'mika', 'sean']));
t('Makuuchi rounds then Juryo rounds, each a snake over the teams still short', () => {
  const needs = L(c, id).redraft.needs, seq = [], want = [];
  for (let i = 0; i < 60; i++){ const tn = c.turnOf_(L(c, id), i); if (tn.phase === 'done') break; seq.push(tn.phase[0] + ':' + tn.handle); }
  [['m', 'mk'], ['j', 'jr']].forEach(([p, k]) => {
    const rem = {}; order.forEach(h => { rem[h] = needs[h][k]; });
    for (let r = 0; order.some(h => rem[h] > 0); r++)
      (r % 2 ? order.slice().reverse() : order).forEach(h => { if (rem[h] > 0){ rem[h]--; want.push(p + ':' + h); } });
  });
  assert.strictEqual(JSON.stringify(seq), JSON.stringify(want));
  assert.ok(seq.slice(0, 8).join() === order.map(h => 'm:' + h).concat(order.slice().reverse().map(h => 'm:' + h)).join(),
    'the first two rounds go there and back: ' + seq.slice(0, 8));
});

section('the room');
let st = c.draftState(id, 'sean');
t('draftState says it is a re-draft, with each team’s keepers already placed', () => {
  assert.strictEqual(st.redraft.basho, 'Kyushu 2026');
  WHO.forEach(h => {
    const r = roster(c, id, h);
    assert.strictEqual(JSON.stringify(Array.from(st.kept[h].makuuchi).sort()), JSON.stringify(r.mk.slice().sort()), h + ' kept Makuuchi');
  });
  assert.strictEqual(st.keptNames.length, WHO.reduce((n, h) => n + roster(c, id, h).mk.length + roster(c, id, h).jr.length, 0));
  assert.strictEqual(st.picks.length, 0, 'the first draft’s 56 picks are not this round’s');
  const owed = WHO.reduce((n, h) => n + L(c, id).redraft.needs[h].mk + L(c, id).redraft.needs[h].jr, 0);
  assert.strictEqual(st.turn.handle, 'ace'); assert.strictEqual(st.turn.total, owed);
  assert.ok(!st.alert, 'the tripwire is quiet');
});
const keptOf = h => roster(c, id, h).mk[0];
t('a kept man can’t be drafted', () => {
  const r = no(c.makePick(as('ace', { id, rikishi:keptOf('mika') })), 'drafting mika’s keeper');
  assert.ok(/already on mika/.test(r.error), r.error);
});
t('nor a man in the other division, nor one off the banzuke', () => {
  assert.ok(/Jūryō on the new banzuke/.test(no(c.makePick(as('ace', { id, rikishi:'Mk44' })), 'Mk44 is Juryo now').error));
  assert.ok(/isn’t on the new banzuke/.test(no(c.makePick(as('ace', { id, rikishi:'Jr20' })), 'Jr20 is gone').error));
});
t('only the member on the clock picks', () =>
  assert.ok(/not your turn/.test(no(c.makePick(as('sean', { id, rikishi:'Mk43' })), 'sean out of turn').error)));
const free = () => { const own = c.ownedBy_(id); return KYU.makuuchi.filter(n => !own[n.toLowerCase()]); };
const firstFree = free()[0];
t('the man on the clock drafts a free man; the pick goes in this round’s log', () => {
  ok(c.makePick(as('ace', { id, rikishi:firstFree.toLowerCase() })), 'ace drafts');
  const rows = picksRows(c, id);
  assert.strictEqual(rows.filter(r => !r[7]).length, 56, 'the first draft’s log is untouched');
  const mine = rows.filter(r => r[7] === 'Kyushu 2026');
  assert.strictEqual(mine.length, 1); assert.strictEqual(mine[0][1], 0, 'this round counts from pick 0');
  assert.strictEqual(mine[0][5], firstFree, 'stored with the banzuke’s spelling');
  assert.strictEqual(c.draftState(id, 'sean').turn.handle, 'dave');
});

section('the clock and auto-draft');
t('a board saved for the first draft still drafts sensibly: kept and moved men are passed over', () => {
  // dave's board: someone's keeper, a man now in Juryo, then the one he wants
  const want = free()[3];
  ok(c.saveDraftBoard(as('dave', { id, makuuchi:[keptOf('sean'), 'Mk44', want], juryo:[] , auto:false })), 'dave’s board');
  expire(c, id);
  st = c.draftState(id, 'sean');
  assert.strictEqual(st.picks.length, 2);
  assert.strictEqual(st.picks[1].handle, 'dave'); assert.strictEqual(st.picks[1].rikishi, want);
  assert.strictEqual(st.turn.handle, 'mika');
});
t('an absentee with no board gets the best man left in banzuke order', () => {
  const best = free()[0];
  expire(c, id);
  st = c.draftState(id, 'sean');
  assert.strictEqual(st.picks[2].handle, 'mika'); assert.strictEqual(st.picks[2].rikishi, best);
});
t('auto-draft on gives a member only the 30-second grace', () => {
  ok(c.saveDraftBoard(as('sean', { id, makuuchi:[], juryo:[], auto:true })), 'sean auto');
  ok(c.pauseDraft(as('sean', { id })), 'pause'); ok(c.resumeDraft(as('sean', { id })), 'resume');
  const left = new Date(L(c, id).pickDeadline).getTime() - Date.now();
  assert.ok(left <= 30000, 'sean is up with auto-draft on: ' + left);
  ok(c.saveDraftBoard(as('sean', { id, makuuchi:[], juryo:[], auto:false })), 'sean auto off');
});

section('commissioner controls');
t('pause freezes the clock and refuses picks; resume restarts it', () => {
  ok(c.pauseDraft(as('sean', { id })), 'pause');
  assert.ok(L(c, id).draftPaused != null);
  assert.ok(/paused/.test(no(c.makePick(as('sean', { id, rikishi:free()[0] })), 'pick while paused').error));
  ok(c.resumeDraft(as('sean', { id })), 'resume');
  assert.strictEqual(L(c, id).draftPaused, null);
});
t('rewind takes back this round’s picks only, and the rosters they made', () => {
  const before = WHO.map(h => roster(c, id, h).mk.length + roster(c, id, h).jr.length);
  ok(c.makePick(as('sean', { id, rikishi:free()[0] })), 'sean picks');
  const r = ok(c.rewindDraft(as('sean', { id, toPick:1 })), 'rewind to pick 2');
  assert.strictEqual(r.removed, 3, 'dave’s, mika’s and sean’s picks');
  assert.strictEqual(picksRows(c, id).filter(x => !x[7]).length, 56, 'the first draft’s log is untouched');
  const after = WHO.map(h => roster(c, id, h).mk.length + roster(c, id, h).jr.length);
  assert.deepStrictEqual(after, before.map((n, i) => WHO[i] === 'ace' ? n : WHO[i] === 'sean' ? n : n - 1));
  WHO.forEach(h => assert.ok(roster(c, id, h).mk.length >= 5, h + ' still has his keepers'));
  assert.strictEqual(c.draftState(id, 'sean').turn.handle, 'dave');
  ok(c.resumeDraft(as('sean', { id })), 'resume after the rewind');
});

section('to the end');
t('the clock alone can finish it: every team ends 10 + 4, nobody twice', () => {
  for (let guard = 0; guard < 40 && L(c, id).draftStatus === 'active'; guard++){ expire(c, id); c.draftState(id, 'sean'); }
  assert.strictEqual(L(c, id).draftStatus, 'complete');
  const seen = {};
  WHO.forEach(h => {
    const r = roster(c, id, h);
    assert.strictEqual(r.mk.length, 10, h + ' Makuuchi'); assert.strictEqual(r.jr.length, 4, h + ' Juryo');
    r.mk.forEach(n => { assert.ok(KYU.makuuchi.indexOf(n) >= 0, n + ' is Makuuchi'); assert.ok(!seen[n], n + ' twice'); seen[n] = 1; });
    r.jr.forEach(n => { assert.ok(KYU.juryo.indexOf(n) >= 0, n + ' is Juryo'); assert.ok(!seen[n], n + ' twice'); seen[n] = 1; });
  });
  assert.ok(c.draftIntegrity_(c.draftPicksOf(id)).ok);
});
t('lineups come out at 8 active Makuuchi each, the rest on the bench', () =>
  WHO.forEach(h => {
    const r = c.keeperRostersOf(id)[h];
    assert.strictEqual(c.activeMkCount_(r), 8, h + ' active: ' + c.activeMkCount_(r));
  }));
t('a finished re-draft can still be reopened before the basho, like the first draft', () => {
  const r = ok(c.rewindDraft(as('sean', { id })), 'undo the last pick');
  assert.strictEqual(L(c, id).draftStatus, 'active'); assert.strictEqual(r.removed, 1);
  ok(c.resumeDraft(as('sean', { id })), 'resume'); expire(c, id); c.draftState(id, 'sean');
  assert.strictEqual(L(c, id).draftStatus, 'complete');
});
t('but not once the basho has started', () => {
  c.__store.Results.rows.push([1, 'Makuuchi', 'Mk01', 'Mk02', 'Mk01', 'yorikiri']);
  assert.ok(/basho has started/.test(no(c.rewindDraft(as('sean', { id })), 'rewind after day 1').error));
  c.__store.Results.rows.pop();
});
t('and a league re-drafts once per basho', () =>
  assert.ok(/already re-drafted for Kyushu 2026/.test(no(c.startSupplementalDraft_(L(c, id)), 'a second re-draft').error)));
t('the first draft’s log is still all there', () => {
  const first = c.draftPicksOf(id, '');
  assert.strictEqual(first.length, 56); assert.ok(c.draftIntegrity_(first).ok);
});

section('a short pool');
t('more owed than the banzuke holds: the snake stops where the pool does', () => {
  const { c: c2, id: id2 } = draftedLeague();
  ok(c2.setLeagueKeepers(as('sean', { id:id2, keepMk:0, keepJr:4 })), 'keep no Makuuchi');
  ok(c2.openKeeperWindow(as('sean', { id:id2 })), 'open');
  BZ = { makuuchi: KYU.makuuchi.slice(0, 30), juryo: KYU.juryo };     // a 30-man Makuuchi for 40 slots
  c2.setMeta_('basho', 'Kyushu 2026'); c2.setMeta_('rankedBasho', 'Aki 2026');
  ok(c2.closeKeeperWindow(as('sean', { id:id2 })), 'close');
  const needs = L(c2, id2).redraft.needs;
  assert.strictEqual(WHO.reduce((n, h) => n + needs[h].mk, 0), 30, JSON.stringify(needs));
  for (let g = 0; g < 80 && L(c2, id2).draftStatus === 'active'; g++){
    c2.sh_('Leagues').getRange(L(c2, id2).row, 18).setValue(new Date(Date.now() - 1000).toISOString());
    c2.draftState(id2, 'sean');
  }
  assert.strictEqual(L(c2, id2).draftStatus, 'complete', 'it finished rather than waiting on a pick nobody can make');
  BZ = KYU;
});

console.log('\n' + pass + ' passed, ' + fail + ' failed');
process.exit(fail ? 1 : 0);
