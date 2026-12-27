/* eslint-disable hologram/no-term-field-access -- BroadcastChannel message events and stored records, not terms */
"use strict";

import Batches from "./batches.mjs";
import Clock from "./clock.mjs";
import Durability from "./durability.mjs";
import LazyQueries from "./lazy_queries.mjs";
import LocalDatabase from "./local_database.mjs";
import Logger from "./logger.mjs";
import OldDatabases from "./old_databases.mjs";
import PageAnswers from "./page_answers.mjs";
import Replica from "./replica.mjs";
import Sse from "./sse.mjs";
import SyncStream from "./sync_stream.mjs";

// The tabs of one replica, and which of them speaks to the server for the rest.
//
// Two tabs of one app are two views onto ONE browser's copy of the data: they share the stored
// rows, the queue of writes waiting to go out, and the identity those writes are numbered under.
// What they must not share is the WORK - two streams download every frame twice, and two senders
// can spend one number on two different batches. So one tab of a group leads: it holds the sync
// stream and sends the queue, and hands what it receives to the others over a channel they all
// listen on.
//
// The election is a Web Lock held for the life of the leader, and it is the browser that runs it
// rather than any bookkeeping of ours. A tab asks for the group's lock; granted, it leads, and it
// keeps the lock by never finishing. Refused, it follows and asks again WITHOUT giving up - which
// is a queue the browser grants in request order, so when the leading tab is closed, crashes or
// goes elsewhere, the browser hands the group to whichever tab has waited longest. No heartbeat,
// no timeout, and nothing ever asks whether the leader is still alive: the browser is the one
// thing that knows, and a granted lock is how it says so.
//
// A GROUP is one database and one user. Tabs on different models or sync protocols cannot share a
// database - each pair has one of its own - and tabs under different users cannot share a leader,
// because a leader can only send what the session it holds is allowed to send.
//
// A tab in no group LEADS ITSELF, which is what keeps every single-tab case exactly what it was
// before any of this: joining is what makes a tab a follower, and nothing else does.

// What a tab that has not finished starting up holds rather than acts on, because each of these
// lands ON something the tab has not taken up yet, or asks for what it does not hold yet - see
// `#deliver`.
const HELD_UNTIL_READY = new Set([
  "answered",
  "frame",
  "held",
  "joined",
  "query",
  "sealed",
  "session",
  "shown",
  "state",
]);

// What only the tab that leads posts, so what a tab that leads hears of it is the tab before it
// still speaking - see `#deliver`.
const SPOKEN_BY_THE_LEADER = new Set([
  "frame",
  "held",
  "query",
  "session",
  "state",
]);

// The server starting over because somebody else signed in - the one start-over it says only once,
// to the stream it happened on, and the one that drops rows rather than leaving them readable until
// the refill ends.
const startsOverForSomebodyElse = (message) =>
  message.kind === "frame" &&
  message.event === "sync_resync" &&
  message.frame.reason === "identity";

export default class Tabs {
  static leader = true;

  // Whether this tab is still settling where the lead it took starts from - while it checks the
  // store against what it holds (see #lead), or holds a lead the group handed it before it was
  // ready to take it (see #wait). A stream opened meanwhile is not served sync.
  static takingLead = false;

  // The group this tab belongs to, and nothing when it belongs to none.
  static name = null;

  static #channel = null;

  // What arrived before this tab had finished starting up, or while it reads the store again (see
  // #takeStore) or leaves a leader of other types (see #partOverTypes), and has to wait for it, in
  // the order it arrived (see #deliver).
  static #held = [];

  // The lock request that IS this tab's leadership - answered once the lock has really been let
  // go, which is what makes leaving something a caller can wait for.
  static #holding = null;

  // Whether the group became this tab's to lead while it was still starting up, or reading the
  // store again, or leaving a leader of other types, so it takes the lead once it is ready (see
  // #wait).
  static #leadWhenReady = false;

  static #onLead = null;

  static #onMessage = null;

  // The messages waiting their turn, as one chain - see post().
  static #posting = Promise.resolve();

  // How many messages are on that chain.
  static #queued = 0;

  // Whether this tab follows and found another user's store at its restore, so it holds none of
  // what the group's leader stored, and the group hasn't yet said what that means (see #takeState).
  static #readForeign = false;

  // Whether this tab has taken up what it holds and can be told what the server said.
  static #ready = false;

  // This tab's presence in its group, held as a lock of its own from its first word about what it
  // shows until it leaves or closes, which is how the tab that leads knows (see postShown): the
  // promise of the lock, and what lets go of it.
  static #presence = null;

  static #release = null;

  static #releasePresence = null;

  // What the group tells this tab from the others by, one per visit.
  static #tab = null;

  // Which visit to a group a waiting lock request belongs to. A tab that leaves while waiting calls
  // the request off (see leave), but can have been granted the lock in the same turn, and taking
  // the lead of whatever group it has joined SINCE on the strength of a request it made for one it
  // has left is exactly wrong. So it's checked when the request fires too.
  static #token = null;

  // What calls off the request this tab waits for the group's lock with (see #wait).
  static #waiting = null;

  // Whether the group became this tab's to lead and the identity it sends under is not written
  // down yet (see #lead), so it sends nothing.
  static #unrecorded = false;

  // The group is over for this tab, because what made it a member is gone: with no store there is
  // nowhere to file a batch and nothing to share, so it goes back to being a replica of its own -
  // which is exactly what a tab is in a browser that never had storage at all.
  //
  // A tab that was LEADING keeps the identity and the queue, unless it steps down. Those batches
  // were numbered under that identity, and a tab that leads after it sends the same ones under the
  // same numbers, which the server answers from its record.
  //
  // A tab that followed asks the server for an identity of its own, lets go of the batches the store
  // holds, keeps the ones it doesn't (see Batches.disown), and opens a stream of its own - which it
  // needs, because the frames it was being handed stop here. The page's pair won't do: a browser
  // can serve one cached page to two tabs, and the store can hold it.
  // A tab still starting up has no stream to replace: the one its page opens after the mount
  // greets the server as the replica of its own it now is, and opening one before the mount would
  // greet it with none of the page's subscriptions (see where the page starts it, in
  // PageMount.mountWhenReady).
  //
  // The group can hand the lead to a tab that has not taken it yet - one still starting, reading
  // the store again (see #takeStore), or waiting on the store's answer (see #lead). It holds the
  // lock, so it is the tab that sends the queue, and keeps it with the identity (a tab still
  // starting holds neither yet: the stored queue waits for the next page load, see
  // Durability.detach); but its stream is still a follower's, which the server serves no sync on,
  // so it opens one of its own as a follower would.
  //
  // And a tab that is not ready holds no place it can greet the server from: what it held is
  // dropped as it leaves, and a tab reading the store again was doing so because its place was in
  // doubt. So it greets from nowhere, and is filled again. Dropped as given up, which says it held a
  // whole pot when the place was one (see SyncStream.giveUpPlace). A tab parting from a leader of
  // other types dropped it as it stopped being ready (see #partOverTypes).
  //
  // `asFollower` is for a tab that led and leaves the identity and the queue to the next one (see
  // stepDown).
  //
  // Answers once the lock is really gone, the way leaving does - which is what lets anything
  // waiting on this tab's place in the group wait for it rather than for a moment.
  static dissolve({asFollower = false} = {}) {
    if (Tabs.name === null) {
      return Promise.resolve();
    }

    const followed = !Tabs.leader || asFollower;
    const untaken = Tabs.#leadWhenReady || Tabs.takingLead;

    if (!Tabs.#ready) {
      SyncStream.giveUpPlace();
    }

    const released = Tabs.leave();

    if (followed) {
      Batches.disown();

      // A tab that followed to another user holds no pair (see DataLayer.followIdentity), so it
      // shows none, and its handshake's pair for the session as it stands is minted for it alone
      // (see DataLayer.takeHandshake).
      Replica.requestMint();
    }

    if ((followed || untaken) && Sse.isStarted) {
      Sse.reconnect();
    }

    // A tab that followed sends for itself from here on, and may hold a write the store never took.
    Batches.flush();

    return released;
  }

  // This tab could not write to the store it shares, so it leaves the group.
  //
  // A tab that led has wiped the rows and the place for the whole browser, so the others are told.
  // A tab that followed writes neither, so its failure leaves them true and the group carries on
  // without it. If the disk really is full, the leader's next write fails and ends the group.
  //
  // Posted straight on the channel rather than through `post`: a message waiting behind a store
  // write goes nowhere once the tab leaves, and this one has to arrive.
  static storeLost() {
    if (Tabs.leader) {
      try {
        Tabs.#channel?.postMessage({kind: "storage_failed"});
      } catch {
        // A channel that can't take it has nobody listening through it.
      }
    }

    return Tabs.dissolve();
  }

  // Whether another tab waits to lead this tab's group, so there's one to hand it to. The browser
  // is asked rather than the tabs: a waiting request for the group's lock is a tab that takes the
  // lead the moment it's let go. A tab that left calls its request off (see leave).
  //
  // A browser that can't say counts as nobody waiting.
  static async someoneWaitsToLead() {
    if (Tabs.name === null) {
      return false;
    }

    const name = `${Tabs.name}.leader`;

    try {
      const {pending} = await navigator.locks.query();

      return pending.some((request) => request.name === name);
    } catch {
      return false;
    }
  }

  // This tab leads and can no longer read the store it shares, so it hands its group to another tab
  // (see Durability.readLost).
  //
  // The next leader sends under the group's identity and takes the stored batches from the queue,
  // so this tab leaves both to it and goes the way a tab that followed does (see dissolve). Kept,
  // two tabs would send under one identity. The rows those batches wrote go off the screen.
  //
  // Nothing is posted: the store is still true for the other tabs, which go on using it.
  static stepDown() {
    const released = Tabs.dissolve({asFollower: true});

    SyncStream.scheduleRender();

    return released;
  }

  // Joins the group, answering whether this tab leads it.
  //
  // Awaited at startup, before the store is read, so nothing the group says in between is missed
  // (see DataLayer.boot). And before the mount and before the stream opens, which is what
  // `ifAvailable` buys: it asks whether the lock is free and answers at once either way, rather
  // than waiting for one somebody else holds for as long as their tab is open. So the first tab of
  // a group greets the server with sync on its first connect, and a follower never opens a sync
  // session it would have to drop a moment later.
  static async join(name, {onLead, onMessage}) {
    // A browser that cannot hold a lock, or cannot carry a message between tabs, has no group to
    // join: this tab leads itself and speaks for nobody, which is what every tab there does. Its
    // database is in memory mode for the same reason, so the tabs of such a browser share nothing
    // and there is nothing for this one to coordinate.
    if (
      typeof BroadcastChannel !== "function" ||
      !globalThis.navigator?.locks
    ) {
      Logger.debug(
        "Hologram: this browser cannot coordinate its tabs, this one syncs on its own",
      );

      Tabs.leader = true;

      return true;
    }

    const token = {};

    Tabs.#held = [];
    Tabs.#leadWhenReady = false;
    Tabs.#onLead = onLead ?? Tabs.#lead;
    Tabs.#readForeign = false;
    Tabs.#ready = false;
    Tabs.#tab = crypto.randomUUID();
    Tabs.#token = token;
    Tabs.#unrecorded = false;
    Tabs.name = name;

    // Leading nothing until the lock says otherwise: a tab in no group leads itself, but one asking
    // to join speaks for nobody yet. A group that dissolves during the ask takes this tab for one
    // that was following, which is what it was: it was never the one sending (see dissolve).
    Tabs.leader = false;

    Tabs.#onMessage = onMessage ?? Tabs.receive;

    Tabs.#channel = new BroadcastChannel(name);
    Tabs.#channel.onmessage = (event) => Tabs.#deliver(event.data);

    let answer;

    const granted = new Promise((resolve) => {
      answer = resolve;
    });

    // The request's OWN promise is not what is awaited here: for a tab that gets the lock it does
    // not settle until the lock is let go, which is the whole life of the leader. What the grant
    // is worth is known inside the callback, and that is what travels out.
    Tabs.#holding = navigator.locks.request(
      `${name}.leader`,
      {ifAvailable: true},
      (lock) => {
        answer(lock !== null);

        // Not held for a visit that has ended: a lock nothing will ever let go of would leave the
        // group with no tab that can lead it.
        if (lock === null || Tabs.#token !== token) {
          return;
        }

        return Tabs.#hold();
      },
    );

    const leads = await granted;

    // Left while asking - the group dissolved under it, a store failure another tab reported - so
    // this tab leads itself, which is what leaving made it.
    if (Tabs.#token !== token) {
      return Tabs.leader;
    }

    Tabs.leader = leads;

    // A tab that leads says what it holds only once it is ready, which is when it holds it (see
    // ready()).
    if (!Tabs.leader) {
      Tabs.#wait(name, token);
    }

    return Tabs.leader;
  }

  // Whether a message waits behind a store write (see post).
  static hasQueued() {
    return Tabs.#queued > 0;
  }

  // Gives up the group: the lock goes, so the tab that has waited longest takes the lead, and the
  // channel goes with it. Answers once the lock has really been released, which a follower's
  // leaving does not have to wait for - it holds none. Its waiting request is called off, so the
  // tab that leads doesn't take it for a tab it can hand the lead to (see someoneWaitsToLead).
  static leave() {
    const inGroup = Tabs.name !== null;
    const led = Tabs.leader;
    const released = led ? (Tabs.#holding ?? Promise.resolve()) : null;

    Tabs.#release?.();
    Tabs.#waiting?.abort();
    Tabs.#releasePresence?.();
    Tabs.#channel?.close();

    Tabs.#channel = null;
    Tabs.#held = [];
    Tabs.#holding = null;
    Tabs.#leadWhenReady = false;
    Tabs.#onLead = null;
    Tabs.#onMessage = null;
    Tabs.#posting = Promise.resolve();
    Tabs.#presence = null;
    Tabs.#queued = 0;
    Tabs.#readForeign = false;
    Tabs.#ready = false;
    Tabs.#release = null;
    Tabs.#releasePresence = null;
    Tabs.#tab = null;
    Tabs.#token = null;
    Tabs.#unrecorded = false;
    Tabs.#waiting = null;

    Tabs.leader = true;
    Tabs.name = null;
    Tabs.takingLead = false;

    if (inGroup) {
      LazyQueries.leftGroup(led);
    }

    return released ?? Promise.resolve();
  }

  // Leaves this tab's group for the given one, keeping the handlers, for a tab that followed the
  // session to another user (see DataLayer.followIdentity). Answers the visit to the new group, or
  // nothing when a newer move or the group ending took the tab elsewhere while it joined. A tab in
  // no group stays in none.
  //
  // The tab is starting up again in the new group: what the group says is held until it has read
  // the store again (see ready()), and its stream is served no sync until then, the same as while a
  // lead is being settled (see takingLead). A frame stored in that window would land under a claim
  // this tab hasn't judged, and give the stream a place to greet from that the tab never filled.
  static async move(name) {
    if (Tabs.name === null) {
      return null;
    }

    const handlers = {onLead: Tabs.#onLead, onMessage: Tabs.#onMessage};

    Tabs.leave();

    const joining = Tabs.join(name, handlers);
    const visit = Tabs.#token;

    Tabs.takingLead = true;

    await joining;

    return Tabs.isVisit(visit) ? visit : null;
  }

  // The visit to a group this tab is on, or null outside one (see isVisit).
  static get visit() {
    return Tabs.#token;
  }

  // Whether the given visit to a group is the one this tab is on (see move).
  static isVisit(visit) {
    return visit !== null && Tabs.#token === visit;
  }

  // What the group's messages mean, and the whole of what one tab does on hearing another.
  //
  // Public so a test can drive it without a channel, and because `join` hands it to the channel as
  // the handler when a caller names none - which is every caller but a test.
  static receive(message) {
    switch (message.kind) {
      // What the server said about a batch, on its way to every tab that is holding one. A tab
      // that holds it promotes or rolls it back; a tab that does not only keeps its number.
      //
      // A tab that holds it filed also deletes its record, as the sender does. The sender may close
      // before its own delete lands, and the record would then go out again on the next load. The
      // delete is the same one in every tab, so whichever lands first is the one that counts. Only
      // a batch held filed, since that is what makes the record under its number this batch: a
      // filing still in flight has its number but may not get the record, and a number this tab
      // doesn't hold can be another tab's batch the store has not sent yet.
      case "answered": {
        const filed = Batches.pending.some(
          (held) => held.seq === message.seq && held.filed === true,
        );

        Batches.settle(message.seq, message.answer);

        if (filed) {
          Durability.forgetBatch(message.seq);
        }

        return;
      }

      // What the tab holding the stream was told, applied here to this tab's own memory, whichever
      // page this tab is on: what a frame says is about the rows this browser holds. Nothing is
      // stored: the tab that received it wrote it down already, and one store written by two tabs
      // is two tabs racing over one place.
      //
      // A start-over answers a tab that found another user's store: the whole fill is on its way
      // to it, so it holds everything the leader stores from here (see #takeState). Until one does,
      // a marker is passed over, since it would call rows whole that this tab never got. The
      // leader's messages arrive in order, so the state that settles it includes the marker.
      //
      // A marker or a stop from a tab that declares other types lazy is passed over too. The state
      // that follows takes this tab out of the group (see #takeState). Any other frame from it, or
      // from a tab of an earlier build, which names no types, is applied, but its rows can be
      // partial here, so the place it leaves isn't a whole pot (see SyncStream.placeIsWhole).
      //
      // So is one from a tab whose stream doesn't serve this tab's synced types (see #isUnserving),
      // in any role: a tab handed the lead while it started replays it, and a marker would sweep
      // its page's carried rows of a type the leader's stream never sent. The frame's model is
      // noted first, since it can be what says so. A tab that follows then leaves the group (see
      // #partOverTypes), after the frame, so a start-over for somebody else signing in is applied
      // first. Not only once the state says so: a tab applies frames before it asks for the state,
      // and the lead can pass to such a tab after this one heard the state of another.
      //
      // And so is a stop over the model or the lazy types from a tab that syncs a type this tab
      // doesn't (see #isStopOverOtherTypes), since it can be over that type.
      case "frame": {
        SyncStream.noteServedModel(message.frame.data_model_digest);

        const unserving =
          Tabs.#isUnserving(message) ||
          (message.event === "sync_reload" &&
            Tabs.#isStopOverOtherTypes(message.frame.reason, message));

        Tabs.#takeFrame(message, unserving);

        if (unserving && !Tabs.leader) {
          Tabs.#partOverTypes();
        }

        return;
      }

      // The rows the session of the tab that leads found this browser may read, what it answered
      // about a lazy query, and whether it serves the group: what the leader's own stream told it,
      // and only a tab that follows takes. One handed the lead while it started can hold them, and
      // its own session will say.
      case "held":
        if (!Tabs.leader) {
          SyncStream.receiveGroupHeld(
            message.ids,
            message.links,
            message.records,
            message.landed,
            message.inverses,
          );

          // As with a frame.
          if (message.writeId !== undefined) {
            Durability.noteWrite(message.writeId);
          }
        }

        return;

      case "query":
        if (!Tabs.leader) {
          SyncStream.receiveQuery(message.frame);
        }

        return;

      case "session":
        if (!Tabs.leader) {
          LazyQueries.groupSession(message.served);
        }

        return;

      // What another tab shows, for the tab that asks for it. The state a tab taking the lead posts
      // has it said again (see #takeState), so one heard before the lead is passed over.
      case "shown":
        if (
          Tabs.leader &&
          LazyQueries.takeTab(
            message.tab,
            message.queries,
            message.rows,
            message.anew,
            message.rebuildSeq,
            message.landed,
          )
        ) {
          Tabs.#watch(message.tab);
        }

        return;

      // A tab that has finished starting up, asking for what the store could not tell it: what is
      // complete, which nothing writes down, and the place and the identity as they stand now.
      // Answered by the tab that has them - and not while it is still settling where its lead
      // starts from, since the place it holds then may be about to go (see #lead), which says
      // what it holds once that is settled. Heard only once this tab is ready itself: before
      // then it holds neither (see #deliver).
      case "joined":
        if (Tabs.leader && !Tabs.takingLead) {
          Tabs.postState();
        }

        return;

      // A batch another tab has just filed. Taken up here so this tab folds it too - two views of
      // one browser's data disagreeing about a write the same person just made is the thing the
      // group exists to prevent - and, in the tab that sends, sent without waiting to read the
      // store again. Heard only once this tab is ready (see #deliver).
      case "sealed":
        Batches.adopt([message.record]);

        if (Tabs.leader) {
          Batches.flush();
        }

        return;

      case "state":
        Tabs.#takeState(message);

        return;

      // The tab that led could not write, and what it wiped it wiped for the whole browser: the
      // rows and the place they were dated at are gone from a store every tab of the group shares.
      // So this tab stops using it too, and the group ends, because what made it one was the store.
      //
      // Except in a tab that leads by now. The lock reached it after that wipe, so it finds a store
      // with no place and starts over (see #lead), as it does when a leader simply closes.
      case "storage_failed":
        if (!Tabs.leader) {
          Durability.detach();
          Tabs.dissolve();
        }

        return;
    }
  }

  // Says something to every OTHER tab of the group: a channel never delivers to the tab that
  // posted, so nothing here needs to know which tab it is. Silent outside a group.
  //
  // `after` is the store write the message is about - a frame's rows, a marker's place - and the
  // message goes out only once that write has committed. Posted at once, a frame could reach the
  // other tabs and then be lost from the store by this tab closing before the write landed: the
  // tabs that heard it would hold it, a tab that started meanwhile and read the store would not,
  // and nothing would ever send it that tab again. Posted after, a frame the store lost was heard
  // by nobody either, so the tab that leads next greets the server from the place before it, and
  // the server sends it again.
  //
  // Whatever follows a message that is waiting waits behind it, written or not, in the order it was
  // posted: a state naming a place, or a marker saying a type is complete, must not reach a tab
  // ahead of the rows it vouches for. With nothing waiting, a message goes out at once, as every
  // message did before.
  //
  // A message waiting when this tab leaves the group goes nowhere - it was about a group this tab
  // no longer speaks for.
  static post(message, after = null) {
    const channel = Tabs.#channel;

    if (channel === null) {
      return;
    }

    if (after === null && Tabs.#queued === 0) {
      channel.postMessage(message);

      return;
    }

    Tabs.#queued += 1;

    // A write that fails still lets its message go, and nothing on the way may throw: the chain is
    // every message this tab will post, and one that broke would silence it for good - or, broken
    // at one link, let the next one past a write it was waiting for. The write is settled as it
    // arrives rather than when its turn comes, so one that fails early is not reported as unseen.
    const written = Promise.resolve(after).catch(() => {});

    Tabs.#posting = Tabs.#posting
      .then(() => written)
      .then(() => {
        if (channel !== Tabs.#channel) {
          return;
        }

        Tabs.#queued -= 1;

        try {
          channel.postMessage(message);
        } catch (error) {
          Logger.debug(
            `Hologram: a message to the other tabs failed (${error})`,
          );
        }
      })
      // What a message's getter threw can be something a string can't hold, like a Symbol, so even
      // saying it failed can throw.
      .catch(() => {});
  }

  // Says something to the other tabs at once, ahead of anything `post` has waiting. For the tab
  // sending a batch, announcing it: that has to reach them before any frame or answer about it, and
  // it vouches for nothing waiting ahead of it, since the batch is already in the store.
  static postNow(message) {
    Tabs.#channel?.postMessage(message);
  }

  // Tells the tab that leads which lazy queries this tab keeps open, with the rows its pages carried
  // and this tab's marks on them (see LazyQueries.takeTab). Said only once this tab's presence is
  // held, since the leader takes the lock being free as the tab being gone.
  static postShown(queries, rows, anew, landed) {
    if (Tabs.name !== null) {
      Tabs.post(
        {
          anew,
          kind: "shown",
          landed,
          queries,
          rebuildSeq: LocalDatabase.rebuildSeqOf(SyncStream.syncCursor),
          rows,
          tab: Tabs.#tab,
        },
        Tabs.#present(),
      );
    }
  }

  // This tab has everything it starts with - the rows its own page carried, and what a previous
  // page load left in the browser - so what the server has said since may land on it now. Whatever
  // was held goes through in the order it arrived, and then a lead the group handed this tab while
  // it was starting is taken, from the place it now holds. The same again once a tab that follows
  // has read the store again (see #takeStore).
  //
  // Except where a tab that leads starts from NOWHERE. A tab that leads with no place asks the
  // server for everything (see #lead), and what it held is then the tail of a fill that began
  // before it was listening - the head of that fill was in the store, which its restore refused for
  // having no place (or for belonging to somebody else). Replayed, the tail's marker would give it
  // a place and call the pot complete over the tail's rows alone, and the lead would then write
  // exactly that to the store. So the frames and the group's state go: the fill repeats the rows,
  // and the stream repeats a stop and the rules. Three things stay. The batches other tabs filed
  // and the answers to them are about the queue, which the new fill does not replace. And a
  // start-over because somebody else signed in is said only once, and drops at once every row the
  // previous person may see - any this tab's own page carried for them included, which the new
  // fill would leave readable until it ends.
  //
  // The first tab of a group can hold something too: what the tab before it said, closing while
  // this one joined, with nobody else waiting for the lock. With no place it starts from nowhere,
  // as above. With one, it read the store after that tab let go of the lock, so after everything
  // it wrote down - its identity included. So the group's state goes: the identity it names can be
  // older than the store's (a refused one replaced just before that tab closed), and its stream
  // brings what is complete, the rules and a stop, as it does for any first tab. The frames stay:
  // a batch that tab filed and the answer to it are replayed in order, and the frame that landed
  // the batch marks it before the answer, which then leaves those writes alone - or, where the
  // answer came first, writes the server's values over what the answer applied again. A frame
  // older than the store moves the place back until the stream brings it forward again.
  //
  // A tab taking the lead takes the identity the group's state names first, as the state would
  // have given it: it is the one the queue was numbered under, and the store can lack it - read
  // before the tab that led had written it down, and then written over by this tab's restore with
  // its page's pair. A tab that held no state keeps the pair its restore settled on. Either way
  // #lead writes down the identity before anything is sent under it.
  //
  // A request for the state is never replayed, whoever this tab is. A tab that follows answers
  // none. A tab taking the lead says what it holds once the lead is settled (see #lead) - and a
  // request replayed ahead of that would be answered with the place from before the repair, which
  // is the window `takingLead` keeps it out of. And a tab that already leads, the first tab of its
  // group, says what it holds here, for the first time and once for every tab that asked: nothing
  // else prompts it before its stream first serves it.
  //
  // `readForeign` says the restore found another user's store and took nothing from it.
  static ready(readForeign = false) {
    Tabs.#readForeign = readForeign === true;

    const lead = Tabs.#leadWhenReady;
    const fromNowhere = Tabs.leader && SyncStream.syncCursor === null;
    const first = Tabs.leader && !lead;

    // A state passed over below still says what model the server runs, which is no claim about
    // the rows, and a returning tab's own first frame names none (see SyncStream.markServedBy).
    for (const message of Tabs.#held) {
      if (message.kind === "state") {
        SyncStream.noteServedModel(message.servedDataModelDigest);
      }
    }

    const held = Tabs.#held.filter((message) => {
      if (fromNowhere) {
        return (
          message.kind === "answered" ||
          message.kind === "sealed" ||
          startsOverForSomebodyElse(message)
        );
      }

      if (first && message.kind === "state") {
        return false;
      }

      return message.kind !== "joined";
    });

    if (lead) {
      Tabs.#adoptGroupIdentity(Tabs.#held);
    }

    Tabs.#held = [];
    Tabs.#ready = true;

    for (const [index, message] of held.entries()) {
      // One message that cannot be taken does not cost the tab the rest, or the lead: what it held
      // is gone from #held already, and a lead not taken leaves the group with nobody sending. The
      // failure is reported as any uncaught one is, once this is done.
      try {
        Tabs.#onMessage(message);
      } catch (error) {
        queueMicrotask(() => {
          throw error;
        });
      }

      // A state that sent this tab back to the store (see #takeStore): what follows it is about
      // what the read brings, so it waits for the read. Or a state or a frame that has it leave a
      // leader of other types (see #partOverTypes), and what follows goes with the group. Only a
      // tab that follows does either, so there is no lead to carry over - one the group hands it
      // meanwhile is taken by the ready() that ends it (see #wait), which takes it from nowhere
      // when the read failed or the tab was leaving.
      if (!Tabs.#ready) {
        Tabs.#held = held.slice(index + 1);

        return;
      }
    }

    // Cleared only now: a message above can lose the store and end the group, and the tab then
    // needs a stream of its own, since it hasn't taken this lead (see dissolve). A tab that moved
    // to another group held its stream back from sync until now too (see move).
    Tabs.takingLead = false;

    if (lead) {
      Tabs.#leadWhenReady = false;
      Tabs.#onLead();
    } else if (Tabs.leader) {
      Tabs.postState();
    }
  }

  // Whether this tab sends the queue: it leads, has taken up the identity, the counter and the
  // batches the store held (see ready()), and the store holds the identity it sends under (see
  // #lead). A tab leading before its restore would send what it read of the queue under its page's
  // own identity, and one sending before the write would leave a reload to send the same batch
  // again under another. A tab in no group has nothing to wait for - it never joined, or it left
  // and leads itself.
  static sends() {
    return (
      Tabs.leader && (Tabs.name === null || (Tabs.#ready && !Tabs.#unrecorded))
    );
  }

  // Whether this tab leads and its stream greets the server from the place it read in the store, or
  // from an earlier one or nowhere, which brings more again. A lead the group handed it while it
  // was starting is taken only once it is ready, after what it held is replayed, which can move its
  // place past the store's (see ready()). A tab that led from its join read the store after any tab
  // before it was done writing, so a frame it replays moves its place no further than the store's.
  static leadsFromStore() {
    return Tabs.leader && !Tabs.#leadWhenReady;
  }

  // Acted on as it arrives, or held until this tab has taken up what it starts with - the rows its
  // own page carried, which go in at the mount, and the rows and batches the browser had stored,
  // which go in just after it. Held the same way while a tab that follows reads the store again
  // (see #takeStore).
  //
  // These kinds wait, each because it lands on something that is not there yet, or asks for it:
  //
  // A FRAME is the server's word about rows the page and the store have not put in yet.
  //
  // The group's STATE carries what is complete, and marking a type or the pot complete is what
  // SWEEPS the rows a page carried but the stream never vouched for. Swept before the mount it
  // sweeps an empty set, and the page's own carried rows - filed a moment later - are never looked
  // at again, so a row the server would no longer send sits there for the life of the tab.
  // (Reachable whenever a tab is between joining and mounting while another posts state: two tabs
  // opened together, a succession, an identity switch. Found by CodeRabbit on PR #1169.)
  //
  // An ANSWER names a batch this tab takes up in the same breath: settling before the batch is
  // there settles nothing, what it says about those writes is lost, and the batch is then passed
  // over as answered.
  //
  // A BATCH another tab filed is taken up into a queue the store has not handed over yet. Taken
  // before the mount, it is passed over for a signed-in user, since the mount is what says whose
  // batches this page takes up, and a tab that follows may not hear of it again: the restore takes
  // up only what its read of the store found. And in a tab that leads, taking one up wakes the sender, which would
  // send the stored queue under the page's own identity rather than the one it was numbered under.
  //
  // A tab ASKING for the group's state is asking for an identity and a place, which this tab holds
  // only once its restore has handed it the ones the store had. It is answered then (see ready()).
  //
  // What the group says of LAZY QUERIES is about the rows of the frames around it, and what another
  // tab shows comes with rows to file beside this tab's own, so both wait with them.
  //
  // What does not wait is a storage failure, the one message a tab should act on before it has
  // finished anything else.
  //
  // And a tab that leads PASSES OVER what only the tab that leads posts: a frame, the group's state
  // and what a session answered about lazy queries. One that reaches the tab leading now was
  // posted by the tab that led before it, and arrived after the lead did - a message and the lock's
  // grant are separate tasks, in no set order. Taken, a frame would move the place this tab greets
  // the server from past the store its lead brought into step with its memory (see #lead), and the
  // server would never send those rows for the store to hold; a state would hand back a place this
  // tab gave up to start over. Passed over, the server sends the rows again from the place this tab
  // holds, and the rules and any stop with them. (A tab that leads while starting - handed the
  // lead, or the first of its group - holds them instead, and ready() decides which it takes.)
  //
  // Except a frame starting over because somebody else signed in, which the server does not send
  // again: it is said once, to the stream it happened on. (Any other start-over the server says
  // again to this tab's own greeting, or the store the tab that led cleared says it - see #lead.)
  // So it is taken, and this tab starts over as the tab that led would have gone on to: the store
  // cleared, in case that tab's clear was lost as it closed, and a stream opened that greets from
  // nowhere - here, or by the lead itself when this arrives while it is being taken.
  static #deliver(message) {
    if (Tabs.#ready && Tabs.leader && SPOKEN_BY_THE_LEADER.has(message.kind)) {
      if (startsOverForSomebodyElse(message)) {
        Tabs.#onMessage(message);
        Durability.clear();

        if (Sse.isStarted && !Tabs.takingLead) {
          Sse.reconnect();
        }
      }

      return;
    }

    if (!Tabs.#ready && HELD_UNTIL_READY.has(message.kind)) {
      Tabs.#held.push(message);

      return;
    }

    Tabs.#onMessage(message);
  }

  // What this tab knows that a tab joining cannot read out of the store: the identity in use, the
  // place the stream has reached, the last write of the stored rows this tab's rows take in (see
  // Durability.writeId), how far the numbers are final and the digest of the sync tokens they were
  // taken under, what the server has declared complete, the rules the stream syncs under, for a tab
  // whose bundle answers by others, why the server stopped serving the group, if it did, which
  // types this bundle declares lazy and which it syncs, which its stream asks the server for (see
  // #isUnserving), and which tab leads, for the others to tell what they show (see LazyQueries).
  //
  // What is complete travels twice: as `completeness`, the types and the whole pot, and as
  // `synced`, the list of scopes a tab of an earlier build iterates. Builds of one model and one
  // protocol share a group, so a tab of an earlier build can be listening, and it throws on
  // anything that is not a list - before marking anything, and before replaying what it held. The
  // list says "all" once the whole pot is complete, which is the one scope both builds share.
  //
  // Nothing while this tab is still starting up in a group: the identity and the place it holds
  // then are its page's, not the ones the store gave it. It says what it holds once it is ready
  // (see ready() and #lead).
  //
  // And only once the identity it names is written down (see Durability.replicaWritten). A tab
  // that starts as the first of the group takes the store's identity over any a state it held
  // names (see ready()), so a state must never name one the store could still lose - a tab closing
  // before that write commits would leave the next one sending its batches under another pair.
  static postState() {
    if (Tabs.name !== null && !Tabs.#ready) {
      return;
    }

    const completeness = LocalDatabase.syncedState();

    Tabs.post(
      {
        completeness,
        cursor: SyncStream.syncCursor,
        finalSeq: LocalDatabase.finalSeq(),
        kind: "state",
        lazy: {served: LazyQueries.isServed(), tab: Tabs.#tab},
        lazyTypes: LocalDatabase.lazyTypes(),
        replica: Replica.current(),
        rules: SyncStream.rulesForGroup(),
        servedDataModelDigest: SyncStream.servedDataModelDigest,
        stopReason: SyncStream.stopReason,
        syncTokensDigest: LocalDatabase.syncTokensDigest(),
        synced: completeness.all ? ["all"] : [],
        syncedTypes: globalThis.Hologram.sync?.syncedTypes,
        writeId: Durability.writeId,
      },
      Durability.replicaWritten(),
    );
  }

  // What a tab does the moment the group becomes its to lead, which is the moment the tab that was
  // leading closed, crashed or went elsewhere - with nothing handed over, because there may have
  // been nobody left to hand anything over.
  //
  // Everything it needs is in its own memory, in the store, or in the grant itself.
  static async #lead() {
    const token = Tabs.#token;

    let recorded = null;

    Tabs.#readForeign = false;

    // Nothing goes out until the identity is written down, from the flush below or any other: a
    // batch another tab files, an action, the stream opening (see Tabs.sends). The write comes
    // last, whatever happens before it, so a lead that fails to settle still writes it down before
    // the tab sends again - the write itself never fails.
    try {
      if (SyncStream.syncCursor === null) {
        Tabs.#startOver();
      } else {
        // The store can name another place than this tab holds, or another write at the same place:
        // the tab that was leading can have written a frame down and closed before telling the group
        // of it. Carrying on would leave the store naming a place this tab does not hold the rows
        // for (see Durability.repair).
        //
        // Or it can name none, which this tab cannot tell from the tab that was leading having
        // cleared it to start over and closed before saying so. Whatever emptied it, the rows this
        // tab holds are not what the store vouches for, and it starts over. So it does when the
        // store says other lazy types than its bundle's. Those are the lazy types of whichever tab
        // wrote it last, which needn't be those of this tab's place, but a tab of them led over
        // this store, and the rows this tab took from it can be partial here. So the place is
        // dropped plainly rather than given up (see #startOver), which errs on the safe side.
        //
        // A stream the page opens while this decides is not served sync (see Tabs.takingLead): a
        // frame stored now would land on a store about to be cleared, with a place.
        Tabs.takingLead = true;

        const vouched = LocalDatabase.vouchedRowKeys();

        let startsOver;

        try {
          startsOver = await Durability.repair(
            LocalDatabase.records(vouched),
            SyncStream.syncCursor,
            LocalDatabase.finalSeq(),
            Batches.includedOn(vouched),
          );
        } finally {
          if (Tabs.#token === token) {
            Tabs.takingLead = false;
          }
        }

        // The tab left this group while the store answered, so the answer is about a lead it no
        // longer holds, and starting over would throw away what its next group gave it.
        if (Tabs.#token !== token) {
          return;
        }

        if (startsOver === "lazyTypes") {
          PageAnswers.settle();
          SyncStream.syncCursor = null;
        }

        if (startsOver) {
          Tabs.#startOver();
        }
      }

      // Started before the state goes out, which waits for it (see postState).
      recorded = Durability.persistReplica(Replica.current());

      Tabs.postState();

      // The stream this tab has greeted the server with no sync - opened as a follower, while it
      // held a lead it was not ready to take, or while this was deciding - or has not greeted yet,
      // and would then greet with sync from whatever place the decision left; either way one the
      // server serves sync on stands in its place, and a handshake still in flight is dropped (see
      // Sse.reconnect).
      // Holding no place when it took the lead, a tab handed the lead while starting has none yet:
      // its page starts one right after, which greets as the leader by itself, and a reconnect
      // would open a second one beside it.
      if (Sse.isStarted) {
        Sse.reconnect();
      }
    } finally {
      // The queue is this tab's to drain now, under an identity the store holds. A tab that
      // followed wrote none down, and one handed the lead while starting can have taken the group's
      // over the one its restore wrote (see ready()). AWAITED, as the 403 path in Batches.flush
      // awaits it: nothing is sent under an identity that is not recorded, or a reload after a lost
      // answer would send the stored batch again under a new pair, which no frame names it under.
      //
      // Not for a visit that has ended: a tab that moved to another user's group since holds that
      // user's pair, or none, and the slot this would write is the group's.
      await (recorded ??
        (Tabs.#token === token
          ? Durability.persistReplica(Replica.current())
          : null));

      // A lead of a visit that has ended leaves the next one's to settle.
      if (Tabs.#token === token) {
        Tabs.#unrecorded = false;
      }

      // Whatever the wait held back goes out now, even after a lead that failed to settle.
      Batches.flush();

      // And what older bundles left queued, which the tab that leads sends.
      OldDatabases.drain();
    }
  }

  // Nowhere to be brought up to date FROM: the tab that was leading died mid-fill, never got far
  // enough to have a place, or started over and closed before saying so. So this one asks for
  // everything again, and says so to the group, whose tabs hold the same rows out of the same
  // store.
  //
  // The rows stay on every screen in the meantime, each tab's included: the fill that follows
  // confirms the ones this browser may still see and the marker ending it takes away the rest,
  // which is the same answer arriving without a gap in the middle of it.
  //
  // A place the tab still holds is given up here, which says it held a whole pot when the place was
  // one (see SyncStream.giveUpPlace).
  static #startOver() {
    SyncStream.giveUpPlace();
    LocalDatabase.beginRefill();
    Durability.clear();

    SyncStream.tell("sync_resync", {reason: "no place to resume from"});
  }

  // The identity the last of the given messages that is the group's state names, taken up - for a
  // tab about to lead, which writes it down before sending under it (see ready() and #lead).
  static #adoptGroupIdentity(messages) {
    const state = messages.findLast((message) => message.kind === "state");

    if (state?.replica?.id) {
      Replica.adopt(state.replica);
    }
  }

  // A frame the group's leader relayed (see receive), `unserving` saying whether that leader's
  // stream doesn't serve this tab's synced types, or the frame is a stop over a type this tab
  // doesn't sync.
  static #takeFrame(message, unserving) {
    if (
      SyncStream.isFollowedStartOver(message.event, message.frame) ||
      ((message.event === "synced" || message.event === "sync_reload") &&
        (unserving || Tabs.#isOfOtherLazyTypes(message)))
    ) {
      return;
    }

    if (message.event === "sync_resync") {
      Tabs.#readForeign = false;
    } else if (message.event === "synced" && Tabs.#readForeign) {
      return;
    }

    // Rows of this tab's types can be missing from what such a leader's stream sent, so its frame says
    // nothing of how far a tab that follows got. The tab leaves right after it, and settles the
    // pages' answers by the place it had before (see #partOverTypes).
    const frame =
      unserving && !Tabs.leader && message.event === "sync_deltas"
        ? {...message.frame, cursor: null, final_seq: null}
        : message.frame;

    SyncStream.receiveFrame(
      message.event,
      frame,
      Tabs.#namesOwnLazyTypes(message) && !unserving,
    );

    // A frame nothing was stored for names no write, and neither does one from a tab of an earlier
    // build.
    if (message.writeId !== undefined) {
      Durability.noteWrite(message.writeId);
    }

    // A place would name rows this tab never took up, and leading from it would ask the server only
    // for what changed since. Nor does it say the tab has caught up with a page, so the pages' answers
    // aren't settled by it (see PageAnswers.settle).
    if (Tabs.#readForeign) {
      SyncStream.syncCursor = null;
    }
  }

  // The group's state, taken by a tab that has just joined or has just been told the leader
  // changed. The identity is taken outright - one browser presents one - and the place only when
  // this tab holds none, since a place it has is one its own reading has already brought it to. A
  // stop is taken whenever the group names one.
  //
  // Except where a tab that follows holds another place than the one the group names, or another
  // write at the same place (see Durability.writeId). Its own reading did not bring it there: the
  // leader can have brought the store somewhere this tab never followed it to - a repair over the
  // frames a leader closing wrote down without telling anyone - and its rows and place are no longer
  // the store's, which the next tab to lead would trust them to be (see #lead). So it takes up the
  // store again (see #takeStore). A state naming no place leaves it as it is: the leader is starting
  // over, and the start-over that follows says so. A state from a tab of an earlier build names no
  // write, and is judged by its place alone.
  //
  // A tab that found another user's store at its restore goes back to the store too, whatever
  // place the state names. A leader refusing that store says so with a start-over before any state,
  // so a state heard first means the leader isn't refilling, and this tab holds none of what it
  // stored. Its completeness would mark types whole over rows this tab never got. The read settles
  // it: a store still somebody else's sends the tab out of the group (see #takeStore).
  //
  // A tab that declares other types lazy than the leader takes only the identity and the model: what
  // the group holds is complete by the leader's types, and the server can have stopped the leader
  // over them, which says nothing about this tab's. One that follows leaves the group (see
  // #partOverTypes). A state from a tab of an earlier build names no types, and is taken.
  //
  // So does a tab whose synced types the leader's stream doesn't serve (see #isUnserving): what
  // the group holds can lack every row of one of them, and its completeness would mark the type
  // whole over none. In any role: a tab that leads by the time it replays the state holds its
  // page's carried rows, which such a claim would sweep.
  //
  // And so does a tab the leader's stop over the model or the lazy types needn't stop (see
  // #isStopOverOtherTypes).
  //
  // A tab that leads is left as it is: once ready it passes over the group's state (see #deliver),
  // and one handed the lead while starting brings the store to its own memory as it takes it.
  static #takeState(message) {
    if (message.replica?.id) {
      Replica.adopt(message.replica);

      // Not in a tab about to lead: its own restore can have written another pair over this one,
      // and #lead writes down the one it settles on.
      if (!Tabs.leader) {
        Durability.noteStoredReplica(message.replica);
      }
    }

    // What model the server runs: the group syncs one, so a tab joining it goes to its next
    // page afresh whenever the tab that answered would. Ahead of any read of the store, since it
    // says nothing about the rows and a navigation during the read has to know it.
    SyncStream.noteServedModel(message.servedDataModelDigest);

    if (
      Tabs.#isOfOtherLazyTypes(message) ||
      Tabs.#isUnserving(message) ||
      Tabs.#isStopOverOtherTypes(message.stopReason, message)
    ) {
      if (!Tabs.leader) {
        Tabs.#partOverTypes();
      }

      return;
    }

    // Before the tab that just took the lead is told of the rows of this tab's pages.
    if (!Tabs.leader) {
      Tabs.#noteRebuildOf(message.cursor);
    }

    // Which tab leads, and so is to know what this one shows. A tab of an earlier build says none.
    if (!Tabs.leader && message.lazy) {
      LazyQueries.follow(message.lazy);
    }

    if (
      !Tabs.leader &&
      (Tabs.#readForeign ||
        (message.cursor !== null &&
          (message.cursor !== SyncStream.syncCursor ||
            (message.writeId !== undefined &&
              message.writeId !== Durability.writeId))))
    ) {
      Tabs.#readForeign = false;
      Tabs.#takeStore(message);

      return;
    }

    // A whole pot only from a tab known to declare this bundle's lazy types (see
    // SyncStream.placeIsWhole).
    if (SyncStream.syncCursor === null && message.cursor !== null) {
      SyncStream.syncCursor = message.cursor;
      SyncStream.placeIsWhole = Tabs.#namesOwnLazyTypes(message);
    }

    // How far the numbers are final comes with the place, since it is a claim about the same rows -
    // taken by a tab at that place already too, as a marker naming no place can have moved the
    // point there since this tab last heard one. The digest of the sync tokens it was taken under
    // is adopted first: a tab that held no place has just taken the state's, so the places match
    // whatever digest its numbers were taken under. Moving the point files numbers into the rows
    // the page shows, and adopting another digest takes theirs away, so the page renders.
    //
    // A state naming no digest has none adopted, so its point isn't known to be taken under the one
    // held here. It's taken only where no digest is held either.
    if (message.cursor !== null && message.cursor === SyncStream.syncCursor) {
      const finalSeq = LocalDatabase.finalSeq();
      const syncTokensDigest = LocalDatabase.syncTokensDigest();

      LocalDatabase.adoptSyncTokensDigest(message.syncTokensDigest);

      if (
        (message.syncTokensDigest ?? null) === LocalDatabase.syncTokensDigest()
      ) {
        LocalDatabase.raiseFinal(message.finalSeq);
      }

      if (
        LocalDatabase.finalSeq() !== finalSeq ||
        LocalDatabase.syncTokensDigest() !== syncTokensDigest
      ) {
        SyncStream.scheduleRender();
      }
    }

    Tabs.#takeRules(message);
    Tabs.#takeCompleteness(message);
  }

  // A type's completeness is a claim about the rows this browser holds, the same in every tab and
  // on every page. A tab of an earlier build tells it only as a list of scopes, whose "all" says
  // the same and whose "page" names no type.
  static #takeCompleteness(message) {
    const synced = message.completeness ?? {
      all: message.synced.includes("all"),
      types: [],
    };

    LocalDatabase.markTypesSynced(synced.types);

    if (synced.all) {
      LocalDatabase.markAllSynced();
    }
  }

  static #takeRules(message) {
    // The rows the group holds were judged under the rules the stream was handed, so a tab whose
    // bundle answers by others takes those - a page served by a node still on the old build, say.
    if (
      message.rules &&
      message.rules.policy_digest !== globalThis.Hologram.sync?.policyDigest
    ) {
      SyncStream.receiveFrame("sync_rules", message.rules);
    }

    // For a tab joining a group the server stopped before it was listening. One group is one model
    // and one protocol (see Durability.databaseName), and a tab that declares other types lazy, or
    // whose synced types the leader's stream doesn't serve, isn't told of it here (see #takeState),
    // so what stopped the tab that answered stops this one. Nor is one the server stopped over the
    // model or the lazy types while the leader syncs a type this tab doesn't (see
    // #isStopOverOtherTypes).
    if (message.stopReason) {
      SyncStream.receiveFrame("sync_reload", {reason: message.stopReason});
    }
  }

  // The store read again, for a tab that follows and holds another place or another write than its
  // group's state names (see #takeState) - and the tab starting up again while it reads: what the
  // group says meanwhile is about the rows and the place the read brings, so it is held, and applied
  // after in the order it arrived (see ready()). A lead the group hands this tab meanwhile is taken
  // then too, from the place the read left - or from nowhere, when the read fails.
  //
  // The read starts as the state arrives, so after every write the state was posted behind: a
  // leader repairs the store before it says what it holds, and posts frames only once they are
  // stored (see post). The store can be AHEAD of the state, holding frames stored since - those
  // reach this tab after the state, and are taken again over rows that already hold them.
  //
  // What the store says decides:
  //
  // - Its place and its write are this tab's own: its rows are the store's, and only the group's
  //   claims are new.
  // - It holds no place: the leader cleared it to start over, and the start-over that follows
  //   takes the rows and the place away. Only the rules and a stop are taken - completeness claimed
  //   over rows that are going would sweep the ones the fill is about to confirm.
  // - It belongs to somebody else: another user's tab filled it since. The tab leaves the group,
  //   as for a store it cannot read (see below).
  // - It holds another place, or another write at the same place: every row the stream vouched for
  //   goes, and every row the store holds comes in as the store holds it, and the place and the
  //   write with them. A row only the page carried stays, carried, for a completeness claim to
  //   judge. Then the claims, which are about those rows.
  // - It cannot be read: the tab leaves the group, or starts over if the group handed it the lead
  //   meanwhile (see below).
  //
  // What that costs, a round trip at most. A tab that heard a frame the new leader passed over goes
  // back to the store's rows until the stream sends that frame again; a batch the dropped frame
  // landed folds without those writes meanwhile, and a row a confirmed batch promoted is gone until
  // the frame that stored it is replayed. Landed marks taken from the store can describe writes a
  // repaired store no longer holds, which then hide until the frame comes again. A stream
  // reconnecting while a tab handed the lead still reads asks for no sync (see #wait) until the
  // lead's own reconnect greets from the place the read settles on. A read that fails costs more,
  // and is rarer: a tab that leaves keeps nothing from then on, and its own pending writes leave
  // its screen, to land through the group's leader, which sends them from the queue - or, when it
  // leaves a lead it was handed over another user's store, through the next tab in line or the next
  // page load; a tab that takes the lead instead asks the server for everything.
  static async #takeStore(message) {
    Tabs.#ready = false;

    const token = Tabs.#token;

    const base = await Durability.readBase(
      SyncStream.syncCursor,
      Durability.writeId,
    );

    // Left the group while it read: whatever it holds now is its own.
    if (Tabs.#token !== token) {
      return;
    }

    // The store could not be read, so nothing says which rows stand at the group's place - and the
    // next frame naming a place would hand it over anyway, over rows this tab never checked. So it
    // leaves the group, as a tab whose store cannot be read at boot does (see DataLayer.boot), and
    // stops using the store: it was never the one sending, so it asks for an identity of its own,
    // lets go of the batches the store holds and opens a stream of its own, which greets the server
    // from nowhere, since the place it holds is the one in doubt (see Tabs.dissolve).
    //
    // Unless the group handed it the lead meanwhile. Leaving would let go of the lock, and with no
    // tab waiting for it nobody would send the queue - its own writes among it - until a page
    // load. So it takes the lead from nowhere instead: the place it holds is given up (see
    // SyncStream.giveUpPlace), and the lead starts over (see #lead), which asks the server for
    // everything and sends the queue under the group's identity.
    //
    // A store that belongs to somebody else is left the same way, lead or not. One store serves
    // every user of the browser, each in a group of their own, and another user's tab filled it
    // since: its rows are not this tab's to show, its place is not one this tab's group will ever
    // bring it to, and leading from nowhere would have this tab clear and fill another user's
    // store. It leaves as the follower it was, since it has let go of the store and took up no
    // identity to send under. (The next tab in line, if any, still leads over that store: two
    // groups writing one store at all is #1655's.)
    //
    // A write this tab is still saving is saved and told to the group first: a leader then sends it
    // at once. Told after, the message would go nowhere, and the write would wait in the store for
    // whatever next wakes the leader. And the tab can have left meanwhile.
    const foreign =
      base !== null &&
      (base.owner ?? null) !== (LocalDatabase.actorKey ?? null);

    if (base === null || foreign) {
      await Batches.recorded();

      if (Tabs.#token !== token) {
        return;
      }

      if (foreign || !Tabs.#leadWhenReady) {
        Tabs.#leaveStore();

        return;
      }

      SyncStream.giveUpPlace();
    }

    // Ready again whatever happens below: a tab that never is holds everything the group says for
    // the rest of its life.
    try {
      if (base === null || base.cursor === null) {
        Tabs.#takeRules(message);
      } else {
        if (base.records !== null) {
          // Ahead of anything else, since it forgets the numbers the page showed when they were
          // taken under another digest of the sync tokens than the store's.
          LocalDatabase.adoptSyncTokensDigest(base.syncTokensDigest);

          // The numbers the page showed outlive the rows they sit beside, which go now.
          const shown = LocalDatabase.shownNumbers();

          for (const rowKey of LocalDatabase.vouchedRowKeys()) {
            const separator = rowKey.indexOf(" ");

            LocalDatabase.deleteRow(
              rowKey.slice(0, separator),
              rowKey.slice(separator + 1),
            );
          }

          // And the store's rows come in as the store holds them, over any the page carried: the
          // place taken up is the store's, so the rows held at it have to be the store's - the
          // server sends again only what changed after it, and an older value the page rendered
          // would stay for good. The sets a record names are the store's too; a set it says
          // nothing about is left as the page filed it, which is what a restore does, but for one of
          // an inverse. Once every record is filed, that one is worked out from the pairs held, or only
          // gains them when it holds rows of a lazy type.
          // How far their numbers are final is the store's too, written down with them.
          LocalDatabase.takeStoredFinal(base.finalSeq);

          const records = LocalDatabase.ownRecords(base.records);

          for (const {facts, id, logSeq, row, type, waiting} of records) {
            if (row === null) {
              continue;
            }

            // Its revisions are seen, as a frame's are (see Deltas): the next stamp this tab hands
            // out has to be above them, or a write made over a value it just took up would weigh
            // as older than that value.
            for (const revision of Object.values(row["$revisions"] ?? {})) {
              Clock.observe(revision);
            }

            LocalDatabase.putStored(
              type,
              row,
              waiting,
              shown.get(`${type} ${id}`),
            );
            LocalDatabase.unmarkCarried(type, id);

            for (const [relationship, targetIds] of Object.entries(facts)) {
              LocalDatabase.replaceFacts(type, relationship, id, targetIds, {
                movesInverses: true,
              });
            }

            LocalDatabase.noteFiledLogSeq(type, id, logSeq, facts);
          }

          LocalDatabase.workOutRecordInverses(records);

          // Ahead of the place taken up, which it's told from.
          Tabs.#noteRebuildOf(base.cursor);

          // And what the queue records as landed: the rows just taken up can hold writes of a
          // batch this tab holds unlanded, which promoted again would count a move twice.
          Batches.takeLanded(base.landed ?? []);

          Durability.writeId = base.writeId;
          SyncStream.syncCursor = base.cursor;
          SyncStream.placeIsWhole = base.placeIsWhole;
          SyncStream.scheduleRender();
        }

        Tabs.#takeRules(message);
        Tabs.#takeCompleteness(message);
      }
    } finally {
      Tabs.ready();
    }
  }

  // The promise that IS the lock being held. A lock lasts exactly as long as the function granted
  // it has not finished, so leading is spelled as a promise nothing resolves until this tab lets
  // go - and the browser releases it for us whatever ends the tab, which is the whole reason the
  // succession needs nothing said.
  static #hold() {
    return new Promise((resolve) => {
      Tabs.#release = resolve;
    });
  }

  // Whether the tab that posted the message declares other types lazy than this one. A tab of an
  // earlier build names none, and counts as declaring the same.
  static #isOfOtherLazyTypes(message) {
    return (
      message.lazyTypes !== undefined &&
      !LocalDatabase.declaresLazyTypes(message.lazyTypes)
    );
  }

  // Whether the tab that posted the message leads a stream that can't serve this tab's synced
  // types. A server of this bundle's model serves the list it has itself, whatever the greeting
  // names, but one of another model serves only the greeting's (see SyncStream.servedAcrossModels),
  // which is the leader's. A message naming no synced types, from a tab of an earlier build, isn't
  // known to cover them, and a bundle that syncs none is always served.
  static #isUnserving(message) {
    const own = globalThis.Hologram.sync?.syncedTypes;

    if (
      own === undefined ||
      own.length === 0 ||
      !SyncStream.servedAcrossModels()
    ) {
      return false;
    }

    if (!Array.isArray(message.syncedTypes)) {
      return true;
    }

    const served = new Set(message.syncedTypes);

    return own.some((type) => !served.has(type));
  }

  // Whether a stop with the given reason, from the tab that posted the message, can be over a type
  // that tab syncs and this one doesn't, so this tab's own greeting can still be served. The server
  // stops a tab of another model over the model when it can't serve a type its greeting names, and
  // a tab of any model over the lazy types when a type its greeting names is lazy by one account
  // and not the other, as named or as the build has it (see Hologram.Sync.Handshake). Either can be
  // over a type this tab doesn't sync. A stop over the model can also have other causes, like a
  // lens the server lacks or a batch of another model, which stop this tab's own greeting too: it
  // costs the tab its group and one connection, nothing more. A stop names no model, so it's
  // judged by the types alone.
  static #isStopOverOtherTypes(reason, message) {
    return (
      (reason === "data_model_digest" || reason === "sync_mode") &&
      Tabs.#namesOtherSyncedTypes(message)
    );
  }

  // Whether the tab that posted the message syncs a type this tab doesn't. A tab of an earlier
  // build names none, and a bundle that syncs none has no list to judge by, so either counts as
  // not, and a stop from it is taken.
  static #namesOtherSyncedTypes(message) {
    const own = globalThis.Hologram.sync?.syncedTypes;

    if (own === undefined || !Array.isArray(message.syncedTypes)) {
      return false;
    }

    const synced = new Set(own);

    return message.syncedTypes.some((type) => !synced.has(type));
  }

  // Whether the message is known to come from a tab that declares the same types lazy as this one,
  // which one of an earlier build, naming none, isn't.
  static #namesOwnLazyTypes(message) {
    return (
      message.lazyTypes !== undefined &&
      LocalDatabase.declaresLazyTypes(message.lazyTypes)
    );
  }

  // The group did a rebuild this tab didn't hear of when the place it stands at names a later one
  // than this tab's, so the pages this tab mounted can be from before it. It marks what they brought
  // of lazy types (see LocalDatabase.markCarriedRefilled).
  static #noteRebuildOf(cursor) {
    if (
      LocalDatabase.rebuildSeqOf(cursor) >
      LocalDatabase.rebuildSeqOf(SyncStream.syncCursor)
    ) {
      LocalDatabase.markCarriedRefilled();
    }
  }

  // Holds this tab's presence in its group, answering once it is held (see #presence).
  static #present() {
    const token = Tabs.#token;

    Tabs.#presence ??= new Promise((resolve) => {
      navigator.locks
        .request(Tabs.#presenceLock(Tabs.#tab), () => {
          resolve();

          // Not for a visit that has ended, as with the group's own lock (see join).
          if (Tabs.#token !== token) {
            return;
          }

          return new Promise((release) => {
            Tabs.#releasePresence = release;
          });
        })
        .catch(resolve);
    });

    return Tabs.#presence;
  }

  static #presenceLock(tab) {
    return `${Tabs.name}.tab.${tab}`;
  }

  // Leaves the group as a tab that follows, and stops using the store it shares.
  static #leaveStore() {
    Durability.detach();
    Tabs.leader = false;
    Tabs.dissolve();
  }

  // Leaves a group whose leader declares other types lazy, or leads a stream that doesn't serve
  // this tab's synced types (see #takeState and receive), the way a tab leaves a store it cannot
  // read (see #takeStore): not ready from here, so it greets the server from nowhere, with its own
  // types, after the writes it is still saving are told to the group. Handed the lead meanwhile it
  // stays and starts over, since the queue would otherwise have nobody to send it.
  //
  // The place goes plainly, not given up either way (see SyncStream.giveUpPlace): it was over the
  // leader's types, under which a type this bundle syncs whole can be partial, or missing.
  //
  // Dropped before the wait for the writes, so a tab dissolved meanwhile, over a store that fails,
  // has no place left to give up (see dissolve).
  static async #partOverTypes() {
    Tabs.#ready = false;
    PageAnswers.settle();
    SyncStream.syncCursor = null;

    const token = Tabs.#token;

    await Batches.recorded();

    if (Tabs.#token !== token) {
      return;
    }

    if (!Tabs.#leadWhenReady) {
      Tabs.#leaveStore();

      return;
    }

    Tabs.ready();
  }

  // Waits for the given tab to be gone: granted its lock, the browser has ended it or it left. A
  // message of its own that arrives later has it watched again, and gone again at once.
  static #watch(tab) {
    const token = Tabs.#token;

    navigator.locks
      .request(Tabs.#presenceLock(tab), () => {
        if (Tabs.#token === token) {
          LazyQueries.tabGone(tab);
        }
      })
      .catch(() => {});
  }

  // Asks for the group's lock and does not give up. The browser grants waiting requests in the
  // order they were made, so this IS the succession - it fires when the tab that was leading stops
  // leading, whatever it was in the middle of and whether or not it meant to stop.
  //
  // A tab still starting up leads from the grant - so its restore judges what it read as the tab
  // that speaks to the store does, refusing rows with no place and writing the identity - but TAKES
  // the lead only once it is ready (see ready()).
  //
  // What the restore judges is the store as the tab READ it, which can be older than what the tab
  // that led wrote since. A fill that finished after the read is refused and filled again, which
  // costs a download. A read taken before that tab recorded who the store belongs to is refused
  // as somebody else's, so the ready tabs refill in place. And an identity it wrote since is
  // written over, which ready() takes back from the group's state when it heard one, and #lead
  // writes down again.
  //
  // Until it is ready it holds no place: the restore is what hands it the one the store had.
  // Taking the lead without one is asking for everything again, clearing the store and telling
  // every tab to drop its marks, and the restore that followed would then greet the server with the
  // place it read, so the fill those tabs wait for would never come and the store would claim rows
  // it no longer holds.
  static #wait(name, token) {
    const waiting = new AbortController();

    Tabs.#waiting = waiting;

    const lead = () => {
      if (Tabs.#token !== token) {
        return;
      }

      Tabs.leader = true;
      Tabs.#unrecorded = true;

      // Before the lead is taken, which can lose the store and leave the group on the spot. Leaving
      // lets go of the lock through what this sets up, and with nothing set up yet the lock would
      // stay held by a tab that's no longer in the group.
      const held = Tabs.#hold();

      // Not ready, it holds a place it cannot vouch for yet - the one it is reading the store again
      // to check (see #takeStore) - so a stream that greets the server meanwhile, reconnecting on
      // its own, asks for no sync from it (see SyncStream.buildGreeting). The lead's own reconnect
      // greets from the place it settles on. (A tab still starting has no stream to greet with
      // yet; the flag only keeps the rule the same for it.)
      if (Tabs.#ready) {
        Tabs.#onLead();
      } else {
        Tabs.#leadWhenReady = true;
        Tabs.takingLead = true;
      }

      return held;
    };

    Tabs.#holding = navigator.locks
      .request(`${name}.leader`, {signal: waiting.signal}, lead)
      .catch((error) => {
        // Called off as the tab left, which is no failure.
        if (error?.name !== "AbortError") {
          throw error;
        }
      });
  }
}
