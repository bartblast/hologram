"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
} from "./support/helpers.mjs";

import MountData from "../../assets/js/mount_data.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("MountedPage", () => {
  const pageModule = Type.alias("MyPage");
  const pageParams = Type.map([[Type.atom("id"), Type.integer(1)]]);

  const requestedPage = {
    pageModule: Type.alias("MyRequestedPage"),
    pageParams: Type.map([[Type.atom("id"), Type.integer(2)]]),
  };

  let originalScrollPosition, originalState;

  beforeEach(() => {
    originalScrollPosition = MountData.scrollPosition;
    originalState = MountedPage.state();
  });

  afterEach(() => {
    MountData.scrollPosition = originalScrollPosition;
    MountedPage.set(originalState);
  });

  describe("requestedPageModule()", () => {
    it("is the module of the requested page", () => {
      MountedPage.set({pageModule, pageParams, requestedPage});

      assert.equal(MountedPage.requestedPageModule(), requestedPage.pageModule);
    });

    it("is null when there is no requested page", () => {
      MountedPage.set({pageModule, pageParams, requestedPage: null});

      assert.isNull(MountedPage.requestedPageModule());
    });
  });

  it("set()", () => {
    MountedPage.set({pageModule, pageParams, requestedPage});

    assert.equal(MountedPage.module(), pageModule);
    assert.equal(MountedPage.params(), pageParams);
    assert.equal(MountedPage.state().requestedPage, requestedPage);
  });

  it("state()", () => {
    MountedPage.set({pageModule, pageParams, requestedPage});
    MountData.scrollPosition = [10, 20];

    assert.deepStrictEqual(MountedPage.state(), {
      pageModule,
      pageParams,
      requestedPage,
      scrollPosition: [10, 20],
    });
  });
});
