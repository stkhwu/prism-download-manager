(() => {
  const $ = selector => document.querySelector(selector);
  const list = $("#list"), notice = $("#notice"), launch = $("#launch");
  const field = $("#url"), sendButton = $("#send"), result = $("#result"), capture = $("#capture");
  const rows = new Map();
  const text = PrismNative.text, language = text("language");
  document.documentElement.lang = language;
  for (const element of document.querySelectorAll("[data-text]")) element.textContent = text(element.dataset.text);
  field.placeholder = text("linkHint");
  field.setAttribute("aria-label", text("linkLabel"));
  let incognito = Boolean(browser.extension?.inIncognitoContext);
  let opening = false;

  const number = value => value.toLocaleString(language, {maximumFractionDigits: value < 100 ? 1 : 0});
  function bytes(value) {
    const units = ["bytes", "KB", "MB", "GB", "TB"];
    let unit = 0;
    while (value >= 1000 && unit < units.length - 1) { value /= 1000; unit++; }
    return `${number(value)} ${units[unit]}`;
  }
  function time(seconds) {
    if (seconds < 60) return `${Math.ceil(seconds)} s`;
    const minutes = Math.round(seconds / 60);
    return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
  }
  function describe(d) {
    const amount = d.size ? text("amount", bytes(d.downloaded || 0), bytes(d.size)) : bytes(d.downloaded || 0);
    switch (d.status) {
      case "downloading": return [amount, d.speed > 0 && `${bytes(d.speed)}/s`,
        d.etaSeconds > 0 && time(d.etaSeconds)].filter(Boolean).join(" · ");
      case "connecting": return text("connecting");
      case "retrying": return `${text("retrying")} · ${amount}`;
      case "processing": return text("finishing");
      case "queued": return text("queued");
      case "completed": return d.size ? bytes(d.size) : text("done");
      case "failed": return d.error ? text("failedWhy", d.error) : text("failed");
      default: return `${text("paused")} · ${amount}`;
    }
  }
  function say(message) {
    notice.textContent = message;
    notice.hidden = !message;
  }
  // A problem stays readable for a while instead of leaving with the next update.
  let warned = 0;
  function warn(message) {
    warned = Date.now() + 6000;
    say(message);
  }

  // Clears the marks on the toolbar icon and has it follow what is running.
  const wake = () => browser.runtime.sendMessage({action: "seen"}).catch(() => {});

  // A long name is cut in the middle, so "part1.rar" and "part2.rar" stay apart.
  function setName(element, name) {
    if (element.title === name) return;
    element.title = name;
    const start = document.createElement("span"), end = document.createElement("span");
    start.textContent = name.slice(0, -12);
    end.textContent = name.slice(-12);
    element.replaceChildren(start, end);
  }

  async function act(action, id) {
    const reply = await PrismNative.send({action, id});
    if (action === "resume") wake();
    await refresh();
    if (!reply.ok && !reply.state) warn(reply.message);
  }
  function button(className, press) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = className;
    b.addEventListener("click", press);
    return b;
  }
  function makeRow(id) {
    const item = document.createElement("li");
    const row = {item, status: ""};
    row.name = button("name", () => act("openFile", id));
    row.bar = document.createElement("progress");
    row.bar.max = 100;
    row.detail = document.createElement("p");
    row.main = button("icon", () => act(row.action, id));
    row.remove = button("icon", () => act("remove", id));
    row.remove.textContent = "✕";
    item.append(row.name, row.main, row.remove, row.bar, row.detail);
    return row;
  }
  // Rows are kept and updated in place, so a button never moves under the pointer.
  function show(downloads) {
    const seen = new Set();
    downloads.forEach((d, index) => {
      seen.add(d.id);
      if (!rows.has(d.id)) rows.set(d.id, makeRow(d.id));
      const row = rows.get(d.id);
      const done = d.status === "completed", running = PrismNative.running(d);
      const [action, icon, label] = done ? ["reveal", "🔍", text("reveal")]
        : running ? ["pause", "⏸︎", text("pause")] : ["resume", "▶︎", text(d.status === "failed" ? "retry" : "resume")];
      row.action = action;
      setName(row.name, d.fileName);
      row.name.disabled = !done;
      row.main.textContent = icon;
      row.main.title = label;
      row.main.setAttribute("aria-label", `${label}: ${d.fileName}`);
      row.remove.title = text(done ? "remove" : "cancel");
      row.remove.setAttribute("aria-label", `${row.remove.title}: ${d.fileName}`);
      row.bar.hidden = done;
      if (typeof d.percent === "number") row.bar.value = d.percent; else row.bar.removeAttribute("value");
      row.detail.textContent = describe(d);
      if (list.children[index] !== row.item) list.insertBefore(row.item, list.children[index] || null);
    });
    for (const [id, row] of rows) if (!seen.has(id)) { row.item.remove(); rows.delete(id); }
  }

  let last = 0;
  async function refresh() {
    const turn = ++last;
    const reply = await PrismNative.send({action: "list"});
    if (turn !== last) return; // A newer answer is on its way.
    launch.hidden = reply.state !== "closed" || opening;
    if (reply.ok) opening = false;
    list.hidden = !reply.ok;
    if (reply.ok) show(reply.downloads);
    if (reply.ok && Date.now() < warned) return;
    say(!reply.ok ? (opening ? text("openingPrism") : reply.message) : reply.downloads.length ? "" : text("empty"));
  }
  (async function follow() {
    await refresh();
    setTimeout(follow, 1000);
  })();

  launch.addEventListener("click", async () => {
    opening = true;
    launch.hidden = true;
    say(text("openingPrism"));
    await PrismNative.send({action: "launch"});
    setTimeout(() => { opening = false; }, 10000);
  });

  // A link that Prism refused left its reason in the icon's title.
  (async () => {
    try {
      const reason = await browser.action.getTitle({});
      if (reason && reason !== text("title")) report(reason);
    } catch { /* Optional toolbar feedback. */ }
    wake();
  })();

  // Offers the files the current page links to, by the name in their address.
  function offer(link) {
    const url = PrismLink.parse(link);
    if (!url) return;
    let name = url.pathname.split("/").pop();
    try { name = decodeURIComponent(name); } catch { /* Keep it encoded. */ }
    const item = document.createElement("li"), file = document.createElement("span");
    file.className = "name";
    setName(file, name || url.hostname);
    const get = button("icon", async () => {
      get.disabled = true;
      get.textContent = "…";
      const reply = await PrismNative.download(url.href, "popup", incognito);
      if (!reply.ok) {
        get.disabled = false;
        get.textContent = "↓";
        return warn(reply.message);
      }
      get.textContent = "✓";
      wake();
      await refresh();
    });
    get.textContent = "↓";
    get.title = text("downloadFrom", url.hostname);
    get.setAttribute("aria-label", text("downloadFile", name));
    item.append(file, get);
    $("#links").append(item);
    $("#page").hidden = false;
  }
  (async () => {
    try {
      const [tab] = await browser.tabs.query({active: true, currentWindow: true});
      incognito = tab?.incognito ?? incognito;
      const links = await browser.tabs.sendMessage(tab.id, {action: "links"});
      if (Array.isArray(links)) links.forEach(offer);
    } catch { /* Not a web page, or Safari has not allowed the extension there. */ }
  })();
  // Safari focuses the first control on opening. Show the ring only to who uses the keyboard.
  document.addEventListener("keydown", event => {
    if (event.key === "Tab") document.documentElement.classList.add("keys");
  });

  browser.storage.local.get("capture").then(data => {
    capture.checked = data.capture === true;
    capture.disabled = false;
  }).catch(() => warn(text("readError")));
  capture.addEventListener("change", async () => {
    capture.disabled = true;
    try {
      await browser.storage.local.set({capture: capture.checked});
    } catch {
      capture.checked = !capture.checked;
      warn(text("saveError"));
    } finally {
      capture.disabled = false;
    }
  });

  function report(message) {
    result.textContent = message;
    result.hidden = !message;
    if (message) $("details").open = true;
  }
  field.addEventListener("input", () => report(""));
  $("form").addEventListener("submit", async event => {
    event.preventDefault();
    if (sendButton.disabled) return;
    sendButton.disabled = true;
    const reply = await PrismNative.download(field.value.trim(), "popup", incognito);
    sendButton.disabled = false;
    report(reply.ok ? "" : reply.message);
    if (!reply.ok) return;
    field.value = "";
    $("details").open = false;
    wake();
    await refresh();
  });
})();
