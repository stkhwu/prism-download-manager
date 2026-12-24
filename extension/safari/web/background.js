(() => {
  const menuID = "prism-download";
  const title = PrismNative.text("title");

  // Prism works without a window, so the toolbar icon tells how it goes: a bar with
  // the progress of everything running, and the number of downloads finished since
  // the popup was last opened ("!" if something failed). Only ids and counts are stored.
  const state = {last: null, active: [], finished: 0, failed: false};
  const loaded = browser.storage.local.get("toolbar")
    .then(({toolbar}) => { Object.assign(state, toolbar); }).catch(() => {});

  // The bar takes the place of the lower part of Prism's mark. A PNG, because Safari
  // does not take a drawn SVG. One color that stands out on any toolbar: Safari gives
  // the version for dark ones even when a light page has turned its toolbar light.
  function icon(step) {
    const ink = step === 1 ? "#23a045" : "#1f86ff";
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 64;
    const g = canvas.getContext("2d");
    const pill = (width, color) => {
      g.fillStyle = color;
      g.beginPath();
      g.roundRect(2, 47, width, 14, 7);
      g.fill();
    };
    pill(60, "#8e8e9380");
    pill(14 + 46 * step, ink);
    g.translate(10, 0);
    g.scale(.69, .69);
    g.strokeStyle = ink;
    g.lineWidth = 6;
    g.lineCap = g.lineJoin = "round";
    g.stroke(new Path2D("M27 8L51 51H3zM44 31L62 18M46 35H63M49 41L62 50"));
    return canvas.toDataURL();
  }
  let fraction = null, drawn; // No bar, or how full it is.
  async function draw() {
    // Small steps would only redraw the same pixels.
    const step = fraction === null ? null : Math.floor(fraction * 40) / 40;
    const badge = state.failed ? "!" : state.finished ? String(state.finished) : "";
    if (drawn === `${step} ${badge}`) return;
    drawn = `${step} ${badge}`;
    try {
      await browser.action.setBadgeText({text: badge});
      await browser.action.setIcon(step === null ? {path: "icons/toolbar.svg"} : {path: {64: icon(step)}});
    } catch { /* Safari may limit toolbar customization. */ }
  }

  // Returns whether to keep looking.
  async function check() {
    const reply = await PrismNative.send({action: "list"});
    await loaded;
    if (!reply.ok) {
      // Without an answer the alarm tries again; a closed Prism has nothing to follow.
      if (reply.state || !state.active.length) browser.alarms.clear("follow");
      fraction = state.finished ? 1 : null;
      draw();
      return false;
    }
    const running = reply.downloads.filter(PrismNative.running);
    const ended = reply.downloads.filter(d => d.status === "completed" && d.finishedAt);
    const watched = browser.extension?.getViews?.({type: "popup"}).length > 0;
    if (state.last !== null && !watched) {
      state.finished += ended.filter(d => d.finishedAt > state.last).length;
      if (reply.downloads.some(d => d.status === "failed" && state.active.includes(d.id))) state.failed = true;
    }
    state.last = Math.max(state.last ?? 0, ...ended.map(d => d.finishedAt));
    state.active = running.map(d => d.id);
    const sized = running.filter(d => d.size);
    const total = sized.reduce((sum, d) => sum + d.size, 0);
    const amount = sized.reduce((sum, d) => sum + (d.downloaded || 0), 0);
    fraction = running.length ? (total ? Math.min(.99, amount / total) : 0) : state.finished ? 1 : null;
    draw();
    await browser.storage.local.set({toolbar: {...state}});
    if (!running.length) browser.alarms.clear("follow");
    return running.length > 0;
  }

  // Safari unloads this page after 30 seconds without events, even with timers
  // pending. The alarm brings it back while there are downloads to follow.
  let following = false, again = false;
  async function follow() {
    again = true; // Whatever just happened may be missing from the answer on its way.
    if (following) return;
    following = true;
    try {
      browser.alarms.create("follow", {periodInMinutes: 0.5});
      while (again) {
        again = false;
        if (await check()) again = true;
        if (again) await new Promise(resolve => setTimeout(resolve, 2000));
      }
    } catch { /* The alarm tries again. */ }
    following = false;
  }
  browser.alarms.onAlarm.addListener(follow);

  // Prism tries the link before accepting it, so the bar shows from the click.
  async function download(...request) {
    await loaded;
    if (!following) {
      fraction = 0;
      draw();
    }
    const result = await PrismNative.download(...request);
    if (result.ok) follow();
    else if (!following) {
      fraction = state.finished ? 1 : null;
      draw();
    }
    return result;
  }
  async function refused(result) {
    state.failed = true;
    await browser.action.setTitle({title: result.message}).catch(() => {});
    await browser.storage.local.set({toolbar: {...state}}).catch(() => {});
    await draw();
  }

  // The popup shows everything, so opening it acknowledges the marks.
  async function seen() {
    await loaded;
    Object.assign(state, {finished: 0, failed: false});
    if (fraction === 1) fraction = null;
    draw();
    await browser.action.setTitle({title}).catch(() => {});
    follow();
  }
  const menus = browser.contextMenus;
  if (menus) {
    // The event page can be recreated on any browser event. Register listeners
    // synchronously, and replace the fixed menu item only on install/startup.
    const installMenu = async () => {
      await menus.removeAll();
      menus.create({
        id: menuID,
        title: PrismNative.text("menu"),
        contexts: ["link", "image", "video", "audio"]
      });
    };
    browser.runtime.onInstalled.addListener(installMenu);
    browser.runtime.onStartup?.addListener(installMenu);
    menus.onClicked.addListener(async (info, tab) => {
      if (info.menuItemId !== menuID) return;
      const result = await download(info.linkUrl || info.srcUrl, "contextMenu", tab?.incognito);
      if (!result.ok) await refused(result);
    });
  }

  // Accept only a direct click from our content script in the main frame.
  // Derive page identity and private state from Safari, never the page.
  browser.runtime.onMessage.addListener(async (message, sender) => {
    const decline = {ok: false};
    if (message?.action === "seen" && !sender.tab && (!sender.id || sender.id === browser.runtime.id)) return seen();
    if (message?.action !== "capture" || !sender.tab || sender.tab.incognito !== false ||
        browser.extension?.inIncognitoContext || (sender.frameId ?? 0) !== 0 ||
        (sender.id && sender.id !== browser.runtime.id)) return decline;
    const page = PrismLink.parse(sender.url || sender.tab.url);
    const url = PrismLink.parse(message.url);
    if (!page || !url || !PrismLink.isFile(url, message.download === true, page.origin)) return decline;
    if ((await browser.storage.local.get("capture")).capture !== true) return decline;
    const result = await download(url.href, "capture", sender.tab.incognito, {
      pageUrl: page.href,
      deadline: message.deadline
    });
    // A declined capture simply continues in Safari, in the new tab the link asked for.
    if (result.ok || message.newTab !== true) return result;
    await browser.tabs.create({url: url.href, index: sender.tab.index + 1});
    return {ok: true};
  });
})();
