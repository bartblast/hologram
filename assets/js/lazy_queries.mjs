/* eslint-disable hologram/no-term-field-access -- data layer records, not terms */
"use strict";

import Batches from "./batches.mjs";
import Client from "./client.mjs";
import Clock from "./clock.mjs";
import ComponentRegistry from "./component_registry.mjs";
import LocalDatabase from "./local_database.mjs";
import QuerySpelling from "./query_spelling.mjs";
import Serializer from "./serializer.mjs";
import SyncStream from "./sync_stream.mjs";
import Tabs from "./tabs.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// The answers of a server, or of a proxy before it, that couldn't take a request just then: a
// request timeout, too many requests, and no such route, which a node running the app's older code
// can answer while a rolling deploy replaces it.
const BUSY_STATUSES = new Set([404, 408, 429]);

// The answer to a request too big to take.
const TOO_BIG_STATUS = 413;

// The most levels of arrays and objects the arguments of a query nest that go to the server and
// to other tabs as parsed JSON. Deeper ones go as their text, since the native walks of a parsed
// value, JSON.stringify and the structured clone of a message, overflow the stack on them.
const MAX_PARSED_ARGS_NESTING = 1_000;

// What this tab asks of its sync session: the lazy queries it keeps open, kept subscribed, and the
// rows of lazy types it holds, presented for the session to verify.
//
// A tab keeps open the queries on screen and the last ones its page showed before (see
// RECENT_LIMIT), so flipping back to one of those answers at once. A page leaves none of its own
// behind.
//
// The tabs of a group share the session of the one that leads (see Tabs). A tab that follows tells
// the leader what it keeps open and hands over the rows its pages carried, and the leader asks for
// what any tab of the group keeps open and passes the answers on. So a query several tabs keep open
// is one subscription, closed once none of them does.
//
// A session is asked by a POST that names its token, and answers over the stream (see
// SyncStream.receiveQuery). What to ask is worked out when a POST is made, from what is open and
// what the session was asked before, so a query opened and closed again between two POSTs costs
// nothing, and a POST that failed is made again from what is open by then. A session that has
// not filled its client yet keeps what it is asked until it has. One that ended drops it, and the
// next one is asked for everything again.
export default class LazyQueries {
  // The most rows one POST presents. The session keeps what it is asked in memory until it runs it,
  // up to a limit, so a page of rows goes out only once the one before it was answered.
  static PAGE_SIZE = 2000;

  // The longest releases and subscribes one POST carries, together, as they are spelled. The server
  // refuses a body of more than 1,000,000 bytes, counted in its own format, which can take a few
  // times the characters of a spelling and has the page of rows beside it. A longer one goes alone.
  static MAX_LENGTH = 200_000;

  // The longest query a tab asks for, as it is spelled. The server takes no longer body (see
  // Hologram.Sync.Request.max_body_size/0), and no body near it either: 1,000,000 bytes is the limit
  // in its own format, and a spelling takes at most 6 characters a byte of that. One over that limit
  // but not this long is sent, and refused by the server.
  static MAX_QUERY_LENGTH = 8_000_000;

  // The most failed POSTs the next one names. The ones that failed first are left out: they were made
  // minutes before. The server takes no more (see Hologram.Sync.Request).
  static MAX_REPLACED = 100;

  // The most queries a tab keeps open that its page no longer shows. Each is read again by the
  // session as its rows change, and a few filters or sort orders are what a person flips between.
  static RECENT_LIMIT = 10;

  // How long a POST that got no answer waits to be made again.
  static RETRY_DELAY_MS = 2000;

  // The keys the session answered since it was asked to open them, or, in a tab that follows, the
  // keys the group passed an answer on for.
  static #answered = new Set();

  // The page of rows that went out and the session hasn't answered, or null.
  static #awaited = null;

  // Whether rows may have been carried that the session wasn't asked about.
  static #carriedDue = false;

  // Whether a session serves the group this tab follows.
  static #groupServed = false;

  // The POSTs that failed since the last one the session took, by their numbers, up to MAX_REPLACED.
  // Each may reach the session yet, later than the one made in its place, so that one names them all
  // and the session drops those.
  static #failed = [];

  // The number of the next POST. It only goes up for as long as the tab lives, whatever session is
  // asked, since a session takes a request with a lower number to be an earlier one.
  static #number = 1;

  // Whether the session refused a page of rows. It would refuse the rows again, so the ones carried
  // go out again only once more were.
  static #isHoldRefused = false;

  // Whether the page that showed what is on screen was left, and the next page's render hasn't
  // finished yet.
  static #isPageLeft = false;

  // The tab leading the group this tab follows, as it last said (see Tabs.postState), or null.
  static #leader = null;

  // The keys the session refused for having too many open.
  static #limited = new Set();

  // What the other tabs of the group this tab leads keep open, by tab, each by key with what a
  // subscribe names it by, as #shown has it.
  static #others = new Map();

  // The rows another tab of the group holds as a page carried them, and this tab vouched for by an
  // earlier session, keyed "<type> <id>": told to that tab once this session vouched for them.
  static #owed = new Set();

  // The pages of rows still to be presented, each a list of [type, id].
  static #pages = [];

  // The queries this tab's page showed before and keeps open, as #shown is, the ones that left the
  // screen longest ago first.
  static #recent = new Map();

  // What the session refused over the code a tab runs: by key, the ways of asking it refused (see
  // #askedAs). Tabs of different builds can ask one query in different ways.
  static #refused = new Map();

  static #retryTimer = null;

  // The POSTs the session took that closed queries, since it started.
  static #releases = 0;

  // The keys the session was asked to open and not to close, each with the way it was asked (see
  // #askedAs) and the #releases of then, as {askedAs, releases}.
  static #sent = new Map();

  static #sending = false;

  // The queries on this tab's screen, by key, each with what a subscribe names it by: {args, field,
  // module, size, spelledArgs}, with the arguments' serialized text as spelledArgs and parsed as
  // args, null args for ones nested too deep (see MAX_PARSED_ARGS_NESTING), and both null for ones
  // that can't be sent. With it the query's term, the window it reads (see #windowOf), and the cids
  // of the components that showed it last.
  static #shown = new Map();

  // The derived fields told to have a query too big to send, as "<module> <field>": a key holds the
  // arguments, so one per key would keep every big one.
  static #toldTooBig = new Set();

  // The token of the session serving this tab, or null while none is known to.
  static #token = null;

  // The keys a page carried whose render hasn't finished yet.
  static #unshown = new Set();

  // The rows held when the session started that it wasn't presented or didn't answer about yet, keyed
  // "<type> <id>".
  static #unverified = new Set();

  // The keys to ask about again: the ones a POST that failed named, so the session may have them
  // open or not, and the ones it has open whose answers were dropped as they were closed.
  static #unsure = new Set();

  // Made public to make tests easier
  static reset() {
    $.disconnected();

    $.#answered = new Set();
    $.#carriedDue = false;
    $.#groupServed = false;
    $.#isPageLeft = false;
    $.#leader = null;
    $.#number = 1;
    $.#others = new Map();
    $.#owed = new Set();
    $.#pages = [];
    $.#recent = new Map();
    $.#shown = new Map();
    $.#toldTooBig = new Set();
    $.#unshown = new Set();
    $.#unverified = new Set();
    $.#forget();
  }

  // Called when the stream closes, and its session with it: the next stream has another. The stream
  // of a tab that follows serves it no session, so what it was told of the group's stands.
  static disconnected() {
    clearTimeout($.#retryTimer);

    if (Tabs.leader || $.#token !== null) {
      $.#answered = new Set();
    }

    if (Tabs.leader && $.#token !== null) {
      Tabs.post({kind: "session", served: false});
    }

    $.#awaited = null;
    $.#retryTimer = null;
    $.#sending = false;
    $.#token = null;
  }

  // A session with the given token serves this tab now, and knows of nothing it was asked before.
  // What the other tabs of the group keep open, this tab still knows.
  static started(token) {
    $.disconnected();
    $.#forget();

    $.#token = token;

    Tabs.post({kind: "session", served: true});

    $.presentAll();
  }

  // The terms of the queries this tab keeps open that its page no longer shows, as [key, term].
  static recentTerms() {
    return [...$.#recent].map(([key, {term}]) => [key, term]);
  }

  // Whether a session serves this tab, its own or the one of the group it follows.
  static isServed() {
    return Tabs.leader ? $.#token !== null : $.#groupServed;
  }

  // The tab leading the group this tab follows said which one it is, and whether a session serves
  // it. A tab that just took the lead knows nothing of what this one keeps open, so it is told.
  static follow({served, tab}) {
    if (tab === $.#leader) {
      return;
    }

    $.#leader = tab;

    $.groupSession(served);
    $.#tellLeader(true);
  }

  // Whether a session serves the group this tab follows from now on. One that starts knows of
  // nothing the one before it was asked.
  static groupSession(served) {
    $.#answered = new Set();
    $.#groupServed = served;

    if (served) {
      $.#forget();
    }
  }

  // This tab left its group, where it led or followed. What the tabs it led kept open is theirs, and
  // what a group it followed passed on is kept current no more.
  static leftGroup(led) {
    if (!led) {
      $.#answered = new Set();
    }

    $.#groupServed = false;
    $.#leader = null;
    $.#owed = new Set();

    for (const tab of [...$.#others.keys()]) {
      $.tabGone(tab);
    }
  }

  // Takes what another tab of the group this tab leads keeps open now, as [key, {args, field, module,
  // size}], and the rows its pages carried, as LocalDatabase.records gives them. A key it didn't
  // keep open before that the session answered already is answered from here, and any when the tab
  // asks anew. A row that the session keeps current already is handed back as it stands. The given
  // rebuild seq is that of the place the tab held, 0 for none, and `landed` are its marks on the rows
  // (see Batches.landedOn). Answers whether the tab is a new one.
  static takeTab(
    tab,
    queries,
    records,
    anew = false,
    rebuildSeq = 0,
    landed = [],
  ) {
    const before = $.#others.get(tab);

    const after = new Map(
      queries.map(([key, query]) => [key, $.#withSpelledArgs(query)]),
    );

    $.#others.set(tab, after);

    for (const [key, query] of after) {
      const held = before?.get(key);

      if (!held || $.#askedAs(held) !== $.#askedAs(query)) {
        $.#askAgain(key, query);
      }

      if (anew || !before?.has(key)) {
        $.#tellAnswer(key);
      }
    }

    $.#takeRows(records, rebuildSeq, landed);
    $.#closeLeft(before ?? new Map());
    $.#send();

    return before === undefined;
  }

  // Takes the rows the session found this client may read, as the tab leading the group holds them.
  // A row the group kept current in this tab already stays as it is. `landed` are that tab's marks on
  // the rows, taken once the marks of the copies replaced here are gone (see
  // LocalDatabase.forgetPageCopy).
  static takeHeldRecords(records, landed) {
    const filed = [];
    const taken = new Set();

    for (const record of LocalDatabase.ownRecords(records)) {
      const {id, type} = record;

      if (
        record.row !== null &&
        (LocalDatabase.baseRow(type, id) === null ||
          LocalDatabase.isCarried(type, id))
      ) {
        // Before it's filed, since its log seq is of a copy the session checked rather than a page's
        // (see LocalDatabase.noteLogSeq).
        LocalDatabase.unmarkCarried(type, id);
        $.#fileRecord(record, true);
        filed.push(record);
        taken.add(`${type} ${id}`);
      }
    }

    LocalDatabase.workOutHeldRecordInverses(filed);
    Batches.takeLandedOn(taken, landed);
  }

  // Another tab of the group this tab leads closed, or left the group.
  static tabGone(tab) {
    const before = $.#others.get(tab);

    if (before !== undefined) {
      $.#others.delete(tab);
      $.#closeLeft(before);
      $.#send();
    }
  }

  // Presents every row of a lazy type this tab holds to the session, if one serves it. The rows the
  // open queries were answered with go first, so that they are known to the session by the time it
  // reads those queries, and aren't sent again.
  static presentAll() {
    if ($.#token === null) {
      return;
    }

    const shownIds = new Set();

    for (const key of $.#openKeys()) {
      for (const id of LocalDatabase.queryRootIds(key) ?? []) {
        shownIds.add(id);
      }
    }

    const rows = LocalDatabase.lazyRows();

    $.#carriedDue = false;
    $.#unverified = new Set(rows.map(([type, id]) => `${type} ${id}`));

    $.#pages = $.#paged([
      ...rows.filter(([_type, id]) => shownIds.has(id)),
      ...rows.filter(([_type, id]) => !shownIds.has(id)),
    ]);

    $.#send();
  }

  // Closes the queries this tab keeps open that its page no longer shows. Once that page was left,
  // the next page's render does, since that page can show some of them.
  static closeRecent() {
    if (!$.#isPageLeft) {
      $.#closeRecent([...$.#recent.keys()]);
    }
  }

  // The session refused the given query. One this tab's page no longer shows isn't kept open: shown
  // again, it is asked for anew, as a query on screen is.
  static closeRefused(key) {
    $.#closeRecent([key]);
  }

  // The page on screen was left, for one whose render is the next to finish. That render closes what
  // the page left kept open and the new one doesn't show (see show).
  static pageLeft() {
    $.#isPageLeft = true;
  }

  // The rows of lazy types still carried are presented once the next render finishes.
  static presentCarried() {
    $.#carriedDue = true;
  }

  // A page's render on the server answered the lazy queries with the given keys, and brought rows in.
  // Once the page's own render finishes, which is the next to (see SyncStream.scheduleRender), the
  // answers it doesn't show are as good as left, and the rows of lazy types are presented.
  static pageCarried(keys) {
    for (const key of keys) {
      $.#unshown.add(key);
    }

    $.#carriedDue = true;
  }

  // The session answered a page of rows, with the ones it found this client may read, as type -> ids.
  // A page presented twice is answered twice, so the answer can be about a page before the awaited
  // one, whose rows still wait for theirs.
  static held(idsByType) {
    for (const [type, ids] of Object.entries(idsByType)) {
      for (const id of ids) {
        $.verified(type, id);
      }
    }

    for (const [type, id] of $.#awaited ?? []) {
      if (LocalDatabase.baseRow(type, id) === null) {
        $.verified(type, id);
      }
    }

    $.#awaited = null;

    $.#send();
  }

  // Whether this tab keeps the given lazy query open, or a tab of the group it leads does, so its
  // answers are taken.
  static isOpen(key) {
    return $.#isOwn(key) || $.isShared(key);
  }

  // Whether another tab of the group holds the given row as a page carried it, and waits to be told
  // of it (see #owed).
  static isOwed(type, id) {
    return $.#owed.has(`${type} ${id}`);
  }

  // Whether another tab of the group this tab leads keeps the given lazy query open.
  static isShared(key) {
    return [...$.#others.values()].some((queries) => queries.has(key));
  }

  // Whether the given lazy query is on this tab's screen.
  static isShown(key) {
    return $.#shown.has(key);
  }

  // Whether the session keeps the given lazy query's answer current, so an answer a page's render
  // gives it can only be the older of the two.
  static keepsCurrent(key) {
    return (
      $.#answered.has(key) &&
      (Tabs.leader ? $.#sent.has(key) : $.#isOwn(key)) &&
      (LocalDatabase.queryState(key) === "ready" ||
        LocalDatabase.liveCount(key) !== null)
    );
  }

  // The session answered the given query. One on screen covers the shorter windows of it kept open.
  static answered(key) {
    $.#answered.add(key);
    $.#limited.delete(key);
    $.#refused.delete(key);

    // Once the page was left, the next page's render closes them, since that page can show some.
    if ($.isShown(key) && !$.#isPageLeft) {
      $.#closeRecent(
        [...$.#recent.keys()].filter((recentKey) =>
          $.#covers($.#shown.get(key), $.#recent.get(recentKey)),
        ),
      );
    }
  }

  // The way the session was asked to open the given query (see #askedAs), or null.
  static askedAs(key) {
    return $.#sent.get(key)?.askedAs ?? null;
  }

  // The session refused the given query for the given reason, asked in the given ways. One refused
  // for having too many open is asked for again once another was closed, which can be before the
  // refusal comes. One refused over the code a tab runs is asked for in the way of another tab, which
  // can run another build. Answers whether no way is left, until one comes.
  static refused(key, reason, ways) {
    $.#answered.delete(key);

    if (reason === "limit") {
      $.#limited.add(key);

      if ($.#sent.get(key)?.releases < $.#releases) {
        $.#retryLimited();
        $.#send();
      }

      return true;
    }

    if (!$.#refused.has(key)) {
      $.#refused.set(key, new Set());
    }

    for (const askedAs of ways) {
      $.#refused.get(key).add(askedAs);
    }

    if ($.#queryToAsk(key) === null) {
      return true;
    }

    $.#sent.delete(key);
    $.#send();

    return false;
  }

  // The ways of asking the given query the session refused, or null while one is left to try.
  static refusedWays(key) {
    return $.#refused.has(key) && $.#queryToAsk(key) === null
      ? [...$.#refused.get(key)]
      : null;
  }

  // The session vouched for the given row, in its answer about a page of rows or by sending the row,
  // so no tab waits for its word of it any more.
  static verified(type, id) {
    $.#owed.delete(`${type} ${id}`);
    $.#unverified.delete(`${type} ${id}`);
  }

  // Takes the lazy queries the render that just finished showed, as key -> {args, cids, field,
  // module, term}, with the args boxed. One that left the screen stays open among the page's recent
  // ones (see #recentOf). The answer of one closed goes, since nothing keeps it current from here on.
  // One another field shows than before is asked in that field's way from here on.
  static show(shown) {
    const before = new Map([...$.#recent, ...$.#shown]);
    const shownBefore = $.#shown;

    let asksAnew = false;

    $.#shown = new Map();

    for (const [key, query] of shown) {
      const held = before.get(key);
      const isSameField =
        held?.field === query.field && held?.module === query.module;

      $.#shown.set(key, {
        ...(isSameField ? held : $.#spelled(key, query)),
        cids: query.cids,
      });

      if (!isSameField) {
        asksAnew = true;
      }

      if (!isSameField || !shownBefore.has(key)) {
        $.#askAgain(key, $.#shown.get(key));
      }
    }

    $.#recent = $.#isPageLeft ? new Map() : $.#recentOf(before);
    $.#isPageLeft = false;

    const changed =
      asksAnew || [...before.keys()].some((key) => !$.#isOwn(key));

    $.#closeLeft(before);

    for (const key of $.#unshown) {
      if (!$.isOpen(key)) {
        LocalDatabase.dropQuery(key);
      }
    }

    $.#unshown = new Set();

    if (!Tabs.leader && (changed || $.#carriedDue)) {
      $.#tellLeader();
    }

    $.#send();
  }

  // The given query came on a screen that didn't show it, or not in this way, so a refusal
  // of it is asked about again, which tells that tab of one that stands. The other ways of asking it
  // stay refused.
  static #askAgain(key, query) {
    const wasLimited = $.#limited.delete(key);

    if (wasLimited || $.#refused.has(key)) {
      $.#sent.delete(key);
    }

    $.#refused.get(key)?.delete($.#askedAs(query));
  }

  // What tells one way of asking a query from another, as JSON.stringify writes [module, field,
  // args], with no walk of the arguments.
  static #askedAs({field, module, spelledArgs}) {
    return `[${JSON.stringify(module)},${JSON.stringify(field)},${spelledArgs}]`;
  }

  // Closes the ones of the given queries that no tab keeps open any more. The answer of one a page
  // carried whose render hasn't finished yet stays for that render (see show).
  static #closeLeft(queries) {
    for (const key of queries.keys()) {
      if ($.isOpen(key)) {
        // The tab whose way of asking it was next can be the one that went. Asked in the refused ones
        // again, it is refused for good.
        if (!$.#sent.has(key) && $.#queryToAsk(key) === null) {
          $.#refused.delete(key);
        }

        continue;
      }

      $.#answered.delete(key);
      $.#limited.delete(key);
      $.#refused.delete(key);

      // Opened again before the session closed it, it is asked for again, since its answer is gone.
      if ($.#sent.delete(key)) {
        $.#unsure.add(key);
      }

      if (!$.#unshown.has(key)) {
        LocalDatabase.dropQuery(key);
      }
    }
  }

  // Closes the given ones of the queries this tab keeps open that its page no longer shows.
  static #closeRecent(keys) {
    const closed = new Map();

    for (const key of keys) {
      if ($.#recent.has(key)) {
        closed.set(key, $.#recent.get(key));
        $.#recent.delete(key);
      }
    }

    if (closed.size === 0) {
      return;
    }

    $.#closeLeft(closed);

    if (!Tabs.leader) {
      $.#tellLeader();
    }

    $.#send();
  }

  // Whether the first of the given queries reads the second one's rows among its own, being the same
  // query with a longer window.
  static #covers(longer, shorter) {
    return (
      longer.window !== null &&
      shorter.window !== null &&
      longer.window.query === shorter.window.query &&
      longer.window.take > shorter.window.take
    );
  }

  // Files a row as another tab of the group holds it. `movesInverses` is for one the stream vouched for
  // there (see LocalDatabase.replaceFacts), whose pairs also start the inverse set of a held row that has
  // none, as the ones the stream tells do.
  static #fileRecord({facts, id, logSeq, row, type, waiting}, movesInverses) {
    // Its revisions are seen, as a frame's are (see Deltas): the next stamp this tab hands out has to
    // be above them.
    for (const revision of Object.values(row["$revisions"] ?? {})) {
      Clock.observe(revision);
    }

    LocalDatabase.putStored(type, row, waiting);

    for (const [relationship, targetIds] of Object.entries(facts)) {
      LocalDatabase.replaceFacts(type, relationship, id, targetIds, {
        movesInverses,
        startsInverseOf: movesInverses
          ? (targetType, targetId) =>
              LocalDatabase.baseRow(targetType, targetId) !== null
          : null,
      });
    }

    LocalDatabase.noteFiledLogSeq(type, id, logSeq, facts);
  }

  // Forgets what a session was asked and answered.
  static #forget() {
    $.#failed = [];
    $.#isHoldRefused = false;
    $.#limited = new Set();
    $.#refused = new Map();
    $.#releases = 0;
    $.#sent = new Map();
    $.#unsure = new Set();
  }

  // The given rows as a hold spells them: label -> a list of [id, seq].
  static #holdRows(page) {
    const rows = {};

    for (const [type, id] of page) {
      rows[type] ??= [];
      rows[type].push([id, LocalDatabase.presentedSeq(type, id)]);
    }

    return rows;
  }

  // Whether the given JSON text nests arrays and objects more than MAX_PARSED_ARGS_NESTING levels.
  static #isNestedDeep(text) {
    let depth = 0;

    for (let index = 0; index < text.length; ++index) {
      switch (text.charCodeAt(index)) {
        // A quote, whose string is skipped up to its closing quote, past each escaped character.
        case 34:
          while (++index < text.length && text.charCodeAt(index) !== 34) {
            if (text.charCodeAt(index) === 92) ++index;
          }

          break;

        // [ and {
        case 91:
        case 123:
          if (++depth > MAX_PARSED_ARGS_NESTING) return true;
          break;

        // ] and }
        case 93:
        case 125:
          --depth;
          break;
      }
    }

    return false;
  }

  // Whether this tab itself keeps the given lazy query open.
  static #isOwn(key) {
    return $.#shown.has(key) || $.#recent.has(key);
  }

  // The keys any tab this one asks for keeps open, the ones on this tab's screen first.
  static #openKeys() {
    return new Set(
      [$.#shown, $.#recent, ...$.#others.values()].flatMap((queries) => [
        ...queries.keys(),
      ]),
    );
  }

  static #paged(rows) {
    const pages = [];

    for (let start = 0; start < rows.length; start += $.PAGE_SIZE) {
      pages.push(rows.slice(start, start + $.PAGE_SIZE));
    }

    return pages;
  }

  // What to ask the session to open the given query by: the first way a tab keeping it open asks it
  // in that can be sent and wasn't refused, or null for none.
  static #queryToAsk(key) {
    const refused = $.#refused.get(key);

    const queries = [$.#shown, $.#recent, ...$.#others.values()].flatMap(
      (open) => (open.has(key) ? [open.get(key)] : []),
    );

    return (
      queries.find(
        (query) =>
          query.spelledArgs !== null && !refused?.has($.#askedAs(query)),
      ) ?? null
    );
  }

  // Whether a component that showed the given query last is still on the page. One with no cid can't
  // be told, so it counts as gone.
  static #isComponentOnPage({cids}) {
    return [...cids].some(
      (cid) => cid !== null && ComponentRegistry.isDerivedCurrent(cid),
    );
  }

  // The ones of the given queries, which the page showed, that stay open now that others are on
  // screen. Only one with an answer, since another has nothing to show at once, and not one a query
  // on screen answers more of. At most RECENT_LIMIT: over it, the ones whose component left the page
  // go first, so the queries of a list's rows don't push out the list's own, and then the ones shown
  // the longest ago.
  static #recentOf(queries) {
    const answered = [...$.#shown].filter(([key]) =>
      LocalDatabase.isQueryAnswered(key),
    );

    const recent = [...queries].filter(
      ([key, query]) =>
        !$.#shown.has(key) &&
        query.spelledArgs !== null &&
        (LocalDatabase.isQueryAnswered(key) ||
          LocalDatabase.liveCount(key) !== null) &&
        !answered.some(([_key, longer]) => $.#covers(longer, query)),
    );

    const closing = [
      ...recent.filter(([_key, query]) => !$.#isComponentOnPage(query)),
      ...recent.filter(([_key, query]) => $.#isComponentOnPage(query)),
    ].slice(0, Math.max(recent.length - $.RECENT_LIMIT, 0));

    return new Map(recent.filter((entry) => !closing.includes(entry)));
  }

  static async #send() {
    if (
      !Tabs.leader ||
      $.#token === null ||
      $.#sending ||
      $.#retryTimer !== null
    ) {
      return;
    }

    const request = $.#takeRequest();

    if (request === null) {
      return;
    }

    const number = $.#number;
    const token = $.#token;

    $.#number += 1;
    $.#sending = true;

    const status = await Client.sendSyncOps(
      token,
      {number, replaces: $.#failed},
      request.ops,
    );

    // Another session serves this tab, or none does: it is asked for everything when it starts.
    if (token !== $.#token) {
      return;
    }

    $.#sending = false;

    if (status === null || status >= 500 || BUSY_STATUSES.has(status)) {
      $.#takeBack(request);

      $.#failed = [...$.#failed, number].slice(-$.MAX_REPLACED);

      $.#retryTimer = setTimeout(() => {
        $.#retryTimer = null;
        $.#send();
      }, $.RETRY_DELAY_MS);

      return;
    }

    if (status >= 400) {
      // Asked again it would be refused again, and nothing will answer the page it presented. The
      // session heard nothing of it, so the next one names the failed ones again.
      if (request.page !== null) {
        $.#awaited = null;
        $.#isHoldRefused = true;
      }

      if (status === TOO_BIG_STATUS) {
        for (const query of request.subscribed.values()) {
          $.#tellTooBig(query);
        }
      }
    } else {
      $.#failed = [];

      if (request.released.length > 0) {
        $.#releases += 1;
        $.#retryLimited();
      }
    }

    $.#send();
  }

  // The queries refused for having too many open can be asked for again.
  static #retryLimited() {
    for (const key of $.#limited) {
      $.#sent.delete(key);
    }

    $.#limited = new Set();
  }

  // What a subscribe names the given query by. Arguments that can't be sent leave the query not
  // ready. They mustn't end the render that showed it.
  static #spelled(key, {args, field, module, term}) {
    try {
      const spelledArgs = Serializer.serialize(Type.list(args), "server");
      const size =
        spelledArgs.length + key.length + module.length + field.length;

      if (size > $.MAX_QUERY_LENGTH) {
        $.#tellTooBig({field, module});

        return $.#unsent({field, module, term});
      }

      return {
        args: $.#isNestedDeep(spelledArgs) ? null : JSON.parse(spelledArgs),
        field,
        module,
        size,
        spelledArgs,
        term,
        window: $.#windowOf(term),
      };
    } catch (error) {
      console.error(
        `Hologram: the arguments of the derived field ${field} in ${module} can't be sent to the server`,
        error,
      );

      return $.#unsent({field, module, term});
    }
  }

  // Undoes what the request recorded, whose POST may have reached the session or not. An open key
  // is asked for again, which the session answers again, and a closed one is closed again,
  // which it takes for nothing when it isn't open. Of the page, only the rows the session didn't
  // vouch for by now are presented again.
  static #takeBack({page, released, subscribed}) {
    if (page !== null) {
      $.#awaited = null;

      $.#pages.unshift(
        page.filter(
          ([type, id]) =>
            $.#unverified.has(`${type} ${id}`) ||
            LocalDatabase.isCarried(type, id),
        ),
      );
    }

    for (const key of [...released, ...subscribed.keys()]) {
      $.#sent.delete(key);
      $.#unsure.add(key);
    }
  }

  // The next page of rows to present, or null when there is none or the one before it wasn't
  // answered yet. The rows pages of the app carried since are among them, whenever anything else is
  // asked too, so the rows a query reads are known to the session first. Not once it refused some:
  // a query too long to go with them would never go out.
  static #takePage(asksMore) {
    if ($.#awaited !== null) {
      return null;
    }

    let page = $.#takeQueuedPage();

    if (page === null && ($.#carriedDue || (asksMore && !$.#isHoldRefused))) {
      $.#carriedDue = false;
      $.#pages = $.#paged(LocalDatabase.carriedLazyRows());
      page = $.#takeQueuedPage();
    }

    $.#awaited = page;

    return page;
  }

  // The next page in the queue with rows this tab still holds, or null when there is none.
  static #takeQueuedPage() {
    while ($.#pages.length > 0) {
      const page = $.#pages
        .shift()
        .filter(([type, id]) => LocalDatabase.baseRow(type, id) !== null);

      if (page.length > 0) {
        return page;
      }
    }

    return null;
  }

  // What to ask of the session next, or null for nothing, recorded as asked.
  static #takeRequest() {
    const closing = [...$.#unsure].filter((key) => !$.isOpen(key));

    const wanted = [...$.#openKeys()]
      .filter((key) => !$.#sent.has(key))
      .map((key) => [key, $.#queryToAsk(key)])
      .filter(([_key, query]) => query !== null);

    const page = $.#takePage(closing.length > 0 || wanted.length > 0);
    const ops = page === null ? [] : [["hold", $.#holdRows(page)]];

    const released = [];
    const subscribed = new Map();
    let length = 0;

    for (const key of closing) {
      length += key.length;

      if (length > $.MAX_LENGTH && ops.length > 0) {
        break;
      }

      $.#unsure.delete(key);
      released.push(key);
      ops.push(["release", key]);
    }

    for (const [key, query] of wanted) {
      const {args, field, module, size, spelledArgs} = query;

      length += size;

      if (length > $.MAX_LENGTH && ops.length > 0) {
        break;
      }

      $.#sent.set(key, {
        askedAs: $.#askedAs(query),
        releases: $.#releases,
      });

      $.#unsure.delete(key);
      subscribed.set(key, query);
      ops.push([
        "subscribe",
        key,
        module,
        field,
        args ?? Utils.rawJson(spelledArgs),
      ]);
    }

    return ops.length === 0 ? null : {ops, page, released, subscribed};
  }

  // Files the rows another tab's pages carried, so that the session is presented them with this
  // tab's own. A row held here already stays as it is. One the session keeps current is handed back,
  // since nothing else would tell it to that tab: the session knows the client to hold it. One an
  // earlier session vouched for can be older than that tab's, so it waits for this one's word.
  //
  // A tab of an earlier rebuild than this one's (see LocalDatabase.rebuildSeqOf) can have sent them
  // before it heard of the rebuild, and with no place here the fill under way can be one. So they
  // are presented with no number, as the ones that tab marked refilled are.
  static #takeRows(records, rebuildSeq, landed) {
    const current = [];
    const filed = [];
    const taken = new Set();

    const isBehind =
      SyncStream.syncCursor === null ||
      rebuildSeq < LocalDatabase.rebuildSeqOf(SyncStream.syncCursor);

    for (const record of LocalDatabase.ownRecords(records)) {
      const {id, type} = record;

      if (!LocalDatabase.isLazyType(type)) {
        continue;
      }

      if (LocalDatabase.baseRow(type, id) === null) {
        // Without its log seq, since that tab can hold another digest of the sync tokens than this
        // one. The session's answer about the row brings one, or else the next frame that puts it.
        $.#fileRecord(Object.assign({}, record, {logSeq: null}), false);
        LocalDatabase.markCarried(type, id);
        filed.push(record);
        taken.add(`${type} ${id}`);

        if (record.refilled || isBehind) {
          LocalDatabase.markRefilled(type, id);
        }

        $.#carriedDue = true;
      } else if (LocalDatabase.isCarried(type, id)) {
        // The row held can be the one that tab handed over before it marked it.
        if (record.refilled) {
          LocalDatabase.markRefilled(type, id);
        }
      } else {
        const rowKey = `${type} ${id}`;

        if ($.#token === null || $.#unverified.has(rowKey)) {
          $.#owed.add(rowKey);
        } else {
          current.push(rowKey);
        }
      }
    }

    LocalDatabase.workOutRecordInverses(filed);
    Batches.takeLandedOn(taken, landed, {carried: true});

    if (current.length > 0) {
      Tabs.post({
        ids: {},
        kind: "held",
        landed: Batches.landedOn(current),
        links: {},
        records: LocalDatabase.records(current),
      });
    }
  }

  // Passes on the answer the session gave the given query, if it did, to a tab that opened it.
  static #tellAnswer(key) {
    if ($.#token === null || !$.#answered.has(key)) {
      return;
    }

    const n = LocalDatabase.liveCount(key);

    if (n !== null) {
      Tabs.post({frame: {key, n, scope: "count"}, kind: "query"});
    } else if (LocalDatabase.queryState(key) === "ready") {
      Tabs.post({
        frame: {
          applied_seq: LocalDatabase.queryAppliedSeq(key),
          ids: LocalDatabase.queryRootIds(key),
          key,
          scope: "ready",
        },
        kind: "query",
      });
    }
  }

  // Tells the tab leading the group what this tab keeps open, and hands it the rows its pages carried
  // that the session wasn't asked about. A leader told anew gives its answers again.
  static #tellLeader(anew = false) {
    $.#carriedDue = false;

    const rowKeys = LocalDatabase.carriedLazyRows().map(
      ([type, id]) => `${type} ${id}`,
    );

    Tabs.postShown(
      [...$.#shown, ...$.#recent]
        .filter(([_key, query]) => query.spelledArgs !== null)
        .map(([key, {args, field, module, size, spelledArgs}]) => [
          key,
          args === null
            ? {args, field, module, size, spelledArgs}
            : {args, field, module, size},
        ]),
      LocalDatabase.records(rowKeys).map((record) => ({
        ...record,
        refilled: LocalDatabase.isRefilled(record.type, record.id),
      })),
      anew,
      Batches.landedOn(rowKeys),
    );
  }

  // Tells in the console, once per derived field, that a query of it is too big to send, which
  // otherwise only shows as one that never gets ready.
  static #tellTooBig({field, module}) {
    const name = `${module} ${field}`;

    if (!$.#toldTooBig.has(name)) {
      $.#toldTooBig.add(name);

      console.error(
        `Hologram: the server can't answer the derived field ${field} in ${module}, because its arguments are too big to send`,
      );
    }
  }

  // What a subscribe names a query whose arguments can't be sent by.
  static #unsent({field, module, term}) {
    return {
      args: null,
      field,
      module,
      size: 0,
      spelledArgs: null,
      term,
      window: null,
    };
  }

  // The window the given term reads a set of rows by, as {query, take}: the spelling of the query
  // with no end to its window, which tells one query's windows from another's, and how many rows the
  // window takes. Null for a term that reads no set.
  static #windowOf(term) {
    return term.cardinality === "set"
      ? {
          query: QuerySpelling.spell({...term, take: null}),
          take: term.take === null ? Infinity : Number(term.take),
        }
      : null;
  }

  // The given query another tab keeps open, as a message has it, with the text of its arguments.
  // One of a tab of an earlier build, or with arguments nested no deeper than
  // MAX_PARSED_ARGS_NESTING, comes with only the parsed ones.
  static #withSpelledArgs(query) {
    if (query.spelledArgs !== undefined) {
      return query;
    }

    const spelledArgs = query.args === null ? null : JSON.stringify(query.args);

    return {...query, spelledArgs};
  }
}

const $ = LazyQueries;
