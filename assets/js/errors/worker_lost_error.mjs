"use strict";

// What a call to a web worker fails with when the worker was lost before it started the call. The work
// can be run elsewhere then, as none of it has run.
export default class WorkerLostError extends Error {
  constructor(reason) {
    super(`The work never ran, because its web worker was lost: ${reason}`);
    this.name = "WorkerLostError";
  }
}
