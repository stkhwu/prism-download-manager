import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync } from "node:fs";
import vm from "node:vm";

const web = new URL("../web/", import.meta.url);
const read = name => readFileSync(new URL(name, web), "utf8");
const manifest = JSON.parse(read("manifest.json"));
const signal = () => ({
  addListener(listener) { this.trigger = listener; }
});
const catalog = language => JSON.parse(read(`_locales/${language}/messages.json`));
const i18n = (language = "en") => ({getMessage: (key, values = []) =>
  catalog(language)[key].message.replace(/\$(\d)/g, (_, n) => values[n - 1])});
function run(files, env = {}) {
  env.browser ??= {};
  env.browser.i18n ??= i18n();
  const ctx = vm.createContext({URL, setTimeout, clearTimeout, ...env});
  for (const filename of files) vm.runInContext(read(filename), ctx, {filename});
  return ctx;
}

test("manifest grants only the five needed capabilities and references local files", () => {
  assert.equal(manifest.manifest_version, 3);
  assert.equal(manifest.background.persistent, false);
  assert.deepEqual(manifest.permissions.sort(), ["activeTab","alarms","contextMenus","nativeMessaging","storage"]);
  for (const f of [...manifest.background.scripts, ...manifest.content_scripts[0].js,
    manifest.action.default_popup, "popup.js", "popup.css"]) {
    assert.ok(existsSync(new URL(f, web)), f);
  }
  // The packaging script reuses the desktop app's and browser extensions' artwork.
  for (const f of Object.values(manifest.icons)) {
    assert.ok(existsSync(new URL("../../static/" + f, web)), f);
  }
  assert.equal(manifest.action.default_icon, "icons/toolbar.svg");
  assert.ok(existsSync(new URL("../../../assets/brand/logo-mark-mono.svg", web)));
});

test("every language has the same texts, and every text used exists", () => {
  const texts = Object.keys(catalog("en"));
  assert.deepEqual(Object.keys(catalog("es")), texts);
  // Catches text("key"), text(test ? "key" : "key"), data-text="key" and __MSG_key__.
  const used = new Set();
  for (const f of ["background.js", "native.js", "popup.js", "popup.html", "manifest.json"]) {
    for (const [, call, attribute, message] of read(f).matchAll(/\btext\(([^,()]*)|data-text="(\w+)"|__MSG_(\w+?)__/g)) {
      const keys = call?.replace(/=== "\w+"/, "").match(/"(\w+)"/g)?.map(k => k.slice(1, -1)) ?? [attribute || message];
      keys.filter(Boolean).forEach(k => used.add(k));
    }
  }
  assert.deepEqual([...used].sort(), texts.sort());
});

test("filters schemes, credentials, controls and fragments without damaging signed URLs", () => {
  const {PrismLink} = run(["url.js"]);
  for (const invalid of [null, 42, "", "http://", "file:///a", "blob:https://a/b", "javascript:1",
    "https://me:secret@host/a", "https://me@host/", "http://a\r\n/b", "https://a\\b"]) {
    assert.equal(PrismLink.parse(invalid), null, invalid);
  }
  assert.equal(PrismLink.parse("https://example.com/d?a=%2f+b&b=1#secret").href,
    "https://example.com/d?a=%2f+b&b=1");
});

function background(downloads = []) {
  const calls = [], marks = [], icons = [], alarms = [], stored = {capture: true};
  const prism = {downloads, result: {ok: true, message: "Success"}, list: null};
  let next = null;
  const browser = {
    runtime: {id: "test", onInstalled: signal(), onStartup: signal(), onMessage: signal(),
      sendNativeMessage: async (id, msg) => {
        if (msg.action === "list") return prism.list || {ok: true, message: "", downloads: prism.downloads};
        calls.push({id, msg: structuredClone(msg)});
        return prism.result;
      }},
    storage: {local: {get: async () => stored, set: async value => { Object.assign(stored, structuredClone(value)); }}},
    alarms: {onAlarm: signal(), create: () => alarms.push("on"), clear: () => alarms.push("off")},
    action: {setBadgeText: async ({text}) => { marks.push(text); }, setTitle: async ({title}) => { browser.title = title; },
      setIcon: async icon => { icons.push(icon); }},
    contextMenus: {
      onClicked: signal(), removeAll: async () => {}, create(info) { this.menu = info; }
    }
  };
  // Stands for the drawing: the widths of its two pills.
  const canvas = () => {
    const widths = [], nothing = () => {};
    return {toDataURL: () => widths, getContext: () => ({roundRect: (x, y, width) => widths.push(width),
      beginPath: nothing, fill: nothing, translate: nothing, scale: nothing, stroke: nothing})};
  };
  const start = () => run(manifest.background.scripts, {browser, document: {createElement: canvas}, Path2D: class {},
    setTimeout: (fn, delay) => { if (delay === 2000) next = fn; else return setTimeout(fn, delay); }});
  const settle = () => new Promise(resolve => setTimeout(resolve, 20));
  // How full the bar in the last icon is, from 0 to 1, or null for the plain icon.
  const bar = () => {
    if (typeof icons.at(-1)?.path !== "object") return null;
    const [track, fill] = icons.at(-1).path[64];
    return (fill - 14) / (track - 14);
  };
  return {calls, marks, icons, alarms, stored, prism, browser, start, bar, settle, ctx: start(),
    follows: () => next !== null, tick: async () => { const f = next; next = null; f(); await settle(); }};
}

test("one context menu hands off only the selected HTTP(S) URL and source", async () => {
  const {browser, calls} = background();
  await browser.runtime.onInstalled.trigger();
  const menu = browser.contextMenus;
  assert.equal(menu.menu.title, "Download with Prism");
  const click = info => menu.onClicked.trigger({menuItemId: menu.menu.id, ...info}, {incognito: true});
  await click({linkUrl: "https://files.example/test", srcUrl: "https://files.example/image.jpg"});
  await click({srcUrl: "https://files.example/image.jpg"});
  await click({srcUrl: "data:,bad"});
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0], {id: "dev.prism.manager", msg: {
    action: "download", source: "contextMenu", url: "https://files.example/test", incognito: true
  }});
  assert.equal(calls[1].msg.url, "https://files.example/image.jpg");
});

test("capture validates sender, deadline, toggle, file type and page origin", async () => {
  const {browser, calls} = background();
  const send = (msg = {}, sender = {}) => browser.runtime.onMessage.trigger({
    action: "capture", url: "https://files.example/a.zip", deadline: Date.now() + 60000,
    pageUrl: "https://fake.invalid", cookies: "private", headers: {guess: "no"}, ...msg
  }, {id: "test", tab: {incognito: false}, url: "https://site.example/#secret", ...sender});
  assert.equal((await send()).ok, true);
  assert.deepEqual(calls[0].msg, {action:"download", url:"https://files.example/a.zip",
    incognito: false, pageUrl: "https://site.example/", deadline:calls[0].msg.deadline, source:"capture"});
  assert.ok(calls[0].msg.deadline <= Date.now() + 12000);
  assert.equal((await send({url:"https://site.example/get", download:true})).ok, true);
  for (const args of [
    [{}, {id: "other"}], [{}, {tab: {incognito:true}}], [{}, {tab:{}}], [{}, {frameId: 1}], [{}, {tab:null}], [{}, {url:"about:blank"}],
    [{deadline: Date.now() - 1}], [{action:"download"}], [{url:"https://files.example/file.pdf"}],
    [{url:"https://files.example/get", download:true}]
  ]) assert.equal((await send(...args)).ok, false);
  browser.storage.local.get = async () => ({capture: false});
  assert.equal((await send()).ok, false);
  assert.equal(calls.length, 2);
});

test("native failures/invalid replies are not treated as acceptance", async () => {
  const {browser, ctx} = background();
  for (const result of [undefined, {ok: "yes"}, {ok:false}]) {
    browser.runtime.sendNativeMessage = async () => result;
    assert.equal((await ctx.PrismNative.download("https://site.example/", "popup", true)).ok, false);
  }
  browser.runtime.sendNativeMessage = async () => { throw new Error("no bridge"); };
  assert.equal((await ctx.PrismNative.send({action:"status"})).ok, false);
});

function content(isPrivate = false) {
  const calls = [], replay = [];
  const location = new URL("https://site.example/page");
  class Anchor {
    constructor(href, attrs = {}) { this.href = href; this.attrs = attrs; this.target = attrs.target; }
    getAttribute(k) { return k === "href" ? this.href : this.attrs[k]; }
    hasAttribute(k) { return k in this.attrs; }
    setAttribute(k, v) { this.attrs[k] = v; }
    click() { replay.push(this); }
  }
  const window = {addEventListener(name, callback) { this[name] = callback; }};
  const browser = {
    extension: {inIncognitoContext: isPrivate},
    storage: {local: {get: async () => ({})}, onChanged: signal()},
    runtime: {onMessage: signal(), sendMessage: async msg => { calls.push(msg); return {ok:true}; }}
  };
  const page = {links: []};
  const document = {querySelector: () => null, createElement: () => new Anchor(),
    querySelectorAll: () => page.links.map(href => new Anchor(href))};
  run(manifest.content_scripts[0].js, {browser, window, document, location, HTMLAnchorElement: Anchor,
    setTimeout: fn => setImmediate(fn), clearTimeout: clearImmediate});
  async function click(overrides = {}, href = "https://files.example/a.DMG?token=1", attrs = {}) {
    let prevented = false;
    await window.click({isTrusted: true, button: 0, cancelable: true, preventDefault() { prevented = true; },
      composedPath: () => [{}, new Anchor(href, attrs)], ...overrides});
    return prevented;
  }
  const toggle = enabled => browser.storage.onChanged.trigger({capture: {newValue: enabled}}, "local");
  return {browser, page, calls, click, location, replay, toggle};
}

test("capture is opt-in and preserves modifiers, synthetic events, navigation and inline formats", async () => {
  const {calls, click, toggle, replay} = content();
  assert.equal(await click(), false);
  toggle(true);
  for (const overrides of [{altKey:true},{metaKey:true},{ctrlKey:true},{shiftKey:true},
    {isTrusted:false},{button:1},{defaultPrevented:true},{cancelable:false}]) {
    assert.equal(await click(overrides), false);
  }
  for (const href of ["https://site.example/page#here", "https://site.example?a=.zip",
    "https://site.example/page.pdf", "blob:https://site.example/xyz"]) assert.equal(await click({}, href), false);
  assert.equal(await click({}, "https://files.example/a.zip", { target: "frame" }), false);
  assert.equal(await click(), true);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].newTab, false);
  assert.equal(await click({}, "https://files.example/a.zip", { target: "_blank" }), true);
  assert.equal(calls.pop().newTab, true);
  assert.equal(replay.length, 0);
  toggle(false);
  assert.equal(await click(), false);
});

test("private windows skip content listeners entirely", () => {
  const {browser} = content(true);
  assert.equal(browser.storage.onChanged.trigger, undefined);
  assert.equal(browser.runtime.onMessage.trigger, undefined);
});

test("decline, timeout or transport error replays once, including download attributes", async () => {
  for (const behavior of [async () => ({ok:false}), () => new Promise(() => {}),
    async () => { throw new Error("unavailable"); }]) {
    const {browser, click, replay, toggle} = content();
    browser.runtime.sendMessage = behavior;
    toggle(true);
    const url = "https://site.example/download?ticket=7";
    assert.equal(await click({}, url, {download:"myfile", referrerpolicy:"no-referrer"}), true);
    assert.equal(replay.length, 1);
    assert.equal(replay[0].href, url);
    assert.deepEqual(replay[0].attrs, {download:"myfile", referrerpolicy:"no-referrer"});
  }
});

test("a late decline never navigates a replacement page", async () => {
  const {browser, click, location, replay, toggle} = content();
  browser.runtime.sendMessage = async () => { location.pathname = "/elsewhere"; return {ok:false}; };
  toggle(true);
  await click();
  assert.equal(replay.length, 0);
});

const near = (value, expected) => assert.ok(value !== null && Math.abs(value - expected) < .04, `bar at ${value}, not ${expected}`);
const click = b => b.browser.contextMenus.onClicked.trigger({menuItemId: "prism-download", linkUrl: "https://a.example/b.zip"}, {});

test("the toolbar icon marks refused links, but not captures left to Safari", async () => {
  const b = background();
  b.prism.result = {ok: false, message: "No"};
  await b.browser.runtime.onMessage.trigger({action: "capture", url: "https://a.example/b.zip",
    deadline: Date.now() + 60000}, {id: "test", tab: {incognito: false}, url: "https://a.example/"});
  assert.ok(!b.marks.includes("!"));
  assert.equal(b.bar(), null);
  await click(b);
  assert.equal(b.marks.at(-1), "!");
  assert.equal(b.browser.title, "No");
  assert.equal(b.bar(), null);
});

test("the toolbar icon shows the joint progress, counts what finishes and rests", async () => {
  const old = {id: "old", status: "completed", finishedAt: 5}, one = {id: "one", status: "downloading", downloaded: 10, size: 100};
  const two = {id: "two", status: "downloading", downloaded: 90, size: 100};
  const b = background([two, one, old, {id: "p", status: "paused", downloaded: 0, size: 900}]);
  await click(b); await b.settle();
  near(b.bar(), .5);
  assert.equal(b.marks.at(-1), "");
  Object.assign(two, {status: "completed", finishedAt: 9});
  await b.tick();
  near(b.bar(), .1);
  assert.equal(b.marks.at(-1), "1");
  // A small file can come and go between two looks.
  b.prism.downloads.unshift({id: "small", status: "completed", finishedAt: 10});
  await b.tick();
  assert.equal(b.marks.at(-1), "2");
  assert.equal(b.alarms.at(-1), "on");
  Object.assign(one, {status: "completed", finishedAt: 11});
  await b.tick();
  assert.equal(b.bar(), 1);
  assert.equal(b.marks.at(-1), "3");
  assert.equal(b.alarms.at(-1), "off");
  assert.equal(b.follows(), false);
  await b.browser.runtime.onMessage.trigger({action: "seen"}, {id: "test"});
  await b.settle();
  assert.equal(b.bar(), null);
  assert.equal(b.marks.at(-1), "");
});

test("the icon carries on after Safari unloads and reloads the background page", async () => {
  const one = {id: "one", status: "downloading", downloaded: 10, size: 100}, two = {id: "two", status: "downloading", size: 100};
  const b = background([one, two]);
  await click(b); await b.settle();
  Object.assign(one, {status: "completed", finishedAt: 9});
  await b.tick();
  b.start();
  Object.assign(two, {status: "failed"});
  await b.browser.alarms.onAlarm.trigger();
  await b.settle();
  assert.equal(b.marks.at(-1), "!");
  assert.equal(b.stored.toolbar.finished, 1);
  assert.deepEqual(Object.keys(b.stored.toolbar).sort(), ["active", "failed", "finished", "last"]);
});

test("the bar shows from the click, before Prism accepts the link", async () => {
  const b = background();
  let accept;
  b.browser.runtime.sendNativeMessage = async (id, m) => m.action === "list" ? {ok: true, message: "", downloads: []} : new Promise(r => { accept = r; });
  const done = click(b);
  await b.settle();
  assert.equal(b.bar(), 0);
  accept({ok: false, message: "No"});
  await done;
  assert.equal(b.bar(), null);
  assert.equal(b.marks.at(-1), "!");
});

test("a download accepted while the last answer was on its way is still followed", async () => {
  const b = background();
  let answer;
  b.browser.runtime.sendNativeMessage = async (id, m) => m.action === "list" ? new Promise(r => { answer = r; }) : {ok: true, message: ""};
  await click(b);
  await click(b);
  answer({ok: true, message: "", downloads: []});
  await b.settle();
  assert.equal(b.follows(), true);
});

test("a closed Prism stops the icon, a missing answer tries again later", async () => {
  const b = background([{id: "one", status: "downloading", downloaded: 10, size: 100}]);
  await click(b); await b.settle();
  b.prism.list = {ok: false, message: "?"};
  await b.tick();
  assert.equal(b.follows(), false);
  assert.equal(b.alarms.at(-1), "on");
  b.prism.list = {ok: false, message: "Prism is closed.", state: "closed"};
  await b.browser.alarms.onAlarm.trigger(); await b.settle();
  assert.equal(b.alarms.at(-1), "off");
  assert.equal(b.bar(), null);
});

test("a declined link that opens a tab still opens one, once and only then", async () => {
  const b = background(), opened = [];
  b.browser.tabs = {create: async tab => { opened.push(structuredClone(tab)); }};
  const send = more => b.browser.runtime.onMessage.trigger({action: "capture", url: "https://a.example/b.zip", deadline: Date.now() + 60000, ...more},
    {id: "test", tab: {incognito: false, index: 3}, url: "https://a.example/"});
  assert.equal((await send({newTab: true})).ok, true);
  assert.deepEqual(opened, []);
  b.prism.result = {ok: false, message: "No"};
  assert.equal((await send({newTab: false})).ok, false);
  assert.deepEqual(opened, []);
  assert.equal((await send({newTab: true})).ok, true);
  assert.deepEqual(opened, [{url: "https://a.example/b.zip", index: 4}]);
  // Without a tab to open, the page itself continues.
  b.browser.tabs.create = async () => { throw new Error("no"); };
  assert.equal(await send({newTab: true}).then(r => r.ok, () => "error"), "error");
});

test("pages cannot clear the marks", async () => {
  const b = background();
  b.prism.result = {ok: false, message: "No"};
  await click(b);
  await b.browser.runtime.onMessage.trigger({action: "seen"}, {id: "test", tab: {incognito: false}, url: "https://a.example/"});
  assert.equal(b.stored.toolbar.failed, true);
});

test("a page is asked only for its direct file links, without repeats", async () => {
  const {browser, page} = content();
  page.links = ["https://d1.example/a%20b.part1.rar?k=1", "https://d1.example/a%20b.part1.rar?k=1#x", "https://site.example/info.html",
    "https://site.example/report.pdf", "javascript:void(0)"];
  assert.deepEqual([...await browser.runtime.onMessage.trigger({action: "links"})], ["https://d1.example/a%20b.part1.rar?k=1"]);
  assert.equal(browser.runtime.onMessage.trigger({action: "other"}), undefined);
});

// The popup tests use a real page, so they need a browser engine. Node skips them;
// WebTests.swift runs this whole file in WebKit.
const page = {skip: typeof DOMParser === "undefined"};
async function popup(answer, {title = "Prism downloads", links = [], language = "en"} = {}) {
  const document = new DOMParser().parseFromString(read("popup.html"), "text/html");
  const messages = [], settings = [], woken = [];
  let next;
  const browser = {
    i18n: i18n(language),
    tabs: {query: async () => [{id: 7, incognito: true}], sendMessage: async (id, m) => id === 7 && m.action === "links" ? links : null},
    action: {getTitle: async () => title},
    runtime: {sendMessage: async m => { woken.push(m.action); }, sendNativeMessage: async (id, message) => {
      messages.push(structuredClone(message));
      return answer(message);
    }},
    storage: {local: {get: async () => ({}), set: async value => { settings.push(structuredClone(value)); }}}
  };
  run(["url.js", "native.js", "popup.js"], {browser, document,
    setTimeout: (fn, delay) => { if (delay === 1000) next = fn; else return setTimeout(fn, delay); }});
  const settle = () => new Promise(resolve => setTimeout(resolve, 20));
  await settle();
  const $ = selector => document.querySelector(selector);
  return {$, messages, settings, woken, settle, all: s => [...document.querySelectorAll(s)],
    press: async selector => { $(selector).click(); await settle(); },
    tick: async () => { next(); await settle(); }};
}
const file = (id, status, more = {}) => ({id, status, fileName: `${id}.rar`, ...more});

test("the list shows live progress and keeps its rows between updates", page, async () => {
  let downloads = [file("a", "downloading", {percent: 64, downloaded: 1.4e9, size: 2.146e9, speed: 16.8e6, etaSeconds: 45}),
    file("b", "completed", {size: 3.5e8}), file("c", "failed", {error: "404"}), file("d", "paused", {downloaded: 5e5, size: 2e6})];
  const p = await popup(() => ({ok: true, message: "", downloads}));
  assert.deepEqual(p.all("li p").map(x => x.textContent),
    ["1.4 GB of 2.1 GB · 16.8 MB/s · 45 s", "350 MB", "Failed: 404", "Paused · 500 KB of 2 MB"]);
  assert.deepEqual(p.all("li .icon:nth-child(2)").map(x => x.title), ["Pause", "Show in Finder", "Retry", "Resume"]);
  assert.equal(p.$("li progress").value, 64);
  assert.deepEqual(p.all(".name").map(x => x.disabled), [true, false, true, true]);
  assert.equal(p.$("#notice").hidden, true);
  assert.equal(p.$("#page").hidden, true);
  const row = p.$("li");
  downloads = [file("n", "connecting"), file("a", "completed", {size: 2.146e9})];
  await p.tick();
  assert.deepEqual(p.all(".name").map(x => x.textContent), ["n.rar", "a.rar"]);
  assert.ok(p.all("li")[1] === row, "same row");
  downloads = [];
  await p.tick();
  assert.equal(p.all("li").length, 0);
  assert.equal(p.$("#notice").textContent, "No downloads yet.");
});

test("each button sends only its action and the download's id", page, async () => {
  let status = "downloading";
  const p = await popup(m => ({ok: true, message: "", downloads: [file("a", status)]}));
  const sent = () => p.messages.filter(m => m.action !== "list");
  await p.press("li .icon:nth-child(2)");
  status = "paused"; await p.tick();
  await p.press("li .icon:nth-child(2)");
  await p.press("li .icon:nth-child(3)");
  status = "completed"; await p.tick();
  await p.press("li .icon:nth-child(2)");
  await p.press("li .name");
  assert.deepEqual(sent(), ["pause", "resume", "remove", "reveal", "openFile"].map(action => ({action, id: "a"})));
});

test("names and errors from a site are text, never markup", page, async () => {
  const p = await popup(() => ({ok: true, message: "", downloads: [file("a", "failed", {fileName: "<img src=x>", error: "<b>x</b>"})]}));
  assert.equal(p.all("li img, li b").length, 0);
  assert.equal(p.$(".name").textContent, "<img src=x>");
});

test("a closed Prism offers to open it, and a missing permission explains itself", page, async () => {
  let reply = {ok: false, message: "Prism is closed.", state: "closed"};
  const p = await popup(m => m.action === "launch" ? {ok: true, message: ""} : reply);
  assert.equal(p.$("#launch").hidden, false);
  await p.press("#launch");
  assert.equal(p.messages.at(-1).action, "launch");
  await p.tick();
  assert.equal(p.$("#launch").hidden, true);
  assert.equal(p.$("#notice").textContent, "Opening Prism…");
  reply = {ok: false, message: "Turn it on", state: "disabled"};
  const q = await popup(() => reply);
  assert.equal(q.$("#launch").hidden, true);
  assert.equal(q.$("#notice").textContent, "Turn it on");
});

test("a failed action stays on screen after the next update", page, async () => {
  const p = await popup(m => m.action === "list" ? {ok: true, message: "", downloads: [file("a", "completed")]} : {ok: false, message: "Could not open."});
  await p.press("li .name");
  await p.tick();
  assert.equal(p.$("#notice").textContent, "Could not open.");
});

test("popup downloads only on explicit submit and stores only the capture preference", page, async () => {
  const p = await popup(() => ({ok: true, message: "", downloads: []}), {title: "Reason"});
  assert.equal(p.$("#result").textContent, "Reason");
  assert.deepEqual(p.woken, ["seen"]);
  assert.equal(p.$("#url").value, "");
  assert.equal(p.$("#capture").checked, false);
  await p.press("#capture");
  assert.deepEqual(p.settings, [{capture: true}]);
  const submit = async url => {
    p.$("#url").value = url;
    p.$("form").dispatchEvent(new Event("submit", {cancelable: true}));
    await p.settle();
  };
  await submit("javascript:1");
  assert.equal(p.messages.some(m => m.action === "download"), false);
  assert.equal(p.$("#result").hidden, false);
  await submit("https://site.example/other.zip");
  assert.deepEqual(p.messages.filter(m => m.action === "download"), [
    {action: "download", source: "popup", url: "https://site.example/other.zip", incognito: true}
  ]);
  assert.equal(p.$("#url").value, "");
  assert.deepEqual(p.settings, [{capture: true}]);
});

test("the popup offers the page's files and downloads only the chosen one", page, async () => {
  let ok = false;
  const p = await popup(m => m.action === "list" ? {ok: true, message: "", downloads: []} : {ok, message: "Could not."},
    {links: ["https://d1.example/k/a%20long%20file.part1.rar", "https://d1.example/k/a%20long%20file.part2.rar?t=1", "javascript:1"]});
  assert.deepEqual(p.all("#links .name").map(x => x.textContent), ["a long file.part1.rar", "a long file.part2.rar"]);
  assert.equal(p.$("#page").hidden, false);
  const sent = () => p.messages.filter(m => m.action !== "list");
  assert.deepEqual(sent(), []);
  const second = "#links li:nth-child(2) .icon";
  await p.press(second);
  assert.equal(p.$("#notice").textContent, "Could not.");
  assert.equal(p.$(second).disabled, false);
  assert.equal(p.$(second).textContent, "↓");
  ok = true;
  await p.press(second);
  assert.deepEqual(sent().at(-1), {action: "download", source: "popup", url: "https://d1.example/k/a%20long%20file.part2.rar?t=1", incognito: true});
  assert.equal(p.$(second).disabled, true);
  assert.equal(p.woken.length, 2);
});

test("the popup speaks the language of the Mac", page, async () => {
  const p = await popup(() => ({ok: true, message: "", downloads: [file("a", "paused", {downloaded: 1.4e9, size: 2.1e9})]}), {language: "es"});
  assert.equal(p.$("h1").textContent, "Descargas");
  assert.equal(p.$("li p").textContent, "En pausa · 1,4 GB de 2,1 GB");
  assert.equal(p.$("#url").placeholder, "Pega el enlace directo del archivo");
  assert.equal(p.$("#capture").type, "checkbox");
});
