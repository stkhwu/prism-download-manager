// Runs web.mjs in WebKit, without Node or a window, so the popup tests have a real page.
// Usage: WebTests <the "extension/safari" folder>
import AppKit
import WebKit

let safari = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let root = safari.deletingLastPathComponent().deletingLastPathComponent()
var files = [String: String]()
for folder in ["extension/safari/web", "extension/static", "assets/brand"] {
    let base = root.appendingPathComponent(folder)
    for case let u as URL in FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)! {
        files[u.standardizedFileURL.path] = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
    }
}
let tests = try String(contentsOf: safari.appendingPathComponent("tests/web.mjs"), encoding: .utf8)
    .split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("import ") }
    .joined(separator: "\n").replacingOccurrences(of: "import.meta.url", with: "HERE")

let stubs = #"""
// WebKit rounds the timers of a page that is not on screen up to a second, so these count the time.
const pending = new Map();
let lastTimer = 0;
const setTimeout = (fn, delay = 0) => {
  const id = ++lastTimer, due = performance.now() + delay, { port1, port2 } = new MessageChannel();
  pending.set(id, port1);
  port1.onmessage = () => {
    if (!pending.has(id)) return;
    if (performance.now() < due) return port2.postMessage(0);
    clearTimeout(id);
    fn();
  };
  port2.postMessage(0);
  return id;
};
const clearTimeout = id => { pending.get(id)?.close(); pending.delete(id); };
const queue = [], test = (name, options, f = options) => queue.push([name, f]);
const show = v => { try { return JSON.stringify(v) } catch { return String(v) } };
const fail = (m, a, b) => { throw new Error(`${m ?? ""} got ${show(a)}, expected ${show(b)}`) };
const same = (a, b) => {
  if (Object.is(a, b)) return true;
  if (typeof a !== "object" || typeof b !== "object" || !a || !b) return false;
  if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
  const x = Object.keys(a), y = Object.keys(b);
  return x.length === y.length && x.every(k => Object.hasOwn(b, k) && same(a[k], b[k]));
};
const assert = {
  equal: (a, b, m) => Object.is(a, b) || fail(m, a, b),
  deepEqual: (a, b, m) => same(a, b) || fail(m, a, b),
  ok: (a, m) => a || fail(m, a, true)
};
const path = u => decodeURIComponent(u.pathname);
const existsSync = u => Object.hasOwn(FILES, path(u));
const readFileSync = u => existsSync(u) ? FILES[path(u)] : fail("missing " + u);
const setImmediate = f => setTimeout(f, 0), clearImmediate = clearTimeout;
const vm = {
  createContext: c => {
    // Inside `with`, WebKit rejects timers called as methods.
    for (const k of ["setTimeout", "clearTimeout"]) { const f = c[k]; c[k] = (...a) => f(...a); }
    return c.globalThis = c;
  },
  runInContext: (code, c) => new Function("c", `with (c) { ${code}\n }`)(c)
};
"""#
let ending = #"""
const report = [];
for (const [name, f] of queue) {
  try { await f(); report.push("ok     " + name) } catch (e) { report.push("FAILED " + name + ": " + e.message) }
}
return report;
"""#

NSApplication.shared.setActivationPolicy(.prohibited)
let view = WKWebView()
let code = stubs + tests + "\n" + ending
view.callAsyncJavaScript(code,
    arguments: ["FILES": files, "HERE": safari.appendingPathComponent("tests/web.mjs").absoluteString],
    in: nil, in: .defaultClient) { result in
    switch result {
    case .success(let v):
        let lines = v as? [String] ?? []
        print(lines.joined(separator: "\n"))
        let bad = lines.filter { $0.hasPrefix("FAILED") }.count
        print("\(lines.count - bad) of \(lines.count) web tests passed")
        exit(bad == 0 && !lines.isEmpty ? 0 : 1)
    case .failure(let e): print("did not run: \((e as NSError).userInfo)"); exit(2)
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("timed out"); exit(3) }
NSApp.run()
