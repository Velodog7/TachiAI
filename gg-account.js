/*  SUMO SLAPDOWN — shared accounts + prediction-game scoring
 *  ---------------------------------------------------------------
 *  Builds on gg-config.js (needs GyojiGuide.apiGet / apiPost). Include
 *  it AFTER gg-config.js on any page that wants accounts or standings:
 *
 *      <script src="gg-config.js"></script>
 *      <script src="gg-account.js"></script>
 *
 *  Fantasy Sumo is a PREDICTION game for the upcoming basho. You draft
 *  seven rikishi (one per rank band) before the tournament and can't
 *  swap them for injuries. Points accrue from the live day-by-day
 *  results in the Sheet:
 *
 *    · +1 for every match a wrestler wins (15 days)
 *    · beating a SANYAKU opponent adds a bonus = the rank gap:
 *        levels  M/J 0 · Komusubi 1 · Sekiwake 2 · Ozeki 3 · Yokozuna 4
 *        bonus = loserLevel - winnerLevel   (only when positive)
 *        e.g. a Maegashira over a Yokozuna = +4; Sekiwake over Ozeki = +1
 *    · +5 for each Sanshō (special prize)
 *    · +5 for the Makuuchi Yūshō
 *
 *  Ranks come from the embedded banzuke below (name -> tier). UPDATE it
 *  to the new banzuke when it's published each basho, or the sanyaku
 *  bonus will use stale ranks. Yūshō and Sanshō are read from the Meta
 *  tab of the Sheet (keys "yusho" and "sansho") once the basho ends.
 */
(function () {
  var GG = (window.GyojiGuide = window.GyojiGuide || {});

  /* ---- banzuke tiers (name -> Y/O/S/K/M/J). Refresh each basho. ---- */
  var RANKS = {"Onosato":"Y","Aonishiki":"O","Kirishima":"O","Fujinokawa":"S","Churanoumi":"K","Asanoyama":"M","Ura":"M","Takayasu":"M","Takerufuji":"M","Hiradoumi":"M","Kotoshoho":"M","Wakamotoharu":"M","Roga":"M","Oshoma":"M","Shishi":"M","Takanosho":"M","Ichiyamamoto":"M","Toshinofuji":"M","Tokihayate":"M","Tamawashi":"M","Arashifuji":"M","Daiseizan":"M","Hoshoryu":"Y","Kotozakura":"O","Atamifuji":"S","Yoshinofuji":"K","Fujiryoga":"M","Fujiseiun":"M","Hakunofuji":"M","Daieisho":"M","Gonoyama":"M","Kotoeiho":"M","Kinbozan":"M","Nishikifuji":"M","Asakoryu":"M","Oho":"M","Asahakuryu":"M","Abi":"M","Asasuiryu":"M","Dewanoryu":"M","Kitanowaka":"M","Kyokukaiyu":"M","Chiyoshoma":"J","Kazekeno":"J","Kagayaki":"J","Kazuma":"J","Ryuden":"J","Shonannoumi":"J","Tanji":"J","Midorifuji":"J","Mitakeumi":"J","Enho":"J","Tomokaze":"J","Asahifuji":"J","Meisei":"J","Hatsuyama":"J","Onokatsu":"J","Tobizaru":"J","Shodai":"J","Kayo":"J","Wakatakakage":"J","Nabatame":"J","Hitoshi":"J","Tohakuryu":"J","Shirokuma":"J","Wakanosho":"J","Sadanoumi":"J","Tamashoho":"J","Tokifudo":"J","Ryuho":"J"};
  var LEVEL = { Y:4, O:3, S:2, K:1, M:0, J:0 };
  GG.RANKS = RANKS;

  /* default league scoring — mirrors normalizeScoring() in the backend.
     winPoint capped at 6. A per-league scoring object can override any of
     these; passing none scores by the site defaults (the main leaderboard). */
  GG.DEFAULT_SCORING = { winPoint:1, sanyakuBonus:1, sansho:5, yusho:5 };
  GG.normalizeScoring = function (raw) {
    var d = GG.DEFAULT_SCORING, s = raw || {};
    function clamp(v, lo, hi, dflt){ var n = Number(v); if (isNaN(n)) n = dflt; return Math.max(lo, Math.min(hi, Math.round(n))); }
    return {
      winPoint:     clamp(s.winPoint,     1, 6,  d.winPoint),
      sanyakuBonus: clamp(s.sanyakuBonus, 0, 6,  d.sanyakuBonus),
      sansho:       clamp(s.sansho,       0, 20, d.sansho),
      yusho:        clamp(s.yusho,        0, 20, d.yusho)
    };
  };
  // The page can hand us the current banzuke (e.g. from its own roster) so
  // the bonus math always matches what players actually drafted.
  GG.setRanks = function (map) { if (map) { RANKS = {}; for (var k in map) RANKS[k] = map[k]; GG.RANKS = RANKS; } };

  /* The sanyaku bonus is computed from RANKS, which ships as a snapshot baked
     into this file — right on the day it was written, and wrong from the next
     banzuke onward. fantasy.html has always overridden it with its own live
     data via setRanks(); index.html and analysis.html never did, so the SAME
     team scored differently depending on which page you looked at. Going into
     Aki the snapshot had eight sanyaku wrong (Aonishiki S→O, Fujinokawa M→S,
     Daieisho and Hakunofuji M→K, and four demotions out of sanyaku), which is
     more than enough to name a different leader on the homepage strip than the
     leaderboard itself shows.

     One memoised load, shared by every page that scores: ask GGRoster for the
     live banzuke and derive the tiers from it. Await it before standings().
     If sumo-api can't be reached we keep the bundled snapshot and say so in
     the return value — slightly stale beats blank, but the caller can tell. */
  function rosterReady() {
    if (window.GGRoster && GGRoster.load && GGRoster.deriveFromRank) return Promise.resolve(true);
    if (typeof document === "undefined" || document.readyState !== "loading") {
      return Promise.resolve(!!(window.GGRoster && GGRoster.load));   // deferred scripts have run
    }
    return new Promise(function (res) {
      document.addEventListener("DOMContentLoaded", function () {
        res(!!(window.GGRoster && GGRoster.load && GGRoster.deriveFromRank));
      }, { once: true });
    });
  }
  var ranksPromise = null;
  GG.ranksReady = function () {
    if (ranksPromise) return ranksPromise;
    ranksPromise = (function () {
      /* gg-roster.js is loaded with `defer`, so it has NOT executed yet when a
         page's inline script runs — which is exactly when the leader strips
         ask for their numbers. Giving up here on a missing GGRoster is why the
         first version of this fix changed nothing at all. Deferred scripts run
         before DOMContentLoaded, so waiting for that event is enough; if it
         still isn't there by then, it genuinely isn't on the page. */
      return rosterReady().then(function (have) {
        if (!have) return false;
        return GGRoster.load().then(function (res) {
        if (!res || !res.ok || !res.ranks) return false;
        /* GGRoster hands back rows it has already normalised — the tier is
           computed in fetchBanzuke, so take it rather than re-deriving from a
           field name that doesn't exist on these rows (it is rankStr, not
           rank). Re-derive only as a fallback. */
        var map = {}, n = 0;
        for (var name in res.ranks) {
          var row = res.ranks[name] || {};
          var tier = row.tier;
          if (!tier && row.rankStr) {
            var d = GGRoster.deriveFromRank(row.rankStr, row.div === "juryo" ? "Juryo" : "Makuuchi");
            tier = d && d.tier;
          }
          if (tier) { map[name] = tier; n++; }
        }
        if (!n) return false;
        GG.setRanks(map);
        return true;
        });
      }).catch(function () { return false; });
    })();
    return ranksPromise;
  };
  function tierOf(n) { return RANKS[n] || "M"; }
  function levelOf(n) { return LEVEL[tierOf(n)] || 0; }

  function parseList(v) {
    if (!v) return [];
    if (Array.isArray(v)) return v.map(function (x) { return String(x).trim(); }).filter(Boolean);
    return String(v).split(/[,;/]+/).map(function (x) { return x.trim(); }).filter(Boolean);
  }

  /* Build a scoring model from the Sheet payload ({ results, meta }).
     Pass an optional per-league scoring object to weight the sanyaku bonus;
     win/sansho/yusho weights are applied later in teamScore. */
  GG.scoreModel = function (data, scoring) {
    data = data || {};
    scoring = GG.normalizeScoring(scoring);
    var results = data.results || [], meta = data.meta || {};
    var wins = {}, bonus = {};
    results.forEach(function (b) {
      if (!b.winner) return;
      var w = b.winner, loser = (w === b.east) ? b.west : b.east;
      wins[w] = (wins[w] || 0) + 1;
      var diff = levelOf(loser) - levelOf(w);          // + only when the loser outranks in sanyaku
      if (diff > 0) bonus[w] = (bonus[w] || 0) + diff * scoring.sanyakuBonus;
    });
    var sansho = {}; parseList(meta.sansho).forEach(function (n) { sansho[n] = 1; });
    var yusho = String(meta.yusho || "").trim();
    var lastDay = Number(meta.lastDay || results.reduce(function (m, r) { return Math.max(m, r.day || 0); }, 0));
    return {
      wins: wins, bonus: bonus, sansho: sansho, yusho: yusho, scoring: scoring,
      lastDay: lastDay, basho: meta.basho || "Fantasy Sumo",
      started: results.length > 0
    };
  };

  /* Score one team ({ band: name }) against a model. The model carries the
     scoring weights (from scoreModel); win/sansho/yusho are applied here. */
  GG.teamScore = function (team, model) {
    var sc = model.scoring || GG.DEFAULT_SCORING;
    var pts = 0, rows = [];
    Object.keys(team || {}).forEach(function (k) {
      var n = team[k]; if (!n) return;
      var wgames = model.wins[n] || 0, bn = model.bonus[n] || 0;
      var w = wgames * sc.winPoint;
      var sa = model.sansho[n] ? sc.sansho : 0, yu = (model.yusho && model.yusho === n) ? sc.yusho : 0;
      var p = w + bn + sa + yu; pts += p;
      rows.push({ name: n, tier: tierOf(n), w: w, wins: wgames, bonus: bn, sansho: !!sa, yusho: !!yu, pts: p });
    });
    rows.sort(function (a, b) { return b.pts - a.pts; });
    return { pts: pts, rows: rows };
  };

  /* One "data" fetch per page load, shared between callers.
     analysis.html wants the payload twice over — once for the leader strip and
     once to restore the signed-in player's saved team into the Mock Draft — and
     /exec shares a daily execution quota with the hourly results import, so the
     second caller gets the first one's promise instead of a second round trip.
     A rejected fetch clears the cache so the next caller may retry.
     Pass true to force a refetch (after a save, say). */
  var dataOnce = null;
  GG.dataOnce = function (force) {
    if (force) dataOnce = null;
    if (!dataOnce) dataOnce = GG.apiGet("data").catch(function (e) { dataOnce = null; throw e; });
    return dataOnce;
  };

  /* The signed-in player's team AS THE SERVER HOLDS IT, with the timestamp of
     the last write. `updated` is what lets a page tell "changed on another
     device" apart from "never saved from here". Returns null when signed out,
     offline, or the account has no row yet. */
  GG.myTeam = async function () {
    var a = GG.account.get(); if (!a) return null;
    var data = null;
    try { data = await GG.dataOnce(); } catch (e) { return null; }
    var key = String(a.handle).toLowerCase();
    var me = ((data && data.users) || []).filter(function (u) {
      return String(u.handle).toLowerCase() === key; })[0];
    return me ? { team: me.team || {}, updated: String(me.updated || "") } : null;
  };

  GG.standings = async function () {
    var data = null;
    try { data = await GG.dataOnce(); } catch (e) {}
    var users = (data && data.users) || [];
    var model = GG.scoreModel(data || {});
    var rows = users.map(function (u) {
      var s = GG.teamScore(u.team || {}, model);
      return { handle: u.handle, name: u.name || u.handle, pts: s.pts, rows: s.rows };
    }).sort(function (a, b) { return b.pts - a.pts || String(a.name).localeCompare(String(b.name)); });
    // the reigning public title rides along on the same payload — no extra call
    return { rows: rows, model: model, count: users.length, champion: (data && data.champion) || null };
  };

  /* ---- accounts (shared across pages via one localStorage key) ---- */
  GG.pinAuth = async function (h, pin) {
    var msg = String(h).toLowerCase() + ":" + pin + ":tachiai.v1";
    if (window.crypto && crypto.subtle) {
      var d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(msg));
      return Array.prototype.map.call(new Uint8Array(d), function (b) { return b.toString(16).padStart(2, "0"); }).join("");
    }
    var x = 5381; for (var i = 0; i < msg.length; i++) x = ((x << 5) + x + msg.charCodeAt(i)) >>> 0;
    return "x" + x.toString(16);
  };
  GG.account = {
    KEY: "fantasy.acct",
    get: function () { try { return JSON.parse(localStorage.getItem(this.KEY) || "null"); } catch (e) { return null; } },
    set: function (a) { try { a ? localStorage.setItem(this.KEY, JSON.stringify(a)) : localStorage.removeItem(this.KEY); } catch (e) {} }
  };
  function validHandle(h) { return /^[A-Za-z0-9_.\-]{2,40}$/.test(h); }

  GG.register = async function (handle, name, pin) {
    handle = String(handle || "").trim();
    if (!validHandle(handle)) return { ok: false, error: "Handle: 2\u201340 letters, digits, _ . -" };
    if (String(pin || "").length < 4) return { ok: false, error: "PIN needs at least 4 characters." };
    name = (String(name || "").trim() || handle).slice(0, 60);
    var auth = await GG.pinAuth(handle, pin);
    if (!GG.hasAPI()) {
      var lk = "fantasy.acct.local." + handle.toLowerCase();
      if (localStorage.getItem(lk)) return { ok: false, error: "That handle already exists on this device \u2014 sign in." };
      try { localStorage.setItem(lk, auth); } catch (e) {}
      GG.account.set({ handle: handle, name: name, auth: auth });
      return { ok: true, created: true };
    }
    var res = await GG.apiPost({ action: "register", handle: handle, name: name, auth: auth });
    if (res && res.ok) GG.account.set({ handle: handle, name: name, auth: auth });
    return res;
  };
  GG.login = async function (handle, pin) {
    handle = String(handle || "").trim();
    if (!validHandle(handle)) return { ok: false, error: "Handle: 2\u201340 letters, digits, _ . -" };
    var auth = await GG.pinAuth(handle, pin);
    if (!GG.hasAPI()) {
      var lk = "fantasy.acct.local." + handle.toLowerCase();
      var stored = localStorage.getItem(lk);
      if (!stored) return { ok: false, error: "No account with that handle on this device \u2014 create one." };
      if (stored !== auth) return { ok: false, error: "Wrong PIN." };
      GG.account.set({ handle: handle, name: handle, auth: auth });
      return { ok: true, handle: handle, name: handle };
    }
    var res = await GG.apiPost({ action: "login", handle: handle, auth: auth });
    if (res && res.ok) GG.account.set({ handle: res.handle || handle, name: res.name || handle, auth: auth });
    return res;
  };
  GG.logout = function () { GG.account.set(null); };
  GG.changeHandle = async function (newHandle, pin) {
    var a = GG.account.get();
    if (!a) return { ok: false, error: "Sign in first." };
    newHandle = String(newHandle || "").trim();
    if (!validHandle(newHandle)) return { ok: false, error: "Handle: 2\u201340 letters, digits, _ . -" };
    if (String(pin || "").length < 4) return { ok: false, error: "Re-enter your PIN to confirm the change." };
    var newAuth = await GG.pinAuth(newHandle, pin);
    var res = await GG.apiPost({ action: "changeHandle", handle: a.handle, auth: a.auth, newHandle: newHandle, newAuth: newAuth });
    if (res && res.ok) { a.handle = newHandle; a.auth = newAuth; GG.account.set(a); }
    return res;
  };
  GG.accountSummary = function (handle) { return GG.apiGetQ("accountSummary", { handle: handle || (GG.account.get()||{}).handle || "" }); };
  GG.saveTeam = async function (team) {
    var a = GG.account.get();
    if (!a) return { ok: false, error: "Sign in first." };
    var res = await GG.apiPost({ action: "save", handle: a.handle, name: a.name, auth: a.auth, team: team || {} });
    // the cached payload now describes the team we just replaced
    if (res && res.ok) dataOnce = null;
    return res;
  };
  /* name only — never posts the team, so it still works during a basho */
  GG.saveName = async function (name) {
    var a = GG.account.get();
    if (!a) return { ok: false, error: "Sign in first." };
    var n = String(name || "").trim() || a.handle;
    var res = await GG.apiPost({ action: "saveName", handle: a.handle, auth: a.auth, name: n });
    if (res && res.ok) { a.name = n; GG.account.set(a); dataOnce = null; }
    return res;
  };
  GG.saveAvatar = async function (design) {
    var a = GG.account.get();
    if (!a) return { ok: false, error: "Sign in first." };
    return GG.apiPost({ action: "saveAvatar", handle: a.handle, auth: a.auth, avatar: JSON.stringify(design || {}) });
  };

  /* ---- leagues + message board (all bundle the signed-in auth) ---- */
  function authed(extra){
    var a = GG.account.get() || {};
    var o = { handle: a.handle, auth: a.auth };
    if (extra) for (var k in extra) o[k] = extra[k];
    return o;
  }
  GG.leagues       = function (handle){ return GG.apiGetQ("leagues", { handle: handle || (GG.account.get()||{}).handle || "" }); };
  GG.leagueDetail  = function (id){ return GG.apiGetQ("league", { id: id, handle: (GG.account.get()||{}).handle || "" }); };
  GG.leagueByInvite= function (code){ return GG.apiGetQ("invite", { code: code }); };
  GG.leagueCreate  = function (name, mode, rosterSize, scoring){ return GG.apiPost(authed({ action:"createLeague", name: name, mode: mode || "classic", rosterSize: rosterSize || 6, scoring: scoring || null })); };
  GG.leagueJoin    = function (idOrCode){
    // a 7-char uppercase token is an invite code; anything else is a league id
    var isCode = /^[A-Z0-9]{5,10}$/.test(String(idOrCode||"")) && String(idOrCode).indexOf("lg_")!==0;
    return GG.apiPost(authed(isCode ? { action:"joinLeague", code:idOrCode } : { action:"joinLeague", id:idOrCode }));
  };
  GG.leagueLeave   = function (id){ return GG.apiPost(authed({ action:"leaveLeague", id: id })); };
  GG.leagueKick    = function (id, member){ return GG.apiPost(authed({ action:"removeMember", id: id, member: member })); };
  GG.leagueRename  = function (id, name){ return GG.apiPost(authed({ action:"renameLeague", id: id, name: name })); };
  GG.leagueDelete  = function (id){ return GG.apiPost(authed({ action:"deleteLeague", id: id })); };
  GG.msgPost       = function (id, body, parentId){ return GG.apiPost(authed({ action:"postMessage", id: id, body: body, parentId: parentId || "" })); };
  GG.msgDelete     = function (msgId){ return GG.apiPost(authed({ action:"deleteMessage", msgId: msgId })); };
  GG.saveLeagueTeam = function (id, team){ return GG.apiPost(authed({ action:"saveLeagueTeam", id: id, team: JSON.stringify(team || {}) })); };
  GG.archiveTeam = function (basho, team, score, wins, rows){
    return GG.apiPost(authed({ action:"archiveTeam", basho: basho, team: JSON.stringify(team || {}), score: score || 0, wins: wins || 0, rows: JSON.stringify(rows || []) }));
  };
  GG.myHistory = function (handle){ return GG.apiGetQ("history", { handle: handle || (GG.account.get()||{}).handle || "" }); };

  /* ---- Keepers: mode, draft, trades, waivers ---- */
  GG.setLeagueMode = function (id, mode, rosterSize){ return GG.apiPost(authed({ action:"setLeagueMode", id:id, mode:mode, rosterSize:rosterSize })); };
  GG.setLeagueRoster = function (id, sizes){ return GG.apiPost(authed(Object.assign({ action:"setLeagueRoster", id:id }, sizes || {}))); };
  GG.setLeagueScoring = function (id, scoring){ return GG.apiPost(authed({ action:"setLeagueScoring", id:id, scoring:scoring })); };
  GG.setDraftDate  = function (id, draftDate){ return GG.apiPost(authed({ action:"setDraftDate", id:id, draftDate:draftDate })); };
  GG.agreeDraftDate = function (id, agree){ return GG.apiPost(authed({ action:"agreeDraftDate", id:id, agree:agree !== false })); };
  /* The server has no idea what the banzuke is, so the page that starts the
     draft hands the current order over once. It becomes the fallback board for
     any member who never arranged one of his own — which is exactly what that
     member would have seen if he had opened the panel. */
  GG.startDraft     = function (id, pickClock, pool){
    return GG.apiPost(authed({ action:"startDraft", id:id,
      pickClock: pickClock || 120, pool: pool || null }));
  };
  /* `who` is the handle doing the polling: the draft room shows who else is in
     it, and this GET is the only thing every member calls on a tick. */
  GG.draftState     = function (id){ var a = GG.account.get();
                                     return GG.apiGetQ("draftState", { id:id, who:(a&&a.handle)||"" }); };
  GG.makePick       = function (id, rikishi){ return GG.apiPost(authed({ action:"makePick", id:id, rikishi:rikishi })); };
  /* commissioner draft controls. rewindDraft(id) undoes the last pick;
     rewindDraft(id, n) removes pick n (0-based) and everything after it. */
  GG.pauseDraft     = function (id){ return GG.apiPost(authed({ action:"pauseDraft", id:id })); };
  GG.resumeDraft    = function (id, pickClock){ return GG.apiPost(authed({ action:"resumeDraft", id:id,
                        pickClock:(pickClock == null ? "" : pickClock) })); };
  GG.rewindDraft    = function (id, toPick){ return GG.apiPost(authed({ action:"rewindDraft", id:id,
                        toPick:(toPick == null ? "" : toPick) })); };
  GG.proposeTrade   = function (id, toHandle, offer, request){ return GG.apiPost(authed({ action:"proposeTrade", id:id, toHandle:toHandle, offer:offer, request:request })); };
  GG.respondTrade   = function (tradeId, accept){ return GG.apiPost(authed({ action:"respondTrade", tradeId:tradeId, accept:!!accept })); };
  GG.myTrades       = function (id){ return GG.apiGetQ("trades", { id:id, handle:(GG.account.get()||{}).handle || "" }); };
  GG.addDrop        = function (id, add, drop){ return GG.apiPost(authed({ action:"addDrop", id:id, add:add, drop:drop })); };
  GG.setActive      = function (id, active){ return GG.apiPost(authed({ action:"setActive", id:id, active:active })); };
  /* A member's auto-draft order for one keepers league. Set on the league page
     before the draft, read back by the draft room on the day. Names, not ranks,
     so a new banzuke can be reconciled against it rather than invalidating it. */
  GG.saveDraftBoard = function (id, makuuchi, juryo, auto){
    return GG.apiPost(authed({ action:"saveDraftBoard", id:id,
      makuuchi: makuuchi || [], juryo: juryo || [], auto: !!auto }));
  };
  /* ---- the keeper roll-over ----
     Limits are commissioner-set and, unlike roster sizes, stay editable after
     the draft: they change nothing about a draft or a running basho, only what
     survives the roll-over. Pass "" for a division to clear its limit. */
  GG.setLeagueKeepers  = function (id, keepMk, keepJr){
    return GG.apiPost(authed({ action:"setLeagueKeepers", id:id, keepMk:keepMk, keepJr:keepJr })); };
  /* deadline: an ISO time, or "" for a window the commissioner closes by hand */
  GG.openKeeperWindow  = function (id, deadline){ return GG.apiPost(authed({ action:"openKeeperWindow", id:id, deadline: deadline || "" })); };
  GG.setKeeperDeadline = function (id, deadline){ return GG.apiPost(authed({ action:"setKeeperDeadline", id:id, deadline: deadline || "" })); };
  GG.leagueHistory     = function (id){ return GG.apiGetQ("leagueHistory", { id:id }); };
  GG.declareKeepers    = function (id, keep){ return GG.apiPost(authed({ action:"declareKeepers", id:id, keep: keep || [] })); };
  GG.closeKeeperWindow = function (id){ return GG.apiPost(authed({ action:"closeKeeperWindow", id:id })); };
  GG.keeperState       = function (id){ return GG.apiGetQ("keeperState", { id:id, handle:(GG.account.get()||{}).handle || "" }); };

  GG.openRedraft    = function (id){ return GG.apiPost(authed({ action:"openRedraft", id:id })); };
  GG.redraftState   = function (id){ return GG.apiPost(authed({ action:"redraftState", id:id })); };
  GG.redraftPick    = function (id, rikishi){ return GG.apiPost(authed({ action:"redraftPick", id:id, rikishi:rikishi })); };

  /* ---- leaderboard board: one shared, site-wide board (not per-league) ---- */
  GG.board          = function (){ return GG.apiGetQ("board", { handle: (GG.account.get()||{}).handle || "" }); };
  GG.boardPost      = function (body, parentId){ return GG.apiPost(authed({ action:"postBoardMessage", body: body, parentId: parentId || "" })); };
  GG.boardEdit      = function (msgId, body){ return GG.apiPost(authed({ action:"editBoardMessage", msgId: msgId, body: body })); };
  GG.boardDelete    = function (msgId){ return GG.apiPost(authed({ action:"deleteBoardMessage", msgId: msgId })); };
  GG.boardVote      = function (msgId, value){ return GG.apiPost(authed({ action:"voteBoardMessage", msgId: msgId, value: value })); };

  /* ---- direct messages: user <-> user (and admin <-> user) ---- */
  GG.dmThreads   = function (){ return GG.apiGetQ("dmThreads", { handle: (GG.account.get()||{}).handle || "" }); };
  GG.dmDirectory = function (){ return GG.apiGetQ("dmDirectory", { handle: (GG.account.get()||{}).handle || "" }); };
  GG.dmUnread    = function (){ return GG.apiGetQ("dmUnread",  { handle: (GG.account.get()||{}).handle || "" }); };
  /* Everything a page needs to notice something happened, in the one request
     the nav poll was already making for the DM badge. Same cadence, same cost
     — the extra fields are a few Meta cells. */
  GG.whatsNew    = function (){ return GG.apiGetQ("whatsNew",  { handle: (GG.account.get()||{}).handle || "" }); };
  GG.dmSend      = function (to, body){ return GG.apiPost(authed({ action:"dmSend", to: to, body: body })); };
  GG.dmMarkRead  = function (other){ return GG.apiPost(authed({ action:"dmMarkRead", other: other })); };
  GG.dmDelete    = function (msgId){ return GG.apiPost(authed({ action:"dmDelete", msgId: msgId })); };
})();
