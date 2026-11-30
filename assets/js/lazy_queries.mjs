"use strict";

import Client from "./client.mjs";
import Clock from "./clock.mjs";
import LocalDatabase from "./local_database.mjs";
import Serializer from "./serializer.mjs";
import Tabs from "./tabs.mjs";
import Type from "./type.mjs";

// The answers of a server, or of a proxy before it, that couldn't take a request just then: a
// request timeout and too many requests.
const BUSY_STATUSES = new Set([408, 429]);

// What this tab asks of its sync session: the lazy queries on screen, kept subscribed, and the rows
// of lazy types it holds, presented for the session to verify.
//
// The tabs of a group share the session of the one that leads (see Tabs). A tab that follows tells
// the leader what it shows and hands over the rows its pages carried, and the leader asks for what
// any tab of the group shows and passes the answers on. So a query several tabs show is one
// subscription, closed once none of them shows it.
//
// A session is asked by a POST that names its token, and answers over the stream (see
// SyncStream.receiveQuery). What to ask is worked out when a POST is made, from what is on screen
// and what the session was asked before, so a query shown and gone again between two POSTs costs
// nothing, and a POST that failed is made again from what is on screen by then. A session that has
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

  // The keys that left the screen while no session served the tab, and kept their answers.
  static #kept = new Set();

  // The tab leading the group this tab follows, as it last said (see Tabs.postState), or null.
  static #leader = null;

  // The keys the session refused for having too many open.
  static #limited = new Set();

  // What the other tabs of the group this tab leads show, by tab, each as #shown is.
  static #others = new Map();

  // The rows another tab of the group holds as a page carried them, and this tab vouched for by an
  // earlier session, keyed "<type> <id>": told to that tab once this session vouched for them.
  static #owed = new Set();

  // The pages of rows still to be presented, each a list of [type, id].
  static #pages = [];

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
  // module, size}, with null args for arguments that can't be sent.
  static #shown = new Map();

  // The token of the session serving this tab, or null while none is known to.
  static #token = null;

  // The keys a page carried whose render hasn't finished yet.
  static #unshown = new Set();

  // The rows held when the session started that it wasn't presented or didn't answer about yet, keyed
  // "<type> <id>".
  static #unverified = new Set();

  // The keys to ask about again: the ones a POST that failed named, so the session may have them
  // open or not, and the ones it has open whose answers were dropped as they left the screen.
  static #unsure = new Set();

  // Made public to make tests easier
  static reset() {
    $.disconnected();

    $.#answered = new Set();
    $.#carriedDue = false;
    $.#groupServed = false;
    $.#kept = new Set();
    $.#leader = null;
    $.#others = new Map();
    $.#owed = new Set();
    $.#pages = [];
    $.#shown = new Map();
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
  // What the other tabs of the group show, this tab still knows.
  static started(token) {
    $.disconnected();
    $.#startAfresh();

    $.#token = token;

    Tabs.post({kind: "session", served: true});

    $.presentAll();
  }

  // Whether a session serves this tab, its own or the one of the group it follows.
  static isServed() {
    return Tabs.leader ? $.#token !== null : $.#groupServed;
  }

  // The tab leading the group this tab follows said which one it is, and whether a session serves
  // it. A tab that just took the lead knows nothing of what this one shows, so it is told.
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
      $.#startAfresh();
    }
  }

  // This tab left its group, where it led or followed. What the tabs it led showed is theirs, and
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

  // Takes what another tab of the group this tab leads shows now, as [key, {args, field, module,
  // size}], and the rows its pages carried, as LocalDatabase.records gives them. A key it didn't
  // show before that the session answered already is answered from here, and any when the tab asks
  // anew. A row that the session keeps current already is handed back as it stands. Answers whether
  // the tab is a new one.
  static takeTab(tab, queries, records, anew = false) {
    const before = $.#others.get(tab);
    const after = new Map(queries);

    $.#others.set(tab, after);

    for (const [key, query] of after) {
      if (!before?.has(key)) {
        $.#askAgain(key, query);
      }

      if (anew || !before?.has(key)) {
        $.#tellAnswer(key);
      }
    }

    $.#takeRows(records);
    $.#closeLeft(before ?? new Map());
    $.#send();

    return before === undefined;
  }

  // Takes the rows the session found this client may read, as the tab leading the group holds them.
  // A row the group kept current in this tab already stays as it is.
  static takeHeldRecords(records) {
    for (const record of records) {
      const {id, type} = record;

      if (
        record.row !== null &&
        (LocalDatabase.baseRow(type, id) === null ||
          LocalDatabase.isCarried(type, id))
      ) {
        $.#fileRecord(record);
        LocalDatabase.unmarkCarried(type, id);
      }
    }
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
  // queries on screen answered with go first, so that they are known to the session by the time it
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

  // Whether the given lazy query is on screen here or in a tab of the group this tab leads, so its
  // answers are taken.
  static isOpen(key) {
    return $.isShown(key) || $.isShared(key);
  }

  // Whether another tab of the group holds the given row as a page carried it, and waits to be told
  // of it (see #owed).
  static isOwed(type, id) {
    return $.#owed.has(`${type} ${id}`);
  }

  // Whether another tab of the group this tab leads shows the given lazy query.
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
      (Tabs.leader ? $.#sent.has(key) : $.isShown(key)) &&
      (LocalDatabase.queryState(key) === "ready" ||
        LocalDatabase.liveCount(key) !== null)
    );
  }

  // The session answered the given query.
  static answered(key) {
    $.#answered.add(key);
    $.#limited.delete(key);
    $.#refused.delete(key);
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

  // Takes the lazy queries the render that just finished showed, as key -> {args, field, module},
  // with the args boxed. The answer of one that left the screen goes, since nothing keeps it current
  // from here on. Except for what a page's render answered in a tab no session serves, which is all
  // that tab has (see #keepsLeft).
  static show(shown) {
    const before = $.#shown;

    $.#shown = new Map();

    let changed = false;

    for (const [key, query] of shown) {
      $.#shown.set(key, before.get(key) ?? $.#spelled(key, query));

      if (!before.has(key)) {
        $.#askAgain(key, $.#shown.get(key));

        changed = true;
      }
    }

    changed ||= [...before.keys()].some((key) => !shown.has(key));

    $.#closeLeft(before);

    for (const key of $.#unshown) {
      if (!$.isOpen(key)) {
        $.#leave(key);
      }
    }

    $.#unshown = new Set();

    if (!Tabs.leader && (changed || $.#carriedDue)) {
      $.#tellLeader();
    }

    $.#send();
  }

  // The given query came on a screen that didn't show it, so a refusal of it is asked about again,
  // which tells that tab of one that stands. The other ways of asking it stay refused.
  static #askAgain(key, query) {
    const wasLimited = $.#limited.delete(key);

    if (wasLimited || $.#refused.has(key)) {
      $.#sent.delete(key);
    }

    $.#refused.get(key)?.delete($.#askedAs(query));
  }

  // What tells one way of asking a query from another.
  static #askedAs({args, field, module}) {
    return JSON.stringify([module, field, args]);
  }

  // Closes the ones of the given queries that no tab shows any more. The answer of one a page carried
  // whose render hasn't finished yet stays for that render (see show).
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

      // Shown again before it was closed, it is asked for again, since its answer is gone.
      if ($.#sent.delete(key)) {
        $.#unsure.add(key);
      }

      if (!$.#unshown.has(key)) {
        $.#leave(key);
      }
    }
  }

  // Files a row as another tab of the group holds it.
  static #fileRecord({facts, id, row, type, waiting}) {
    // Its revisions are seen, as a frame's are (see Deltas): the next stamp this tab hands out has to
    // be above them.
    for (const revision of Object.values(row["$revisions"] ?? {})) {
      Clock.observe(revision);
    }

    LocalDatabase.putStored(type, row, waiting);

    for (const [relationship, targetIds] of Object.entries(facts)) {
      LocalDatabase.replaceFacts(type, relationship, id, targetIds);
    }
  }

  // Forgets what a session was asked and answered.
  static #forget() {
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

  // Whether the answer to the given query, which left the screen, is kept: no session serves the tab
  // and the answer is a page's. A count's is that when none came over a stream, even when the query
  // isn't marked carried, as one a restored page brought isn't.
  static #keepsLeft(key) {
    return (
      !$.isServed() &&
      LocalDatabase.liveCount(key) === null &&
      [null, "carried"].includes(LocalDatabase.queryState(key))
    );
  }

  static #leave(key) {
    if ($.#keepsLeft(key)) {
      $.#kept.add(key);
    } else {
      LocalDatabase.dropQuery(key);
    }
  }

  // The keys any tab this one asks for shows, this tab's own first.
  static #openKeys() {
    const keys = new Set($.#shown.keys());

    for (const queries of $.#others.values()) {
      for (const key of queries.keys()) {
        keys.add(key);
      }
    }

    return keys;
  }

  static #paged(rows) {
    const pages = [];

    for (let start = 0; start < rows.length; start += $.PAGE_SIZE) {
      pages.push(rows.slice(start, start + $.PAGE_SIZE));
    }

    return pages;
  }

  // What to ask the session to open the given query by: the first way a tab showing it asks it in
  // that can be sent and wasn't refused, or null for none.
  static #queryToAsk(key) {
    const refused = $.#refused.get(key);

    const queries = [$.#shown, ...$.#others.values()].flatMap((shown) =>
      shown.has(key) ? [shown.get(key)] : [],
    );

    return (
      queries.find(
        (query) => query.args !== null && !refused?.has($.#askedAs(query)),
      ) ?? null
    );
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

    const token = $.#token;

    $.#sending = true;

    const status = await Client.sendSyncOps(token, request.ops);

    // Another session serves this tab, or none does: it is asked for everything when it starts.
    if (token !== $.#token) {
      return;
    }

    $.#sending = false;

    if (status === null || status >= 500 || BUSY_STATUSES.has(status)) {
      $.#takeBack(request);

      $.#retryTimer = setTimeout(() => {
        $.#retryTimer = null;
        $.#send();
      }, $.RETRY_DELAY_MS);

      return;
    }

    if (status >= 400) {
      // Asked again it would be refused again, and nothing will answer the page it presented.
      $.#awaited = request.page === null ? $.#awaited : null;
    } else if (request.released.length > 0) {
      $.#releases += 1;
      $.#retryLimited();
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
  static #spelled(key, {args, field, module}) {
    try {
      const spelledArgs = Serializer.serialize(Type.list(args), "server");

      return {
        args: JSON.parse(spelledArgs),
        field,
        module,
        size: spelledArgs.length + key.length + module.length + field.length,
      };
    } catch (error) {
      console.error(
        `Hologram: the arguments of the derived field ${field} in ${module} can't be sent to the server`,
        error,
      );

      return {args: null, field, module, size: 0};
    }
  }

  // Forgets what the session before was asked, as one starts that knows of none of it. The answers
  // kept while none served the tab go, since they can be old by now, unless they are on screen or of
  // a page whose render hasn't finished yet.
  static #startAfresh() {
    $.#forget();

    for (const key of $.#kept) {
      if (!$.isOpen(key) && !$.#unshown.has(key)) {
        LocalDatabase.dropQuery(key);
      }
    }

    $.#kept = new Set();
  }

  // Undoes what the request recorded, whose POST may have reached the session or not. A key on
  // screen is asked for again, which the session answers again, and one that left is closed again,
  // which it takes for nothing when it isn't open.
  static #takeBack({page, released, subscribed}) {
    if (page !== null) {
      $.#awaited = null;
      $.#pages.unshift(page);
    }

    for (const key of [...released, ...subscribed]) {
      $.#sent.delete(key);
      $.#unsure.add(key);
    }
  }

  // The next page of rows to present, or null when there is none or the one before it wasn't
  // answered yet. The rows pages of the app carried since are among them, whenever anything else is
  // asked too, so the rows a query reads are known to the session first.
  static #takePage(asksMore) {
    if ($.#awaited !== null) {
      return null;
    }

    if ($.#pages.length === 0 && ($.#carriedDue || asksMore)) {
      $.#carriedDue = false;
      $.#pages = $.#paged(LocalDatabase.carriedLazyRows());
    }

    while ($.#pages.length > 0) {
      const page = $.#pages
        .shift()
        .filter(([type, id]) => LocalDatabase.baseRow(type, id) !== null);

      if (page.length > 0) {
        $.#awaited = page;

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
    const subscribed = [];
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
      const {args, field, module, size} = query;

      length += size;

      if (length > $.MAX_LENGTH && ops.length > 0) {
        break;
      }

      $.#sent.set(key, {
        askedAs: $.#askedAs(query),
        releases: $.#releases,
      });

      $.#unsure.delete(key);
      subscribed.push(key);
      ops.push(["subscribe", key, module, field, args]);
    }

    return ops.length === 0 ? null : {ops, page, released, subscribed};
  }

  // Files the rows another tab's pages carried, so that the session is presented them with this
  // tab's own. A row held here already stays as it is. One the session keeps current is handed back,
  // since nothing else would tell it to that tab: the session knows the client to hold it. One an
  // earlier session vouched for can be older than that tab's, so it waits for this one's word.
  static #takeRows(records) {
    const current = [];

    for (const record of records) {
      const {id, type} = record;

      if (!LocalDatabase.isLazyType(type)) {
        continue;
      }

      if (LocalDatabase.baseRow(type, id) === null) {
        $.#fileRecord(record);
        LocalDatabase.markCarried(type, id);

        if (record.refilled) {
          LocalDatabase.markRefilled(type, id);
        }

        $.#carriedDue = true;
      } else if (!LocalDatabase.isCarried(type, id)) {
        const rowKey = `${type} ${id}`;

        if ($.#token === null || $.#unverified.has(rowKey)) {
          $.#owed.add(rowKey);
        } else {
          current.push(rowKey);
        }
      }
    }

    if (current.length > 0) {
      Tabs.post({
        ids: {},
        kind: "held",
        records: LocalDatabase.records(current),
      });
    }
  }

  // Passes on the answer the session gave the given query, if it did, to a tab that started showing
  // it.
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

  // Tells the tab leading the group what this tab shows, and hands it the rows its pages carried
  // that the session wasn't asked about. A leader told anew gives its answers again.
  static #tellLeader(anew = false) {
    $.#carriedDue = false;

    Tabs.postShown(
      [...$.#shown].filter(([_key, query]) => query.args !== null),
      LocalDatabase.records(
        LocalDatabase.carriedLazyRows().map(([type, id]) => `${type} ${id}`),
      ).map((record) => ({
        ...record,
        refilled: LocalDatabase.isRefilled(record.type, record.id),
      })),
      anew,
    );
  }
}

const $ = LazyQueries;
