"use strict";

// One action runs at a time. An action holds the lock from its start until it stops at
// Task.await/1 or ends, and while it holds it no other action starts or resumes. That is what
// keeps each action's writes in its own batch: the data layer has one slot for the batch of the
// action running, and waiting code gives way at every await, not only at Task.await/1 - at a call
// of a function that waits, a case, a callback. A pause like that settles within microtasks, since
// every JS promise reaching Elixir comes through Task.await/1, so the lock is free again at every
// macrotask boundary. The one port that awaits a stream itself, :erlang.binary_to_term/1 on a
// compressed term, only holds the lock until its decompression is done. Only Task.await/1 lets
// another action run, which is also what the docs promise: other components' actions keep running
// while one awaits a task.
//
// The lock can't tell which code calls Task.await/1, so it takes every stop made while an action
// holds it as that action's. Two kinds of code can be wrong about that, and both are known gaps:
//
// - A function given up on with the can't-wait error - a callback, a template, init/2 or a derived
//   field. Only the stops made between the mark and the error are given up (see
//   abandonSuspensions). So one it reaches after a pause, at a case or a call of a function that
//   waits, is taken as that of whichever action holds the lock then, which loses the lock and its
//   batch mid-run. And an action it dispatches synchronously, which stops at Task.await/1 before
//   the error, is given up with it, never resumes and keeps the lock. Both need code that has
//   raised the misuse error already.
// - An Elixir callback JavaScript calls that awaits a task while an action holds the lock, which
//   the docs say can't wait. Its stop is taken as the action's, which, while the action runs,
//   loses it the lock and its batch. Once the action has ended, the callback never resumes, so
//   the promise JavaScript got never settles.
//
// Kept apart from ActionRunner, which runs the actions ActionQueue holds, so that Task.await/1 and
// the interpreter's can't-wait error reach it without importing ActionRunner. ActionRunner gives it
// the slot and the queue through configure().
export default class ActionLock {
  // The token of the action holding the lock, null when no action is running.
  static #holder = null;

  // What the lock does to the rest of the client: take the batch out of the slot, put one back,
  // and run the action queue (see configure).
  static #hooks = {
    putBatch: () => {},
    takeBatch: () => {},
    wake: () => {},
  };

  // How many times reset() has run. A token made before the last reset is stale (see reset).
  static #resetCount = 0;

  // Actions whose task settled while another one held the lock, oldest first, each waiting for the
  // lock to come back to it.
  static #resumers = [];

  // Stops at Task.await/1 that haven't taken effect yet, oldest first. Each takes effect in the
  // microtask after it was made (see suspend).
  static #unapplied = [];

  // Called by ActionRunner.execute once the action has opened its batch. The token is the action's:
  // it carries the batch the action opened and whether the action has ended, and every later step
  // checks it, so a stop or an end that isn't the holder's changes nothing.
  static acquire() {
    const token = {batch: null, isEnded: false, resetCount: $.#resetCount};

    $.#holder = token;

    return token;
  }

  // Gives up the stops at Task.await/1 made since the mark (see mark): those of a callback that
  // awaits a task and is called by code that can't wait for it. The code that called it raises
  // the can't-wait error next, so the action that called the callback goes on running, or raises,
  // with the lock and its batch, and the callback never resumes: its task settling runs nothing of
  // it again, so it can't write into a batch that has ended or belongs to another action. A stop
  // made before the mark is left alone: it is an action's own, made earlier in the same run, like
  // the stop of an action a script dispatched before calling the code that raises.
  static abandonSuspensions(mark) {
    for (const suspension of $.#unapplied.slice(mark)) {
      suspension.state = "abandoned";
    }

    $.#unapplied = $.#unapplied.slice(0, mark);
  }

  static configure(hooks) {
    $.#hooks = hooks;
  }

  // The action has ended: its batch is sealed or dropped already. Releasing hands the lock to the
  // oldest action waiting to resume, if any. A stop of this action at Task.await/1 still waiting
  // for its task is dropped when the task settles: an action that has ended never resumes.
  static end(token) {
    token.isEnded = true;

    $.#release(token, false);
  }

  static isHeld() {
    return $.#holder !== null;
  }

  // Taken by code that can't wait right before it calls a function that may await a task, and
  // given to abandonSuspensions when the function returns a promise. A stop leaves the list only
  // in a later microtask, or when abandonSuspensions cuts it back to a mark taken earlier, so
  // within one synchronous run the count never drops below a mark, and the stops past it are
  // those made since.
  static mark() {
    return $.#unapplied.length;
  }

  // A stop made before the reset never resumes: its action belongs to the state the reset
  // cleared.
  static reset() {
    $.#holder = null;
    $.#resetCount += 1;
    $.#resumers = [];
    $.#unapplied = [];
  }

  // Task.await/1 stops the action running here, and the action resumes holding the lock and its
  // batch again. Outside an action, a render or a callback JavaScript calls, the promise is
  // awaited as it is.
  //
  // The stop takes effect in the next microtask rather than at once, so that code that can't wait
  // for a callback awaiting a task can give it up first (see abandonSuspensions), while nothing
  // has been handed to another action yet. An action that stops at Task.await/1 gives way at once
  // after this returns, and no other action can start before the microtask: the lock is still
  // held.
  static suspend(promise) {
    const token = $.#holder;

    if (token === null) {
      return promise;
    }

    const suspension = {state: "unapplied", token};

    let proceed;

    const carried = new Promise((resolve, reject) => {
      proceed = {resolve, reject};
    });

    // Before anything changes, so that something that is not a promise throws with the action
    // still running, and its raise still reaches its own batch.
    promise.then(
      (value) => $.#resume(suspension, () => proceed.resolve(value)),
      (error) => $.#resume(suspension, () => proceed.reject(error)),
    );

    $.#unapplied.push(suspension);
    queueMicrotask(() => $.#apply(suspension));

    return carried;
  }

  static #apply(suspension) {
    if (suspension.state !== "unapplied") {
      return;
    }

    $.#unapplied = $.#unapplied.filter((other) => other !== suspension);

    // The action ended in the same run, so it won't resume.
    if (suspension.token.isEnded) {
      suspension.state = "abandoned";
      return;
    }

    suspension.state = "applied";

    // Another stop of the same action may have given the lock up already.
    if ($.#holder === suspension.token) {
      $.#hooks.takeBatch();
      $.#release(suspension.token, true);
    }
  }

  // Hands the lock to the oldest action waiting to resume, putting its batch in the slot before it
  // runs. With none waiting, a stop at Task.await/1 runs the queue, since an action may be waiting
  // there for the lock. An ending action doesn't: the walk that ran a synchronous one goes on by
  // itself, and the end of an asynchronous one runs the queue anyway.
  static #release(token, isWaking) {
    if ($.#holder !== token) {
      return;
    }

    $.#holder = null;

    while ($.#resumers.length > 0) {
      const resumer = $.#resumers.shift();

      if (!resumer.token.isEnded) {
        $.#take(resumer.token);
        resumer.proceed();

        return;
      }
    }

    if (isWaking) {
      queueMicrotask(() => $.#hooks.wake());
    }
  }

  // The action's task settled. It resumes once it holds the lock again, and never once it has
  // ended or the stop was given up.
  static #resume(suspension, proceed) {
    const {state, token} = suspension;

    if (
      state === "abandoned" ||
      token.isEnded ||
      token.resetCount !== $.#resetCount
    ) {
      suspension.state = "abandoned";
      return;
    }

    suspension.state = "resumed";

    // The task had settled before the stop took effect, so the action never gave up the lock.
    if (state === "unapplied") {
      $.#unapplied = $.#unapplied.filter((other) => other !== suspension);
      proceed();

      return;
    }

    if ($.#holder === token) {
      proceed();
    } else if ($.#holder === null) {
      $.#take(token);
      proceed();
    } else {
      $.#resumers.push({proceed, token});
    }
  }

  static #take(token) {
    $.#holder = token;
    $.#hooks.putBatch(token.batch);
  }
}

const $ = ActionLock;
