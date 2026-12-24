"use strict";

import MountData from "./mount_data.mjs";

// The page this tab shows, as the last mount or restore set it.
export default class MountedPage {
  static #module = null;
  static #params = null;

  // The page that was asked for when the page this tab shows is an error page rendered in its
  // place, with its params. Null on any other page.
  static #requestedPage = null;

  // The module of the page, or null before a page has been mounted or restored.
  static module() {
    return $.#module;
  }

  static params() {
    return $.#params;
  }

  static requestedPage() {
    return $.#requestedPage;
  }

  // The module of the page asked for when this tab shows an error page in its place, else null.
  static requestedPageModule() {
    return $.#requestedPage?.pageModule ?? null;
  }

  static set({pageModule, pageParams, requestedPage}) {
    $.#module = pageModule;
    $.#params = pageParams;
    $.#requestedPage = requestedPage;
  }

  // What the page's snapshot saves of the state kept here, and the position the page is still to be
  // scrolled to (see BackForward.savePageSnapshot).
  static state() {
    return {
      pageModule: $.module(),
      pageParams: $.#params,
      requestedPage: $.#requestedPage,
      scrollPosition: MountData.scrollPosition,
    };
  }
}

const $ = MountedPage;
