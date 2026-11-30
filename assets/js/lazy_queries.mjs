"use strict";

import Client from "./client.mjs";
import LocalDatabase from "./local_database.mjs";
import Serializer from "./serializer.mjs";
import Type from "./type.mjs";

// The answers of a server, or of a proxy before it, that couldn't take a request just then: a
// request timeout and too many requests.
const BUSY_STATUSES = new Set([408, 429]);

// What this tab asks of its sync session: the lazy queries on screen, kept subscribed, and the rows
// of lazy types it holds, presented for the session to verify.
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

  // The keys the session answered since it was asked to open them.
  static #answered = new Set();

  // Whether a page of rows went out that the session hasn't answered.
  static #awaitsHeld = false;

  // Whether rows may have been carried that the session wasn't asked about.
  static #carriedDue = false;

  // The keys that left the screen while no session served the tab, and kept their answers.
  static #kept = new Set();

  // The queries on screen, by key, each with what a subscribe names it by: {args, field, module,
  // size}, with null args for arguments that can't be sent.
  static #open = new Map();

  // The pages of rows still to be presented, each a list of [type, id].
  static #pages = [];

  // Why the session refused each key it did.
  static #refused = new Map();

  static #retryTimer = null;

  // The POSTs the session took that closed queries, since it started.
  static #releases = 0;

  // The keys the session was asked to open and not to close, each with the #releases of then.
  static #sent = new Map();

  static #sending = false;

  // The token of the session serving this tab, or null while none is known to.
  static #token = null;

  // The keys a page carried whose render hasn't finished yet.
  static #unshown = new Set();

  // The keys to ask about again: the ones a POST that failed named, so the session may have them
  // open or not, and the ones it has open whose answers were dropped as they left the screen.
  static #unsure = new Set();

  // Made public to make tests easier
  static reset() {
    $.disconnected();

    $.#carriedDue = false;
    $.#kept = new Set();
    $.#open = new Map();
    $.#pages = [];
    $.#unshown = new Set();
    $.#forget();
  }

  // Called when the stream closes, and its session with it: the next stream has another.
  static disconnected() {
    clearTimeout($.#retryTimer);

    $.#answered = new Set();
    $.#awaitsHeld = false;
    $.#retryTimer = null;
    $.#sending = false;
    $.#token = null;
  }

  // A session with the given token serves this tab now, and knows of nothing it was asked before.
  // The answers kept while none did go, since they can be old by now, unless they are on screen or
  // of a page whose render hasn't finished yet.
  static started(token) {
    $.disconnected();
    $.#forget();

    for (const key of $.#kept) {
      if (!$.#open.has(key) && !$.#unshown.has(key)) {
        LocalDatabase.dropQuery(key);
      }
    }

    $.#kept = new Set();
    $.#token = token;

    $.presentAll();
  }

  // Presents every row of a lazy type this tab holds to the session, if one serves it. The rows the
  // queries on screen answered with go first, so that they are known to the session by the time it
  // reads those queries, and aren't sent again.
  static presentAll() {
    if ($.#token === null) {
      return;
    }

    const shownIds = new Set();

    for (const key of $.#open.keys()) {
      for (const id of LocalDatabase.queryRootIds(key) ?? []) {
        shownIds.add(id);
      }
    }

    const rows = LocalDatabase.lazyRows();

    $.#carriedDue = false;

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

  // The session answered a page of rows.
  static held() {
    $.#awaitsHeld = false;

    $.#send();
  }

  // Whether the given lazy query is on screen, so its answers are taken.
  static isOpen(key) {
    return $.#open.has(key);
  }

  // Whether the session keeps the given lazy query's answer current, so an answer a page's render
  // gives it can only be the older of the two.
  static keepsCurrent(key) {
    return (
      $.#answered.has(key) &&
      $.#sent.has(key) &&
      (LocalDatabase.queryState(key) === "ready" ||
        LocalDatabase.liveCount(key) !== null)
    );
  }

  // The session answered the given query.
  static answered(key) {
    $.#answered.add(key);
    $.#refused.delete(key);
  }

  // The session refused the given query for the given reason. One refused for having too many open
  // is asked for again once another was closed, which can be before the refusal comes.
  static refused(key, reason) {
    $.#answered.delete(key);
    $.#refused.set(key, reason);

    if (reason === "limit" && $.#sent.get(key) < $.#releases) {
      $.#retryLimited();
      $.#send();
    }
  }

  // Takes the lazy queries the render that just finished showed, as key -> {args, field, module},
  // with the args boxed. The answer of one that left the screen goes, since nothing keeps it current
  // from here on. Except for what a page's render answered in a tab no session serves, which is all
  // that tab has (see #keepsLeft).
  static show(shown) {
    for (const [key, query] of shown) {
      if (!$.#open.has(key)) {
        $.#open.set(key, $.#spelled(key, query));
      }
    }

    for (const key of [...$.#open.keys()]) {
      if (!shown.has(key)) {
        $.#answered.delete(key);
        $.#open.delete(key);
        $.#refused.delete(key);

        // Shown again before it was closed, it is asked for again, since its answer is gone.
        if ($.#sent.delete(key)) {
          $.#unsure.add(key);
        }

        $.#leave(key);
      }
    }

    for (const key of $.#unshown) {
      if (!shown.has(key)) {
        $.#leave(key);
      }
    }

    $.#unshown = new Set();

    $.#send();
  }

  // Forgets what a session was asked and answered.
  static #forget() {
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
      $.#token === null &&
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

  static #paged(rows) {
    const pages = [];

    for (let start = 0; start < rows.length; start += $.PAGE_SIZE) {
      pages.push(rows.slice(start, start + $.PAGE_SIZE));
    }

    return pages;
  }

  static async #send() {
    if ($.#token === null || $.#sending || $.#retryTimer !== null) {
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
      $.#awaitsHeld &&= request.page === null;
    } else if (request.released.length > 0) {
      $.#releases += 1;
      $.#retryLimited();
    }

    $.#send();
  }

  // The queries refused for having too many open can be asked for again.
  static #retryLimited() {
    for (const [key, reason] of [...$.#refused]) {
      if (reason === "limit") {
        $.#refused.delete(key);
        $.#sent.delete(key);
      }
    }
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

  // Undoes what the request recorded, whose POST may have reached the session or not. A key on
  // screen is asked for again, which the session answers again, and one that left is closed again,
  // which it takes for nothing when it isn't open.
  static #takeBack({page, released, subscribed}) {
    if (page !== null) {
      $.#awaitsHeld = false;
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
    if ($.#awaitsHeld) {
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
        $.#awaitsHeld = true;

        return page;
      }
    }

    return null;
  }

  // What to ask of the session next, or null for nothing, recorded as asked.
  static #takeRequest() {
    const closing = [...$.#unsure].filter((key) => !$.#open.has(key));

    const wanted = [...$.#open].filter(
      ([key, query]) => query.args !== null && !$.#sent.has(key),
    );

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

    for (const [key, {args, field, module, size}] of wanted) {
      length += size;

      if (length > $.MAX_LENGTH && ops.length > 0) {
        break;
      }

      $.#sent.set(key, $.#releases);
      $.#unsure.delete(key);
      subscribed.push(key);
      ops.push(["subscribe", key, module, field, args]);
    }

    return ops.length === 0 ? null : {ops, page, released, subscribed};
  }
}

const $ = LazyQueries;
