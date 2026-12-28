"use strict";

import Batches from "./batches.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Deltas from "./deltas.mjs";
import Durability from "./durability.mjs";
import ERTS from "./erts.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Inspector from "./inspector.mjs";
import Interpreter from "./interpreter.mjs";
import LazyQueries from "./lazy_queries.mjs";
import LocalDatabase from "./local_database.mjs";
import ManuallyPortedElixirHologramAuth from "./elixir/hologram/auth.mjs";
import ManuallyPortedElixirHologramDB from "./elixir/hologram/db.mjs";
import ManuallyPortedElixirHologramEntity, {
  defineStructFunctions,
  entityFieldNames,
} from "./elixir/hologram/entity.mjs";
import ManuallyPortedElixirHologramJob from "./elixir/hologram/job.mjs";
import ManuallyPortedElixirHologramQueryStage, {
  structFromTerm,
} from "./elixir/hologram/query/stage.mjs";
import Model from "./model.mjs";
import OldDatabases from "./old_databases.mjs";
import PageAnswers from "./page_answers.mjs";
import QueryAnswers from "./query_answers.mjs";
import QueryCheck from "./query_check.mjs";
import QueryKernel from "./query_kernel.mjs";
import QuerySpelling from "./query_spelling.mjs";
import ReloadNotice from "./reload_notice.mjs";
import Replica from "./replica.mjs";
import Sse from "./sse.mjs";
import SyncStream from "./sync_stream.mjs";
import Tabs from "./tabs.mjs";
import Type from "./type.mjs";

// How long a page about to be loaded afresh waits for this tab's writes to reach the store. A write
// takes milliseconds; this is the bound for one that never answers.
const SAVE_WAIT_MS = 3000;

// How many query refusals are kept before the cache starts over: a query holding values a user
// types has as many spellings as values, so the cache is bounded rather than grown forever.
const QUERY_REFUSALS_LIMIT = 5000;

// The longest spelling the cache keeps, so that its limit bounds the memory it holds too.
const QUERY_REFUSAL_KEY_LIMIT = 4096;

// What #readyResult answers for a lazy query that isn't ready, which no result can be: a query of
// one row answers null when no row matches.
const NOT_READY = Symbol("not ready");

// The client half of the data layer behind one class: each public static is a place where the
// runtime hands control to the data layer. The data layer's own modules - the batches, the deltas,
// the durable store, the local database, the model, the query kernel, the replica, the tabs and
// the ported data verbs - are reached from here.
//
// The bodies assume the build carries a data model, so the sync constants are there.
export default class DataLayer {
  // The refusals queryRefusal() worked out, with the model generation and the synced types they
  // were worked out against.
  static #queryRefusals = {
    generation: null,
    refusals: new Map(),
    syncedTypes: null,
  };

  // The keys of the carried counts of the page on screen, which its snapshot saves, except for those
  // reading a lazy type (see pageAnswers). Those it arrived with, so that a save before its first
  // render keeps them, and those its renders answered with.
  static #shownCounts = new Set();

  // The slots of the derived fields answered by a lazy query since the last render began (see
  // answerDerivedQuery).
  static #answeredSlots = new Set();

  // The slots of those the last finished render showed, or null when the page has had none.
  static #renderedSlots = null;

  // The lazy queries answered since the last render began, as key -> {args, cids, field, module,
  // term}, the args being the ones the field's function was called with, and the cids those of the
  // components that ran it, null for one without (see LazyQueries.show).
  static #shownQueries = new Map();

  // The counts of a restored page that came too early to be filed, which its next save keeps.
  static #unfiledCounts = [];

  // Made public to make tests easier
  //
  // Whether this document has taken up what the store holds, so whether it holds a place is known.
  static isStoreRestored = false;

  // Whether the mount under way moved this tab to another user, so the stream has to be replaced
  // once the mount is done (see #followMountedIdentity).
  static #reconnectsAfterMount = false;

  // Made public to make tests easier
  //
  // Whether the page on screen was last rendered for another user than this tab holds, so its
  // components' props are that user's: the render the follow asks for waits for an animation frame
  // (see followIdentity). An action about to read them has the page rendered first.
  static isRenderedForPreviousUser = false;

  // Whether the last handshake put its pair in use, which wakes the sender once the handshake is
  // taken (see takeReplica).
  static #tookHandshakePair = false;

  // Whether the last handshake ended a hold over a cookie that lagged, which wakes the sender the
  // same way: the writes held meanwhile have nothing else to wake them (see takeReplica).
  static #endedCookieHold = false;

  // The pairs of the users whose batches wait in this tab with no store to hold them, by user, each
  // with whether the server minted it for this tab (see followIdentity).
  static #heldPairs = new Map();

  // Made public to make tests easier
  //
  // The tag the tab last opened a new stream to catch up with, until a handshake names a tag or the
  // tab follows one (see catchUpIdentity).
  static caughtUpTag = null;

  // Made public to make tests easier
  //
  // How long a reply that names an identity this tab doesn't follow gives the stream to tell the
  // tab of it before a new one is opened (see catchUpIdentity).
  static CATCH_UP_DELAY_MS = 500;

  // Made public to make tests easier
  //
  // The catch-up waiting out CATCH_UP_DELAY_MS, if any.
  static catchUpTimer = null;

  // How many times the logged-in user changed (see LocalDatabase.actorKeyChanges).
  static actorKeyChanges() {
    return LocalDatabase.actorKeyChanges;
  }

  // Based on run_query!/4
  //
  // Answers the given normalized term a derived field of the given module is defined by, for the
  // given name, in the component under the given cid - null for one rendered without a cid. The
  // arguments its function was called with are in the term, as the values it reads. Returns
  // {ready, value}: the value the field holds, and whether it is the answer to the term. The result
  // is boxed here and nowhere else: rows live plain, and this is the boundary where one becomes
  // something a template can read.
  //
  // A query reading a lazy type is never answered from whatever rows of the type are held, which
  // are only the ones some query loaded. It is answered once it is ready (see #readyResult), and
  // until then the field holds its last ready answer, read over the held rows it named, or an empty
  // one when it has none: [] for a set, nil for one row or a count. Plain values, so a template, a
  // field computed from it and the type check never see a special one. Only a component with a cid
  // keeps a last answer, since nothing else tells one render's field from the next's.
  static answerDerivedQuery(cid, module, name, args, term) {
    const lazyKey = $.#lazyKey(term);

    const slot =
      cid === null || lazyKey === null
        ? null
        : $.#answerSlot(cid, module, name);

    if (lazyKey === null) {
      $.forgetAnswer(cid, module, name);
    }

    if (slot !== null) {
      $.#answeredSlots.add(slot);
    }

    if (lazyKey !== null) {
      const cids = $.#shownQueries.get(lazyKey)?.cids ?? new Set();

      $.#shownQueries.set(lazyKey, {
        args,
        cids: cids.add(cid),
        field: Type.atomToString(name),
        module,
        term,
      });
    }

    const carried =
      $.#liveCount(lazyKey, term) ?? $.#carriedCount(module, name, term);

    if (carried !== null) {
      if (slot !== null) {
        LocalDatabase.keepAnswer(slot, {count: carried, key: lazyKey});
      }

      return {ready: true, value: Type.integer(carried)};
    }

    if (lazyKey === null) {
      return {
        ready: true,
        value: Model.boxResult(term, QueryAnswers.eager(term)),
      };
    }

    const result = $.#readyResult(lazyKey, term);

    if (result === NOT_READY) {
      return {ready: false, value: $.#keptValue(slot, term)};
    }

    if (slot !== null) {
      LocalDatabase.keepAnswer(slot, {
        key: lazyKey,
        rootIds: $.#rootIds(term, result),
        term,
      });
    }

    return {ready: true, value: Model.boxResult(term, result)};
  }

  // What the data layer needs before the page mounts: the replica identity, the durable store and
  // the group of tabs sharing it, and the two read-only windows onto what it holds.
  //
  // The identity is {replica: {id, token}, readActorKey}, the second a function: the actor is
  // read from the page's mount data only when the group has to be named by it.
  static async boot({replica, readActorKey}) {
    // The pair this page was minted, handed over before the store is read: what is found there
    // wins, and this is what the client falls back to when the server refuses it.
    Replica.offer(replica);

    // The identity this document was rendered for, which the stream's handshake is held to (see
    // takeHandshake).
    SyncStream.followedTag = IdentityTracker.tag;

    // Opened here and read below, once the group is joined.
    await Durability.open();

    // The group this browser's tabs share, joined before the mount and before the stream opens -
    // which is what lets the tab that leads greet the server with sync on its FIRST connect, and
    // stops a follower opening a sync session it would have to drop a moment later.
    //
    // And joined before the store is READ, which is what lets a tab starting while another syncs
    // miss nothing. The tab holding the stream stores each frame and then posts it to the group, so
    // a frame posted before this tab was listening was stored before this tab reads, and one posted
    // after reaches it as a message, held until it has taken up what it read (see Tabs.ready).
    // Read first and joined after, a frame stored after the read and posted before the join would
    // reach it neither way. (Between the leader's store and this tab's read, what orders them is
    // IndexedDB, which starts a read only after the writes created before it; between the leader's
    // post and this tab's join, it is the lock round trip the join waits out - not a guarantee
    // anything states, but a margin no post outruns.)
    //
    // Named for the database and for the user this page mounts under. Per database because tabs on
    // different models or sync protocols cannot share a store, and per user because the leader can
    // only send what the session it holds is allowed to send - a tab still mounted under somebody
    // else must not be sending, or reading, for this one.
    //
    // Nothing to join where there is no store: the tabs of such a browser share nothing, so each
    // is a replica of its own, exactly as every tab was before any of this.
    if (Durability.mode === "indexeddb") {
      await Tabs.join(Durability.groupName(readActorKey() ?? null), {});
    }

    // Awaited HERE, before the mount, which is what lets the restore that follows the mount be
    // synchronous - everything from the mount onwards runs in one continuation, so the first local
    // write cannot land ahead of what a previous page load left.
    await Durability.load();

    // The stamps of the writes still waiting in other bundles' databases, for this tab's own to be
    // above once they are read. Not awaited, since the page doesn't wait for those databases, so a
    // write made in its first moments can be stamped without them.
    Durability.observeOldClocks();

    // A store that opened and then could not be read, or that another tab took away while it was
    // being read, leaves nothing to share - so the tab leads itself, as it would had the open
    // failed. A store failure another tab reported has already ended the group (see Tabs.dissolve).
    //
    // And it lets go of every batch it holds, of which there should be none: before its mount a
    // tab has made none of its own, and it takes up none from the group before its restore - a
    // batch another tab filed is held until then, and a tab that leads sends nothing until then
    // (see Tabs.ready). Any it did hold would be numbered under the group's identity, which this
    // tab no longer sends under (see Batches.disown). The group's leader sends them, or the next
    // page load does.
    if (Durability.mode === "memory" && Tabs.name !== null) {
      Tabs.leave();
      Batches.disown();
    }

    // A read-only window onto the write queue. Nothing in the framework reads it - it is for a
    // devtools panel, a browser-driven test, and whatever step 10's queue surface is built on.
    // Reads only: opening and closing batches is the action lifecycle's, and nothing outside it
    // should reach in.
    globalThis.Hologram.writes = {
      oldestPendingSeq: Batches.oldestPendingSeq,
      pendingCount: Batches.pendingCount,
      rejected: Batches.rejectedSummaries,
    };

    // The same kind of window onto what this browser keeps between page loads: whether it is
    // keeping anything at all, the place it would greet a stream with, the identity it is
    // presenting, and how many writes are still on their way down. Reads only, and nothing in the
    // framework reads them.
    globalThis.Hologram.durability = {
      cursor: () => SyncStream.syncCursor,
      group: () => Tabs.name,
      leader: () => Tabs.leader,
      mode: () => Durability.mode,
      pendingWrites: () => Durability.inFlight,
      persisted: () => Durability.persisted,
      replicaId: () => Replica.id,
      storedBatches: () => Durability.storedBatches,
    };
  }

  // What the client greets the stream with (see SyncStream.buildGreeting).
  static buildStreamGreeting(pageModule) {
    return SyncStream.buildGreeting(pageModule);
  }

  // Opens a new stream when a command's or a save's reply, or a tag another tab posted (see
  // IdentityBroadcast), names an identity this tab doesn't follow, and its handshake follows it
  // (see takeHandshake). The server tells every stream of the session of a change, but a stream
  // whose request left with the previous cookie, and which started listening just after the change
  // was told, never hears of it and goes on serving the previous user. When the stream told this
  // tab first, the tags match and nothing is done.
  //
  // The reply and the stream's word on the change race each other, and the reply usually wins, so
  // the stream gets a moment to tell the tab before it's given up on. A new stream throws away the
  // sync session and starts another, and it takes the connection a following request would have
  // gone over. What's checked once the moment is over is the identity of the latest reply then.
  //
  // Once per tag, until a handshake names a tag or the tab follows one: replies that land while the
  // handshake is on its way would each open another stream and throw away the one about to open,
  // and a handshake that names no tag follows nothing. A tab already waiting to hear who it serves
  // has a new stream coming.
  static catchUpIdentity() {
    if ($.catchUpTimer !== null || !$.#needsCatchUp()) {
      return;
    }

    $.catchUpTimer = setTimeout(() => {
      $.catchUpTimer = null;

      if ($.#needsCatchUp()) {
        $.caughtUpTag = IdentityTracker.tag;
        Sse.reconnect();
      }
    }, $.CATCH_UP_DELAY_MS);
  }

  // Sealed BEFORE the render that follows an action, so the one frame that follows shows the
  // action's state change and its data change together - which is the whole point of the batch
  // boundary being the action.
  static closeBatch(batch) {
    Batches.close(batch);
  }

  // What a command tells the server of this tab: the tag of the identity it follows, and the digest
  // of its data model and the sync protocol version of its bundle. The reply names the identity the
  // session is left with when that's another one (see followReplyIdentity), and brings the user's
  // row when the model and the protocol are the server's. Null while the tab follows no identity.
  static commandIdentity() {
    return SyncStream.followedTag === null
      ? null
      : {
          dataModelDigest: globalThis.Hologram.sync.dataModelDigest,
          identityTag: SyncStream.followedTag,
          protocolVersion: globalThis.Hologram.sync.protocolVersion,
        };
  }

  // Defines the hand-written client versions of the Hologram.Auth, Hologram.DB, Hologram.Entity,
  // Hologram.Job and Hologram.Query.Stage functions as the functions of their modules. No bundle
  // carries their Elixir originals. With them, the struct functions of the model's entity types,
  // before any chunk's definitions run, so that a chunk's own functions replace them.
  // It also gives the inspector what it needs to print the query terms the stages build, and ERTS the
  // field names of the entity types.
  static defineManuallyPortedFunctions() {
    defineStructFunctions();

    ERTS.entityFieldNames = entityFieldNames;
    Inspector.structFromQueryTerm = structFromTerm;

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "can?/3",
      "public",
      ManuallyPortedElixirHologramAuth["can?/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "can?/4",
      "public",
      ManuallyPortedElixirHologramAuth["can?/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "grant_role/2",
      "public",
      ManuallyPortedElixirHologramAuth["grant_role/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "grant_role/3",
      "public",
      ManuallyPortedElixirHologramAuth["grant_role/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "grant_role/4",
      "public",
      ManuallyPortedElixirHologramAuth["grant_role/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "has_role?/2",
      "public",
      ManuallyPortedElixirHologramAuth["has_role?/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "has_role?/3",
      "public",
      ManuallyPortedElixirHologramAuth["has_role?/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "revoke_role/2",
      "public",
      ManuallyPortedElixirHologramAuth["revoke_role/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "revoke_role/3",
      "public",
      ManuallyPortedElixirHologramAuth["revoke_role/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Auth",
      "revoke_role/4",
      "public",
      ManuallyPortedElixirHologramAuth["revoke_role/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "create!/1",
      "public",
      ManuallyPortedElixirHologramDB["create!/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "create/1",
      "public",
      ManuallyPortedElixirHologramDB["create/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "delete!/1",
      "public",
      ManuallyPortedElixirHologramDB["delete!/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "delete!/2",
      "public",
      ManuallyPortedElixirHologramDB["delete!/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "delete/1",
      "public",
      ManuallyPortedElixirHologramDB["delete/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "delete/2",
      "public",
      ManuallyPortedElixirHologramDB["delete/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "read/1",
      "public",
      ManuallyPortedElixirHologramDB["read/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "read/2",
      "public",
      ManuallyPortedElixirHologramDB["read/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "rollback/1",
      "public",
      ManuallyPortedElixirHologramDB["rollback/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "transaction/1",
      "public",
      ManuallyPortedElixirHologramDB["transaction/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "transaction/2",
      "public",
      ManuallyPortedElixirHologramDB["transaction/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "update!/1",
      "public",
      ManuallyPortedElixirHologramDB["update!/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "update!/3",
      "public",
      ManuallyPortedElixirHologramDB["update!/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "update/1",
      "public",
      ManuallyPortedElixirHologramDB["update/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.DB",
      "update/3",
      "public",
      ManuallyPortedElixirHologramDB["update/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Entity",
      "generate_id/0",
      "public",
      ManuallyPortedElixirHologramEntity["generate_id/0"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Entity",
      "new/1",
      "public",
      ManuallyPortedElixirHologramEntity["new/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Entity",
      "new/2",
      "public",
      ManuallyPortedElixirHologramEntity["new/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Entity",
      "validate/1",
      "public",
      ManuallyPortedElixirHologramEntity["validate/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Entity",
      "validate/2",
      "public",
      ManuallyPortedElixirHologramEntity["validate/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "add_relationship/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["add_relationship/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "count/1",
      "public",
      ManuallyPortedElixirHologramQueryStage["count/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "decrement/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["decrement/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "delete_relationship/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["delete_relationship/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "filter/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["filter/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "filter/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["filter/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "include/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["include/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "include/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["include/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "increment/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["increment/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "normalize/1",
      "public",
      ManuallyPortedElixirHologramQueryStage["normalize/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "one/1",
      "public",
      ManuallyPortedElixirHologramQueryStage["one/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "pinned_value/1",
      "public",
      ManuallyPortedElixirHologramQueryStage["pinned_value/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "put_attribute/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["put_attribute/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "put_attribute/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["put_attribute/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "skip/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["skip/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "sort/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["sort/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "sort/3",
      "public",
      ManuallyPortedElixirHologramQueryStage["sort/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "take/2",
      "public",
      ManuallyPortedElixirHologramQueryStage["take/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Query.Stage",
      "trust/1",
      "public",
      ManuallyPortedElixirHologramQueryStage["trust/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "cancel/1",
      "public",
      ManuallyPortedElixirHologramJob["cancel/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "cancel/2",
      "public",
      ManuallyPortedElixirHologramJob["cancel/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create!/1",
      "public",
      ManuallyPortedElixirHologramJob["create!/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create!/2",
      "public",
      ManuallyPortedElixirHologramJob["create!/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create!/3",
      "public",
      ManuallyPortedElixirHologramJob["create!/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create/1",
      "public",
      ManuallyPortedElixirHologramJob["create/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create/2",
      "public",
      ManuallyPortedElixirHologramJob["create/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "create/3",
      "public",
      ManuallyPortedElixirHologramJob["create/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Job",
      "framework_field_names/0",
      "public",
      ManuallyPortedElixirHologramJob["framework_field_names/0"],
    );
  }

  // Nothing half-done: an action that raises leaves no rows behind, and dropping the batch is the
  // whole of putting them back.
  static discardBatch(batch) {
    Batches.discard(batch);
  }

  // After the render rather than before it: what the user sees does not wait on the network.
  static flush() {
    Batches.flush();
  }

  // Drops the last ready answer kept for the given field (see answerDerivedQuery), once the field
  // holds a value no lazy query answered, or a new component takes the cid: a later query starts
  // from no answer rather than from one the field stopped showing.
  static forgetAnswer(cid, module, name) {
    if (cid !== null) {
      LocalDatabase.dropAnswer($.#answerSlot(cid, module, name));
    }
  }

  // Whether this tab holds writes only in its memory that it can still send, which a reload would
  // lose. A tab refused a batch over its model, or refused an identity, is left out: only a reload
  // moves it on.
  static holdsUnsentWrites() {
    return (
      Durability.mode === "memory" &&
      Batches.pendingCount() > 0 &&
      Tabs.sends() &&
      !SyncStream.holdsWrites() &&
      !Replica.mintRefused
    );
  }

  // Whether a write is on its way to the server right now, which a reload would cut off.
  static isSending() {
    return Batches.isSending();
  }

  // Before the first render, so that a prop reading a query answers from the database rather than
  // from nothing - the rows the server read to render this page are the rows those queries need,
  // and they go in through the same ingest the stream uses. Every page visit carries again, which
  // is how navigation needs no server for what it already has.
  //
  // A bundle built before any of this existed carries neither field - it leaves the database as it
  // was.
  static ingestMountData(mountData) {
    $.leavePage();

    // The tab moved before the page's registry was loaded, and the page isn't rendered yet. Done
    // first, so that no return below skips it. A move made below marks the components itself (see
    // followIdentity).
    if ($.isRenderedForPreviousUser) {
      ComponentRegistry.markForPreviousUser();
    }

    $.#shownCounts = new Set(Object.keys(mountData.syncCounts ?? {}));
    $.#unfiledCounts = [];

    if (mountData.syncRows) {
      // The period the page was rendered in rather than the one lasting now: the identity can
      // change between a page arriving and its mount.
      const period = mountData.identityPeriod ?? IdentityTracker.period;

      if ($.holdsOtherUser(mountData.actorKey)) {
        $.#followMountedIdentity(mountData);
      }

      // A number counted for one identity must never answer for another. The period tells apart
      // what the ids can't, like one user signing out and back in. The ids cover a server that
      // tags no responses, where the period never moves.
      if (
        period !== LocalDatabase.syncCountsPeriod ||
        (mountData.actorKey ?? null) !== (LocalDatabase.actorKey ?? null)
      ) {
        LocalDatabase.dropCounts();
      }

      LocalDatabase.syncCountsPeriod = period;
      LocalDatabase.actorKey = mountData.actorKey;
      LocalDatabase.actorEntityId = mountData.actorEntityId ?? null;

      const syncTokensDigest = mountData.syncTokensDigest ?? null;
      const rebuildSeq = mountData.syncRebuildSeq ?? 0;

      // A page of a node behind the rebuild this tab did can have been rendered by the code the
      // rebuild repaired, and nothing would take a wrong row of its away again. None of it is
      // filed: a tab holding a place holds every row of a type that isn't lazy the server lets it
      // see, the stream brings the rest, and the session is asked for the lazy queries. A tab with no
      // place files it, and the fill's markers sweep what it doesn't send. Its rows of lazy types,
      // which no fill sends, are judged by the session (see #markFiledRefilled).
      if (rebuildSeq < LocalDatabase.rebuildSeqOf(SyncStream.syncCursor)) {
        return;
      }

      // After the follow above, whose reset would clear it: the store read judges the page's rows
      // by the point its render read at, the digest of the sync tokens it was worked out under, the
      // rebuild its node knew and the rules they were judged by (see LocalDatabase.restore).
      LocalDatabase.noteCarriedPoint(
        mountData.syncPoint ?? null,
        syncTokensDigest,
        rebuildSeq,
        mountData.syncPolicyDigest ?? null,
      );

      // Only while no digest of the sync tokens is known. A page can name an older digest than the
      // one the tab holds, so a known one is never replaced on its word: its rows go in without
      // their numbers. With none known, the one adopted can be an older page's, and adopting
      // another one later forgets it.
      if (LocalDatabase.syncTokensDigest() === null) {
        LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);
      }

      // How far the log went when the rows were read says something only under the digest of the sync
      // tokens held, as the rows' numbers do.
      const isUnderHeldDigest =
        syncTokensDigest !== null &&
        syncTokensDigest === LocalDatabase.syncTokensDigest();

      const filed = Deltas.apply(mountData.syncRows, {
        insertOnly: true,
        inverses: mountData.syncInverses,
        logSeq: isUnderHeldDigest ? (mountData.syncLogSeq ?? null) : null,
        syncTokensDigest,
      });

      // Before the store is read, the batches of an earlier page load aren't here to be judged, and
      // neither is the replica they were numbered under (see #landKept).
      if ($.isStoreRestored) {
        Batches.landIncluded(mountData.syncApplied, filed);
      } else {
        LocalDatabase.keepApplied(mountData.syncApplied, filed);
      }

      if (SyncStream.syncCursor === null) {
        $.#markFiledRefilled(filed);
      }

      // The lazy queries this render answered, each with the rows it answered it with, which are
      // the whole answer. Not one the session keeps current, which has its changes since the
      // render was made, and won't tell them again.
      LocalDatabase.carryQueries(
        Object.fromEntries(
          Object.entries(mountData.syncLazyKeys ?? {}).filter(
            ([key]) => !LazyQueries.keepsCurrent(key),
          ),
        ),
      );

      LazyQueries.pageCarried(Object.keys(mountData.syncLazyKeys ?? {}));

      // What the render answered each query with, the counts included, which answers it until this
      // tab has caught up with the render (see PageAnswers).
      PageAnswers.file(mountData);

      // A count has no rows behind it, so the rows cannot carry one - the numbers this render
      // answered with travel beside them. They join the ones earlier visits carried rather than
      // replace them: Back or Forward reads no mount data, so a page it returns to has only those.
      LocalDatabase.carryCounts(
        mountData.syncCounts ?? {},
        mountData.syncCountTypes ?? {},
      );
    }
  }

  // Whether a page for the given user is for somebody else than this tab holds. Only once this
  // document has read its store: its first mount is what says who it is for, and the store it read
  // is held to that (see Durability.restore).
  static holdsOtherUser(actorKey) {
    return (
      $.isStoreRestored &&
      (actorKey ?? null) !== (LocalDatabase.actorKey ?? null)
    );
  }

  // Takes this tab to the user the server says is signed in now, in one turn, so that nothing reads
  // the previous user's rows under the new user's name. The rows, the place and the counts go, and
  // the previous user's batches leave the queue and the screen and wait in the store for them.
  //
  // The period moves first: what is filed for the new user from here on belongs to it. A server
  // that tags no responses has no new period to move to, so the one lasting now counts as ended
  // (see LocalDatabase.reset).
  //
  // The same user keeps everything. Another user's tab holds no pair until a handshake hands it
  // one, which mints a pair for that tab alone (see takeHandshake): the server's event names none,
  // since two groups of one user on builds that differ only in protocol version or storage layout
  // would each send under it from their own counter.
  //
  // `syncTokensDigest` is the digest of the sync tokens the numbers of `userRow` were taken under,
  // or null when they were taken under none. `inverses` is what the inverse sets `userRow` states
  // reverse, or undefined when the message says nothing of them.
  //
  // `heldSync` is whether the stream the tab is leaving held a sync session, which a tab that ends
  // up following has to close (see #moveGroup).
  //
  // Answers whether the tab moved to another user.
  static followIdentity(
    {
      actorEntityId,
      actorKey,
      identityTag,
      inverses,
      syncTokensDigest = null,
      userRow,
    },
    {heldSync = SyncStream.heldSync} = {},
  ) {
    // This stream's server side has moved to an identity this tab can't take for the latest, so
    // what it sends from here on may not be for the user the tab holds. A new stream is opened
    // under the session as it stands, once the server has said who that is. Unless one was opened
    // in the meantime, say for a page mounted while the question was out: it was opened under a
    // session at least as new as the one asked about.
    if (IdentityTracker.isBehind(identityTag)) {
      const run = Sse.runId;

      SyncStream.awaitingIdentity = true;

      Client.settleIdentity().then(() => {
        if (Sse.runId === run) {
          Sse.reconnect();
        }
      });

      return false;
    }

    const owner = actorKey ?? null;
    const previous = LocalDatabase.actorKey ?? null;
    const isSameUser = owner === previous;

    IdentityTracker.observe(identityTag);
    SyncStream.followedTag = identityTag ?? null;

    // The broadcasts held for the user the tab leaves are dropped (see Sse.noteIdentity).
    Sse.noteIdentity({actorKey: owner, identityTag});

    // A cookie set back brings an earlier tag back, stamp and all, which a catch-up has to see.
    $.caughtUpTag = null;

    if (!isSameUser) {
      $.isRenderedForPreviousUser = true;
      ComponentRegistry.markForPreviousUser();

      LocalDatabase.reset();

      LocalDatabase.actorKey = owner;
      LocalDatabase.actorEntityId = actorEntityId ?? null;

      // The user row is read outside any render, so no page's point vouches for it, a page's that
      // mounts before the store is read included (see LocalDatabase.restore). Its numbers are read
      // by the digest of the sync tokens its message named, as a page's are (see ingestMountData),
      // and the reset above left none known.
      if (userRow) {
        LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);

        // The tab gives up its place below.
        $.#markFiledRefilled(
          Deltas.apply(userRow, {insertOnly: true, inverses, syncTokensDigest}),
        );

        LocalDatabase.noteCarriedPoint(null, null);
      }

      SyncStream.syncCursor = null;
      SyncStream.rowsChangedSinceRender = true;

      const isReturning = Batches.heldFor(owner);

      Batches.releaseForeign(owner);
      SyncStream.scheduleRender();

      // The pair goes with the user. The previous user's would be written into the new user's
      // slot, or sent under the new user's session: the tab holds none until the store, its group
      // or a handshake gives it the new user's (see SyncStream.awaitingPair). The page's offer was
      // minted for the previous user too. So does any pair this tab asked the server for: it was
      // minted for the previous user, or refused them.
      //
      // Except where the tab holds batches of a user that no store has: those wait here, and go out
      // under that user's pair once the user is signed in again. The server may have applied one
      // whose answer never came, and only under that pair do frames name it. A pair its group
      // shared comes back as shared: a number this tab spent under it would be recorded nowhere, so
      // a batch with none still waits for a pair minted for this tab (see Batches.#numbered).
      if (Batches.heldFor(previous) && Replica.id !== null) {
        $.#heldPairs.set(previous, {
          minted: Replica.minted,
          pair: Replica.current(),
        });
      }

      const heldPair = isReturning ? $.#heldPairs.get(owner) : undefined;

      $.#heldPairs.delete(owner);

      Replica.owner = owner;
      Replica.endMint();
      $.#holdNoPair();

      if (heldPair?.minted) {
        Replica.adoptOwn(heldPair.pair);
      } else if (heldPair !== undefined) {
        Replica.adopt(heldPair.pair);
      }

      if (heldPair !== undefined) {
        SyncStream.awaitingPair = false;
      }
    }

    if (!isSameUser && Tabs.name !== null) {
      $.#moveGroup(owner, heldSync);
    }

    return !isSameUser;
  }

  // Follows the identity a command's reply names, before what the reply pushes runs: an action that
  // ran first would write as the previous user. The caller has made sure the tag is the latest one
  // the tab knows (see Client.sendCommand).
  //
  // Does nothing once the stream has told this tab of the change, nor for a user the tab already
  // holds under another tag, nor before the store is read. The catch-up that ends the reply sees to
  // the last two (see catchUpIdentity).
  //
  // The stream in front can be one that missed the change, so its frames wait for a new one, in a
  // group too. The new stream takes over the subscriptions the server keeps for the tab. The
  // receipts the handshake presents count only when the server has none kept, and the ones the reply
  // added have to be among them then, so they go in first. The old stream's sync session ends as the
  // new one takes over.
  static followReplyIdentity(identity) {
    if (!$.holdsOtherUser(identity.actorKey)) {
      return;
    }

    const run = Sse.runId;

    $.followIdentity(identity, {heldSync: false});

    SyncStream.awaitingIdentity = true;

    // A tab whose store stopped has opened its own already (see #moveGroup).
    if (Sse.isStarted && Sse.runId === run) {
      Sse.reconnect();
    }
  }

  // Takes in what a stream's handshake says of the session, before the stream is greeted, and
  // answers whether the stream may open.
  //
  // The cookie the handshake was made with can name another identity than this tab follows. Newer,
  // when this tab missed the change: a login made outside Hologram announces nothing, and a stream
  // opened after the announcement never hears it. So the tab follows it here. Older, when the
  // server announced the change before the response that set the cookie arrived. Then the stream
  // would serve the previous user, so none opens: the follow asks the server again who is signed in
  // and opens a new stream once it has answered (see followIdentity), and writes wait for it (see
  // SyncStream.holdsWrites). After about four seconds that answer is believed, so a cookie that
  // never catches up is followed rather than waited for.
  //
  // A server that names no identity in its handshake isn't held to one.
  //
  // The handshake also hands the tab a pair for the session as it stands, which the tab keeps as
  // the fresh one, so a refusal of the pair in use has a pair to switch to (see Batches.flush). A
  // tab holding none takes it up when it sends for itself: one leading its group, which writes it
  // down and hands it to the group, or one in no group. A tab following its group takes the group's
  // pair, and a lead taken up while it settles reads the store's, which is why it's left alone then
  // too: its next handshake comes once it has settled.
  static takeHandshake({actorEntityId, actorKey, identityTag, replica}) {
    const named = identityTag !== null && identityTag !== undefined;

    // A handshake that names who the stream serves answers any catch-up, followed or not: an older
    // cookie set back while it was on its way names the tag already followed.
    if (named) {
      $.caughtUpTag = null;
    }

    // A cookie of the identity the tab follows can still be behind the latest response: one for the
    // next user can have come back while the handshake was on its way. The follow asks the server
    // then too (see followIdentity).
    const isLagging = () =>
      named &&
      (identityTag !== SyncStream.followedTag ||
        IdentityTracker.isBehind(identityTag));

    if (isLagging()) {
      // The stream about to open replaces the one the tab is leaving, which closes any sync session
      // that one held.
      $.followIdentity(
        {actorEntityId, actorKey, identityTag},
        {heldSync: false},
      );
    }

    const wasLagging = SyncStream.laggingCookie;
    SyncStream.laggingCookie = isLagging();
    $.#endedCookieHold = wasLagging && !SyncStream.laggingCookie;

    if (SyncStream.laggingCookie) {
      return false;
    }

    if (replica?.id) {
      Replica.keepFresh(replica);

      // A leader sends only under a pair it has written down, and a slot that belongs to another
      // user isn't its to write.
      const leadsForItself =
        Tabs.leader &&
        !Tabs.takingLead &&
        Replica.owner === (LocalDatabase.actorKey ?? null);

      // The server minted it for this tab alone, so a tab in no group counts its batches under it
      // as under a pair it asked for (see Replica.requestMint).
      if (Replica.id === null && Tabs.name === null) {
        Replica.adoptOwn(Replica.fresh);
        $.#tookHandshakePair = true;
      } else if (Replica.id === null && leadsForItself) {
        Replica.adopt(Replica.fresh);
        Durability.persistReplica(Replica.current());
        Tabs.postState();
        $.#tookHandshakePair = true;
      }
    }

    return true;
  }

  // Marks the given rows, as Deltas.apply answers them, filed in a tab with no place, refilled when
  // they are of a lazy type (see LocalDatabase.markRefilled). Nothing says yet which rebuild the place
  // to come names, so any of them can be from before it. Not before the store is read, whose place
  // says it (see LocalDatabase.restore).
  static #markFiledRefilled(rowKeys) {
    if (!$.isStoreRestored) {
      return;
    }

    for (const rowKey of rowKeys) {
      const separator = rowKey.indexOf(" ");
      const type = rowKey.slice(0, separator);

      if (LocalDatabase.isLazyType(type)) {
        LocalDatabase.markRefilled(type, rowKey.slice(separator + 1));
      }
    }
  }

  // Holds no pair, and writes wait for the one the next handshake hands (see takeHandshake).
  static #holdNoPair() {
    Replica.id = null;
    Replica.token = null;
    Replica.fresh = null;
    SyncStream.awaitingPair = true;
  }

  // Takes a tab that followed the session to another user out of the previous user's group and
  // into the new one's, and takes up what the store holds for the new user, as a page load would:
  // joined first, read after (see boot). The store is judged by the tab that leads the new group,
  // and claimed by it when another user's: only the holder of a user's lock claims for that user,
  // so a tab leading that user's group never finds its claim out of date. One that follows reads
  // only whose the store is (see Durability.restore).
  //
  // What the tab held of its own is kept: the rows its page carried, and the batches of the new
  // user it still holds. The store adds the rest of that user's queue - a tab back with a user it
  // left takes up everything they left, the batches it released itself included, since its
  // counter has moved past them.
  //
  // Then a stream the server serves as the tab now stands. One that leads asks for sync from the
  // place the store gave it, or from nowhere: the stream it had may be serving the new user
  // already, but frames it sent while the tab joined were passed over (see
  // SyncStream.dropsFrame). One that follows closes the sync session its stream held, if it did.
  //
  // A newer follow, or the group ending, takes over from any point here.
  static async #moveGroup(owner, heldSync) {
    // A tab whose store already stopped has nothing to share with the new user's tabs, and joined,
    // it could lead them from memory. So it leaves the group it was in and goes on as a replica of
    // its own. It keeps its batches, as a tab that leads does when its store stops: the ones it
    // made since were never stored, and it is the only tab that can send them. The reconnect's
    // handshake hands it a pair of its own (see takeHandshake).
    if (Durability.mode !== "indexeddb") {
      Tabs.leave();

      if (Sse.isStarted) {
        Sse.reconnect();
      }

      return;
    }

    const visit = await Tabs.move(Durability.groupName(owner));

    if (visit === null) {
      return;
    }

    // A lead handed over from here on is taken at ready(), which opens its own stream (see
    // Tabs.#lead).
    const ledOnJoin = Tabs.leader;

    await Durability.load(() => Tabs.isVisit(visit));

    if (!Tabs.isVisit(visit)) {
      return;
    }

    // The store couldn't be read, or stopped while the tab moved: nothing left to share, so the tab
    // leads itself and lets go of the batches the store holds, as at boot. The tab leading the new
    // user's group sends those, or the next page load does. Kept, each would be sent twice, by this
    // tab and from the store under another pair, and neither would hear the other's answer. The ones
    // its actions sealed after the store stopped are kept: nothing else holds them (see
    // Batches.disown). Its filings settle first, since that is what tells the two apart. The other
    // tabs are told nothing, since the store failed only for this one.
    //
    // Its stream is a replica's of its own from here, served sync from no place, and it holds no
    // pair until that stream's handshake hands it one. Any fresh pair a handshake handed it while
    // it read goes too, so it switches to none: the reconnect below hands one for the stream it
    // goes on with.
    if (Durability.mode !== "indexeddb") {
      await Batches.recorded();

      if (!Tabs.isVisit(visit)) {
        return;
      }

      Tabs.leave();
      $.#holdNoPair();
      Batches.disown();

      if (Sse.isStarted) {
        Sse.reconnect();
      }

      return;
    }

    const resumed = Durability.restore(Tabs.leader, Tabs.leadsFromStore());

    SyncStream.syncCursor = resumed.cursor;
    SyncStream.placeIsWhole = resumed.placeIsWhole;
    SyncStream.scheduleRender();

    $.#resume(resumed);

    if (Sse.isStarted && (ledOnJoin || (!Tabs.leader && heldSync))) {
      Sse.reconnect();
    }
  }

  // A page arrived for another user than this tab holds. The stream in front of it can still be
  // serving the previous user, so its frames wait for a new one: a login made outside Hologram
  // announces nothing. The new one takes over the subscriptions the server keeps for the tab, and
  // opens once the mount is done, so that its handshake presents the receipts of the page now mounted
  // in case the server has none kept. The page's response carries no replica pair, so writes wait for
  // one (see followIdentity).
  static #followMountedIdentity(mountData) {
    $.followIdentity({
      actorEntityId: mountData.actorEntityId,
      actorKey: mountData.actorKey,
      identityTag: IdentityTracker.tag,
    });

    SyncStream.awaitingIdentity = true;

    $.#reconnectsAfterMount = Sse.isStarted;
  }

  // Called by every page mount but a restored page's (see mountRestoredPage): the page that showed
  // what is on screen was left. Its last ready answers go (see answerDerivedQuery), since a mounted
  // page never shows what the page before it did, and so do the lazy queries it kept open, with the
  // mounted page's first render.
  static leavePage() {
    $.#leaveScreen();

    LocalDatabase.dropAnswers();
  }

  // The sync kinds the stream delivers (see SyncStream.listen). A tab the server refused an
  // identity shows its pair only on a handshake, so when the signed-in user changes it asks again,
  // since its owner may be back.
  static listenToStream(eventSource) {
    SyncStream.listen(eventSource);

    eventSource.addEventListener("sync_resync", (event) => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (JSON.parse(event.data).reason === "identity" && Replica.mintRefused) {
        Sse.askForReplica();
      }
    });
  }

  // Called by the mount of a page restored from its snapshot, which no mount data comes with. The
  // page starts with the last ready answers its snapshot saved, in place of the left page's, so each
  // field shows what the page showed, not ready until its query is answered again.
  static mountRestoredPage() {
    $.#leaveScreen();

    LocalDatabase.mountAnswers();
  }

  // Called by every render: the rows the derived fields read are now the ones it computed them
  // from (see rowsChangedSinceRender).
  //
  // An action can compute the fields of a component that left the page, so what it kept since the
  // last finished render goes unless that render showed the field (see rendered).
  static markRendered() {
    SyncStream.rowsChangedSinceRender = false;

    if ($.#renderedSlots !== null) {
      LocalDatabase.keepAnswersOf($.#renderedSlots);
    }

    $.#answeredSlots = new Set();
    $.#shownQueries = new Map();
  }

  // Based on Stage.normalize/1
  static normalizeQuery(query) {
    return ManuallyPortedElixirHologramQueryStage["normalize/1"](query);
  }

  // Whether the given normalized term reads a lazy type (see QueryCheck).
  static readsLazyType(term) {
    return QueryCheck.readsLazyType(term);
  }

  // An action's writes are one batch: opened when it starts, sealed when it returns, discarded
  // when it raises. That is what makes "the writes of one action" need no bookkeeping from the app
  // - a DB verb writes to whichever batch is open, and there is one open only while an action
  // runs. Answers the batch, which the action names when it ends (see closeBatch).
  static openBatch(target) {
    return Batches.open(target);
  }

  // The last ready answers of the page on screen, for its snapshot to keep (see restoreAnswers).
  static pageAnswers() {
    return LocalDatabase.answerEntries();
  }

  // The carried counts the page on screen is showing, for its snapshot to keep (see restoreCounts).
  static pageCounts() {
    return [...LocalDatabase.countEntries($.#shownCounts), ...$.#unfiledCounts];
  }

  // The replica to name when asking for a page, or null with no write queued and none kept on top of a
  // page's answer: the page then says up to which of the replica's batches its rows include (see
  // Batches.landIncluded and PageAnswers.file).
  static queuedReplicaId() {
    return Batches.pendingCount() > 0 || QueryAnswers.hasOwnChanges()
      ? Replica.id
      : null;
  }

  // Why the given normalized term can't be a derived field's query, or null (see QueryCheck): what it
  // asks for that the browser may not hold, then a type it reads that sync never sends - in the
  // order the server refuses them.
  //
  // Asked of every derived query on every render, so the answer is kept by the term's spelling,
  // which names one query whatever object holds it. It depends only on the term, the model and the
  // synced types, so it starts over when either of the last two changes.
  static queryRefusal(term) {
    const syncedTypes = globalThis.Hologram.sync?.syncedTypes;
    const generation = Model.generation();
    const cache = DataLayer.#queryRefusals;

    if (
      cache.syncedTypes !== syncedTypes ||
      cache.generation !== generation ||
      cache.refusals.size >= QUERY_REFUSALS_LIMIT
    ) {
      DataLayer.#queryRefusals = {generation, refusals: new Map(), syncedTypes};
    }

    const refusals = DataLayer.#queryRefusals.refusals;
    const key = QuerySpelling.spell(term);

    // A shape the spelling doesn't know is marked with a "!", and two of them can spell alike, so
    // a term holding one is answered afresh rather than from the cache. A value holding a "!" is
    // too, which only costs the walk. So is one too long to keep.
    if (key.length > QUERY_REFUSAL_KEY_LIMIT || key.includes("!")) {
      return QueryCheck.refusal(term) ?? QueryCheck.unsyncedRefusal(term);
    }

    if (!refusals.has(key)) {
      refusals.set(
        key,
        QueryCheck.refusal(term) ?? QueryCheck.unsyncedRefusal(term),
      );
    }

    return refusals.get(key);
  }

  // Settles once what this tab's actions wrote is in the store, for a page about to be loaded afresh
  // (see Batches.recorded) - or after SAVE_WAIT_MS, whichever comes first. A store write that never
  // answers would otherwise leave a click on a link doing nothing at all.
  static saved() {
    let timer;

    return Promise.race([
      Batches.recorded(),
      new Promise((resolve) => {
        timer = setTimeout(resolve, SAVE_WAIT_MS);
      }),
    ]).finally(() => clearTimeout(timer));
  }

  // Whether a navigation loads the next page afresh: the server stopped serving this tab, and
  // in-app the next page would run the same code the server can no longer serve - or it serves the
  // tab across models, and in-app the next page would run the new build's code over this tab's
  // runtime and store (see SyncStream.servedAcrossModels). Only the first shows the reload notice.
  static stopped() {
    return SyncStream.isStopped() || SyncStream.servedAcrossModels();
  }

  // Called by every render that finished: the page is now rendered for the user this tab holds, and
  // a tab the server stopped serving says so to the person (see ReloadNotice). The last ready
  // answers of the fields it didn't show go: a component that left the page, like a closed popup,
  // starts with none when it is shown again. The lazy queries it did show are kept subscribed, with
  // the last ones the page showed before (see LazyQueries.show).
  static rendered() {
    $.isRenderedForPreviousUser = false;

    $.#renderedSlots = $.#answeredSlots;
    $.#answeredSlots = new Set();

    LocalDatabase.keepAnswersOf($.#renderedSlots);

    LazyQueries.show($.#shownQueries);

    // No field reads them any more, so this client's own writes are noted from here.
    for (const [key, term] of LazyQueries.recentTerms()) {
      if (term.cardinality !== "count" && LocalDatabase.isQueryAnswered(key)) {
        QueryAnswers.noteOwnChanges(key, term);
      }
    }

    QueryAnswers.notePageOwnChanges();

    ReloadNotice.update(SyncStream.isStopped());
  }

  // Replaces the stream when the mount that just ended moved this tab to another user (see
  // #followMountedIdentity). Called for a mount that raised too, which would otherwise leave the
  // tab on a stream whose frames it drops.
  static reconnectIfFollowed() {
    if ($.#reconnectsAfterMount) {
      $.#reconnectsAfterMount = false;

      Sse.reconnect();
    }
  }

  // Whether the tab holds an identity no stream has told it of, nor is about to (see
  // catchUpIdentity).
  static #needsCatchUp() {
    const tag = IdentityTracker.tag;

    return (
      Sse.isStarted &&
      tag !== null &&
      tag !== SyncStream.followedTag &&
      tag !== $.caughtUpTag &&
      !SyncStream.awaitingIdentity
    );
  }

  // Whether a new stream was opened to hear who the session serves (see catchUpIdentity). Nothing
  // else asks again if its handshake never answers.
  static catchesUp() {
    return $.caughtUpTag !== null;
  }

  // Whether the last handshake's cookie was behind the identity this tab follows, so writes wait
  // for the next handshake to bring one that isn't (see takeHandshake).
  static waitsForCookie() {
    return SyncStream.laggingCookie;
  }

  // Whether the server refused this tab's pair, and writes wait for a handshake to bring one to
  // switch to (see Replica.requestFresh).
  static awaitsFreshPair() {
    return Replica.awaitingFresh;
  }

  // Whether this tab followed a change of user and waits for a handshake to bring the new user's
  // pair: it dropped the previous user's, so it has none to show (see replicaToReplace).
  static awaitsPair() {
    return SyncStream.awaitingPair && Replica.id === null;
  }

  // The pair a stream handshake shows the server when this tab needs a new one, which it mints for
  // the same owner (see Replica.requestMint). A tab that followed a change of user holds none to
  // show, and takes the handshake's pair for the session as it stands (see takeHandshake).
  static replicaToReplace() {
    return Replica.withoutIdentity() && Replica.id !== null
      ? Replica.current()
      : null;
  }

  // Takes up what a previous page load left - the place to resume the stream from, the number to
  // count batches on from, and the batches it never managed to send - and answers nothing on every
  // visit after the first, since the runtime's page-script listener fires again on each
  // client-side navigation and this runs once per page visit.
  //
  // Only the first visit reads the store: a tab moving to another user's group takes up what it
  // reads itself (see #moveGroup), which a later visit landing between that read and its use
  // must not take instead.
  static restore() {
    const resumed = $.isStoreRestored
      ? null
      : Durability.restore(Tabs.leader, Tabs.leadsFromStore());

    $.isStoreRestored = true;

    if (resumed !== null) {
      SyncStream.syncCursor = resumed.cursor;
      SyncStream.placeIsWhole = resumed.placeIsWhole;
    }

    // What a snapshot restored before the first mount brought with it, now that the place is known.
    // Only then: filing trims the counts to the cap, and a page's own counts may go past it.
    if ($.#unfiledCounts.length > 0) {
      $.#fileCounts($.#unfiledCounts);
      $.#unfiledCounts = [];
    }

    $.reconnectIfFollowed();

    if (resumed === null) {
      $.#landKept();
    } else {
      $.#resume(resumed);
    }
  }

  // Judges the queue by what the pages mounted before the store was read said of their rows, for those
  // whose page's copy still stands (see LocalDatabase.keepApplied).
  static #landKept() {
    const rowKeysByApplied = new Map();

    for (const [rowKey, syncApplied] of LocalDatabase.takeApplied()) {
      if (!rowKeysByApplied.has(syncApplied)) {
        rowKeysByApplied.set(syncApplied, new Set());
      }

      rowKeysByApplied.get(syncApplied).add(rowKey);
    }

    for (const [syncApplied, rowKeys] of rowKeysByApplied) {
      Batches.landIncluded(syncApplied, rowKeys);
    }
  }

  // What a tab does with what its restore took up, at its first visit and after moving to another
  // user's group (see #moveGroup).
  static #resume(resumed) {
    // Nothing says which rebuild the pages mounted so far are to be judged by, as for one mounted
    // later with no place (see #markFiledRefilled). Before the tab that leads is told of the rows.
    if (resumed.cursor === null) {
      LocalDatabase.markCarriedRefilled();
    }

    Batches.resumeFrom(resumed.seq);
    Batches.adopt(resumed.batches);
    $.#landKept();

    // The rows just taken up can hold writes of a batch this tab holds unlanded, filed before the
    // move to another user's group, which promoted again would count a move twice.
    if (resumed.tookRows) {
      Batches.takeLanded(resumed.batches);
    }

    // Everything this tab starts with is in place, so what the group has said since may land on it
    // - and whatever arrived while it was starting up is applied now, in the order it arrived.
    Tabs.ready(resumed.readForeign);

    // And what the store could not tell it is asked for: what is complete, which nothing
    // writes down, and the place and the identity as they stand in the tab that has them.
    Tabs.post({kind: "joined"});

    // The third thing that wakes the sender, beside an action finishing and the stream opening.
    // It is needed rather than tidy: a tab that leads sends nothing before it is ready (see
    // Tabs.sends), so an action the mount ran flushed nothing, and the stream opens only after
    // this. Without it these batches would wait for the user to do something.
    Batches.flush();

    // And the sender of what older bundles left queued for this user.
    OldDatabases.drain();

    Batches.clearReplicaCookie();
  }

  // Puts back the batch of an action that resumes after it stopped at Task.await/1 (see
  // ActionLock).
  static resumeBatch(batch) {
    Batches.resume(batch);
  }

  // A page is about to be mounted from its snapshot, with the last ready answers the snapshot saved,
  // which the mount puts in place (see mountRestoredPage) and a save before then keeps.
  static restoreAnswers(entries) {
    LocalDatabase.restoreAnswers(entries ?? []);
  }

  // A page is back on screen from its snapshot, with the counts the snapshot saved. They are the
  // page's until its first render, so a save before then keeps them. Filing them brings back the
  // number of a page whose document has gone, and one this document let go of.
  //
  // Before this document has read its store, it can't tell whether it holds a place, so they wait
  // unfiled. A client holding a place finished a fill, so its own count beats a number from before
  // it, however old the snapshot is. A count the client has counted for itself isn't filed either
  // (see LocalDatabase.restoreCountEntries).
  static restoreCounts(entries) {
    $.#shownCounts = new Set((entries ?? []).map(([key]) => key));
    $.#unfiledCounts = [];

    if (!entries) {
      return;
    }

    if (!$.isStoreRestored) {
      $.#unfiledCounts = entries;
      return;
    }

    $.#fileCounts(entries);
  }

  static #fileCounts(entries) {
    if (SyncStream.syncCursor === null) {
      LocalDatabase.restoreCountEntries(entries);
    }
  }

  // Another page mounts, and what the render before it showed is the left page's.
  static #leaveScreen() {
    $.#renderedSlots = null;

    LazyQueries.pageLeft();
  }

  // Whether rows changed since the last render, which computed the derived fields from the rows it
  // saw - so an action about to read them knows to compute them again first.
  static rowsChangedSinceRender() {
    return SyncStream.rowsChangedSinceRender;
  }

  // Based on read_session_user/2 (renderer.ex)
  //
  // The session user's row as this client holds it, boxed the way the server hands it over as the
  // {Hologram, :user} context: the row of the user entity type whose id is the acting user's, or
  // nil when nobody is signed in or no such row is held. The client holds only rows its user may
  // read, so a row the read rules deny is nil here as it is on the server.
  //
  // Answered on every render rather than read from the context the page arrived with, so a write
  // to the row - this client's own or one the stream delivers - reaches every prop reading it.
  //
  // Looked up by id rather than run as a query: every render of every page asks, and a query
  // would scan the whole user table, which holds every user the session user may read. The answer
  // is the one the query would give - the row as the pending writes leave it, boxed with nothing
  // included.
  //
  // WARNING: must match read_session_user/2 (renderer.ex).
  static sessionUser() {
    const userEntity = globalThis.Hologram.sync.userEntity;
    const actorEntityId = LocalDatabase.actorEntityId;

    const row =
      actorEntityId === null
        ? null
        : LocalDatabase.getRow(userEntity, actorEntityId);

    // Compared as the query compares, since a table is a plain object: an id spelled like one of
    // its inherited members would find that member rather than a row.
    return row && row.id === actorEntityId
      ? Model.box(userEntity, row)
      : Type.nil();
  }

  // The sync session ends with its stream.
  static streamClosed() {
    LazyQueries.disconnected();
  }

  // The one signal that actually means the network is worth trying again. A batch whose send got
  // no answer is still pending, and this is what wakes the queue that stopped behind it.
  //
  // The handshake before it can have brought the pair a batch of an old database waits for, so this
  // wakes their sender too.
  static streamOpened() {
    Batches.flush();
    OldDatabases.drain();
  }

  // A batch whose tab closed before saying it filed one has nothing to wake the sender, so with
  // nobody acting it would sit in the store unsent. The stream's heartbeat is a clock this tab
  // already has, and it stops while offline, where there is nothing to send to anyway.
  //
  // Only with an empty queue, so a beat can never send a batch a second time. A queue holding one
  // may be sending it, waiting out a retry's backoff, holding it (see SyncStream.holdsWrites), or
  // stopped by a send that raised.
  static streamBeat() {
    if (Batches.pendingCount() === 0) {
      Batches.flush();
    }

    // Whatever the own queue holds, as it says nothing about the old databases. A run of theirs
    // never starts beside another, so a beat can't send a batch of theirs twice either.
    OldDatabases.beat();
  }

  // Takes the batch of an action that stops at Task.await/1 out of the slot, since another action
  // may run in full before this one resumes (see ActionLock).
  static suspendBatch() {
    Batches.suspend();
  }

  // Takes up the identity a stream handshake brought, if this tab asked for one, and wakes the
  // sender that was holding for it. Answers the sender's promise, so a page about to reload can let
  // it finish. A handshake that refused the pair it showed ends the asking, so the stream can open.
  //
  // The sender is woken too when the handshake put its own pair in use: the writes it held for a
  // pair have one now, and nothing else tells it.
  static takeReplica(replica, refused = false, presentedId = undefined) {
    const tookHandshakePair = $.#tookHandshakePair;
    const endedCookieHold = $.#endedCookieHold;
    $.#tookHandshakePair = false;
    $.#endedCookieHold = false;

    if (refused) {
      Replica.refuseMint(presentedId);
    } else if (Replica.takeMinted(replica)) {
      return Batches.flush();
    }

    return tookHandshakePair || endedCookieHold ? Batches.flush() : null;
  }

  // Whether the next stream handshake should ask the server for an identity (see
  // Replica.requestMint).
  static wantsReplica() {
    return Replica.awaitingMint;
  }

  // The slot the last ready answer of the given derived field is kept under, for the component
  // under the given cid.
  static #answerSlot(cid, module, name) {
    return `${Type.encodeMapKey(cid)}/${module}/${Type.atomToString(name)}`;
  }

  // What a render that handed a page over counted, for as long as this client's own database cannot
  // count for itself.
  //
  // A count has no rows behind it, so carrying rows cannot answer one: until the fill is complete
  // for the rows it counts, counting locally would count a pot that is still filling and report a
  // number climbing towards the truth. The markers say when that stops - one per entity type, once
  // the client holds every row of it it may see, and the whole pot's. A count reads the types the
  // server worked out for it when it counted (`syncCountTypes`, see Carry.collect_count/4), and the
  // client counts for itself once every one of them is marked, on whichever page and in whichever
  // tab. A count carried with no types waits for the whole pot.
  //
  // The rows of a client holding all of them can still be behind the page: a type stays marked while
  // the stream catches up. So the page's number comes first until then (see PageAnswers.count).
  //
  // The key names the component, the derived field and the query it ran, spelled the way the
  // server spells it (see QuerySpelling). The query holds every value it reads, so a row argument
  // whose field the query reads changing is a query the server never counted, and misses, while
  // one whose other fields change still finds the number. Two instances of one component running
  // one query share a number, which is the same number.
  //
  // WARNING: must match count_key/3 on the server (carry.ex).
  static #carriedCount(module, name, term) {
    if (term.cardinality !== "count") {
      return null;
    }

    // Every count is local once the client holds every row and has caught up with the pages, so no key
    // needs spelling - unless the bundle has lazy types, whose rows the client never holds all of (see
    // countsLocally).
    if (
      LocalDatabase.isAllSynced() &&
      !LocalDatabase.hasLazyTypes() &&
      !PageAnswers.hasCounts()
    ) {
      return null;
    }

    const key = `${module}/${Type.atomToString(name)}/${QuerySpelling.spell(term)}`;

    const counted = PageAnswers.count(key);

    if (counted !== null) {
      $.#shownCounts.add(key);

      return counted;
    }

    if (LocalDatabase.countsLocally(key)) {
      return null;
    }

    const carried = LocalDatabase.syncCounts[key] ?? null;

    if (carried !== null) {
      $.#shownCounts.add(key);
    }

    return carried;
  }

  // Whether the given term asks for one row by its id, which is held, with nothing lazy included:
  // the row is all of its answer, and a held row gets every change and drop like any other.
  static #isHeldById(term) {
    if (
      term.cardinality !== "one" ||
      term.filter.length !== 1 ||
      Number(term.skip ?? 0) !== 0
    ) {
      return false;
    }

    const clause = term.filter[0];

    if (
      !Array.isArray(clause) ||
      clause[0] !== "id" ||
      clause[1] !== "==" ||
      (typeof clause[2] !== "string" && typeof clause[2] !== "number")
    ) {
      return false;
    }

    return (
      LocalDatabase.getRow(term.entity, clause[2]) !== null &&
      !QueryCheck.includeTypes(term).some((type) =>
        LocalDatabase.isLazyType(type),
      )
    );
  }

  // The field's last ready answer kept under the given slot, read over the held rows it named, or
  // the empty value of the given term's kind when there is none (see answerDerivedQuery).
  static #keptValue(slot, term) {
    const kept = slot === null ? null : LocalDatabase.keptAnswer(slot);

    if (kept === null) {
      return term.cardinality === "set" ? Type.list() : Type.nil();
    }

    if (Object.hasOwn(kept, "count")) {
      return Type.integer(kept.count);
    }

    return Model.boxResult(
      kept.term,
      QueryKernel.runIds(kept.term, kept.rootIds),
    );
  }

  // The number kept current for the given term, when it is a lazy count and has one, or null.
  static #liveCount(key, term) {
    return key !== null && term.cardinality === "count"
      ? LocalDatabase.liveCount(key)
      : null;
  }

  // The key of the given term when it reads a lazy type, or null: the term's spelling, without the
  // module or the field, so fields running one query share it (see QuerySpelling.spell).
  static #lazyKey(term) {
    return QueryCheck.readsLazyType(term) ? QuerySpelling.spell(term) : null;
  }

  // The answer to the given lazy term under the given key when it is ready, or NOT_READY. It is
  // ready when it is carried - a page's render answered it in full - or ready, read in full for this
  // tab, and then it is the rows it was answered with, in their order: other held rows may match it
  // too and shift its window. Only what this client's own writes change of it is worked out here,
  // where the answer doesn't cover them (see LocalDatabase.queryOwnIds). A count is ready only when
  // it is live or carried (see #liveCount and #carriedCount). And a term asking for one held row by
  // its id is ready at once.
  static #readyResult(key, term) {
    if (term.cardinality === "count") {
      return NOT_READY;
    }

    // Before the carried rows, since a row created or loaded after a render that found none is the
    // answer all the same.
    if ($.#isHeldById(term)) {
      return QueryAnswers.heldById(term);
    }

    return LocalDatabase.isQueryAnswered(key)
      ? QueryAnswers.lazy(key, term)
      : NOT_READY;
  }

  // The ids of the rows of the given unboxed result of the given term, in order.
  static #rootIds(term, result) {
    if (term.cardinality === "one") {
      return result === null ? [] : [result.row.id];
    }

    return result.map((node) => node.row.id);
  }
}

const $ = DataLayer;
