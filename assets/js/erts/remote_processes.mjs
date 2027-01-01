/* eslint-disable hologram/no-term-field-access -- the bodies and the described entries, not terms */

"use strict";

import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import ProcessNumber from "./process_number.mjs";
import Serializer from "../serializer.mjs";
import Type from "../type.mjs";

const serialize = (term) => Serializer.serialize(term, "client");

// What processes on different slots do to each other, over the channels between the threads. Threads hands
// this class to the scheduler and gives it the bodies that arrive.
//
// A "spawn" body starts a process on the slot it's sent to. It has these fields:
//
// - number: the number of the process (see ProcessNumber), which the spawning slot picks. So the spawner has
//   the PID at once.
// - entryType and entry: what the process runs (see Scheduler.spawnDescribed()), as the type and the
//   serialized tuple of the type's terms: {fun} or {module, name, args}.
// - flags: the flags the process starts with, as [name, serialized value] pairs, or null for none. They have
//   the defaults that the spawner's thread changed. The process's own thread adds none.
// - groupLeader: the PID of its group leader, serialized.
// - origin: the page and the user it works for (see Process), or null for none.
export default class RemoteProcesses {
  // Handles a "spawn" body.
  static handleSpawn({entry, entryType, flags, groupLeader, number, origin}) {
    // The spawning thread tells the others of the atoms.
    Type.ignoringNewAtoms(() => {
      const terms = $.#readTerms(entryType, entry, groupLeader);

      ERTS.scheduler.startDescribed(terms.entry, {
        number: number,
        flags:
          flags &&
          new Map(
            flags.map(([name, value]) => [
              name,
              Deserializer.deserialize(value),
            ]),
          ),
        groupLeader: terms.groupLeader,
        origin: origin,
      });
    });
  }

  // Starts a process on the given slot, which isn't the acting one, and returns its PID. Returns null, with
  // nothing started, when the entry can't be written for another thread. The options are the ones of
  // Scheduler.spawnDescribed(), with all the flags of the process, and its group leader and origin.
  static spawn(homeSlot, entry, {flags, groupLeader, link, monitor, origin}) {
    const serializedEntry = $.#serializeEntry(entry);

    if (serializedEntry === null) {
      return null;
    }

    // TODO: in #3173, replace these with the links and monitors across threads.
    if (link !== null) {
      $.#raiseNotYetPorted("the link option with a process on another thread");
    }

    if (monitor !== null) {
      $.#raiseNotYetPorted(
        "the monitor option with a process on another thread",
      );
    }

    const threads = ERTS.threads;
    const spawnerSlot = threads.actingSlot;
    const number = ProcessNumber.next(spawnerSlot, homeSlot);

    // First, since the page has no channel to an unstarted slot.
    threads.requestStart(homeSlot);

    threads.post(
      homeSlot,
      {
        type: "spawn",
        number: number,
        entryType: entry.type,
        entry: serializedEntry,
        flags:
          flags &&
          Array.from(flags, ([name, value]) => [name, serialize(value)]),
        groupLeader: serialize(groupLeader),
        origin: origin,
      },
      spawnerSlot,
    );

    return ERTS.scheduler.pidFor(number);
  }

  static #raiseNotYetPorted(unportedCase) {
    Interpreter.raiseNotYetPortedError("erlang", "spawn_opt", 4, unportedCase);
  }

  // Returns the described entry and the group leader. Some terms can be written but not read, like a PID
  // whose node has the serializer's delimiter in its name. The spawner has the PID already, so the process
  // starts all the same, and ends with an error. Its group leader is then this thread's own.
  //
  // Deps: [:erlang.error/1]
  static #readTerms(entryType, serializedEntry, serializedGroupLeader) {
    try {
      const terms = Type.tupleToArray(
        Deserializer.deserialize(serializedEntry),
      );

      return {
        entry:
          entryType === "fun"
            ? {type: "fun", fun: terms[0]}
            : {type: "apply", module: terms[0], name: terms[1], args: terms[2]},
        groupLeader: Deserializer.deserialize(serializedGroupLeader),
      };
    } catch (error) {
      return {
        entry: {
          type: "apply",
          module: Type.atom("erlang"),
          name: Type.atom("error"),
          args: Type.list([Type.bitstring(error.message)]),
        },
        groupLeader: ERTS.scheduler.current().groupLeader,
      };
    }
  }

  // Returns null when the entry can't be written, for example because a plain JS function is in it.
  static #serializeEntry({type, fun, module, name, args}) {
    try {
      return serialize(
        Type.tuple(type === "fun" ? [fun] : [module, name, args]),
      );
    } catch {
      return null;
    }
  }
}

const $ = RemoteProcesses;
