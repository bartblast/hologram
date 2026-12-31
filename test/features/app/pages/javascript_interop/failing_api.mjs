function offlineError() {
  const error = new TypeError("offline");
  error.code = "ERR_OFFLINE";

  return error;
}

export const api = {
  // Calls the function in a promise nobody waits for, so what it throws is an unhandled rejection.
  callInPromise(fn) {
    Promise.resolve().then(fn);
  },

  fetchUser(_id) {
    return new Promise((_resolve, reject) => {
      setTimeout(() => reject(offlineError()), 50);
    });
  },

  readUser(_id) {
    throw offlineError();
  },

  rejectWith(value) {
    return Promise.reject(value);
  },

  throwValue(value) {
    throw value;
  },
};

export const spinner = {
  visible: true,

  hide() {
    this.visible = false;
  },
};
