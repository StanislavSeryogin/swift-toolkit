//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import { rangeFromLocator } from "./utils";

let enabled = false;
let observer;
let pendingFrame;
let lastReportedHeight;

function contentHeight() {
  const body = document.body;
  if (!body) {
    return 0;
  }

  const style = window.getComputedStyle(body);
  const marginTop = parseFloat(style.marginTop) || 0;
  const marginBottom = parseFloat(style.marginBottom) || 0;
  return Math.max(1, Math.ceil(body.scrollHeight + marginTop + marginBottom));
}

function reportHeight() {
  pendingFrame = undefined;
  if (!enabled) {
    return;
  }

  const height = contentHeight();
  if (height <= 0 || height === lastReportedHeight) {
    return;
  }

  lastReportedHeight = height;
  webkit.messageHandlers.continuousScrollHeightChanged.postMessage(height);
}

function scheduleHeightReport() {
  if (pendingFrame) {
    window.cancelAnimationFrame(pendingFrame);
  }
  pendingFrame = window.requestAnimationFrame(reportHeight);
}

export function startContinuousScroll() {
  enabled = true;
  document.scrollingElement?.scrollTo({ left: 0, top: 0, behavior: "instant" });

  if (!observer && window.ResizeObserver && document.body) {
    observer = new ResizeObserver(scheduleHeightReport);
    observer.observe(document.body);
  }

  if (document.fonts) {
    document.fonts.ready.then(scheduleHeightReport);
  }
  scheduleHeightReport();

  return contentHeight();
}

export function continuousScrollOffset(locator) {
  if (!locator) {
    return null;
  }

  const range = rangeFromLocator(locator);
  if (range) {
    return Math.max(0, range.getBoundingClientRect().top + window.scrollY);
  }

  const progression = locator.locations?.progression;
  if (typeof progression === "number" && progression >= 0 && progression <= 1) {
    return contentHeight() * progression;
  }

  return null;
}
