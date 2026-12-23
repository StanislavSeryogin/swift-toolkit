//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

// Keeps a paginated resource on its page while text is selected.
//
// WebKit scrolls the document by itself when a selection nears the edge of the
// viewport. Only user pans snap to a page, so the resource would stay between
// two pages. A viewport that cannot scroll is not scrolled this way, so the
// root stops overflowing while a selection exists. Swiping is disabled for the
// same duration; pages turn again once the selection is cleared.

import { isScrollModeEnabled } from "./utils";

document.addEventListener("selectionchange", function () {
  const style = document.documentElement.style;
  const selection = window.getSelection();
  if (selection && !selection.isCollapsed && !isScrollModeEnabled()) {
    style.setProperty("overflow", "hidden", "important");
  } else {
    style.removeProperty("overflow");
  }
});
