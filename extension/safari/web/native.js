// Only extension pages can reach the native handler. Never relay arbitrary
// message dictionaries or web page headers to the app.
globalThis.PrismNative = Object.freeze({
  text: (key, ...values) => browser.i18n.getMessage(key, values),

  running: download => ["queued", "connecting", "downloading", "retrying", "processing"].includes(download.status),

  async send(request) {
    const failure = {ok: false, message: this.text("noReply")};
    let timer;
    try {
      const response = await Promise.race([
        browser.runtime.sendNativeMessage("dev.prism.manager", request),
        new Promise(resolve => {
          const timeout = request.deadline ? Math.max(0, request.deadline - Date.now() + 700)
            : request.action === "download" ? 30000 : 4500;
          timer = setTimeout(() => resolve(failure), timeout);
        })
      ]);
      if (typeof response?.ok !== "boolean") return failure;
      return {
        ok: response.ok,
        message: typeof response.message === "string" && response.message
          ? response.message : response.ok ? "" : this.text("declined"),
        state: response.state,
        downloads: Array.isArray(response.downloads) ? response.downloads : []
      };
    } catch {
      return failure;
    } finally {
      clearTimeout(timer);
    }
  },

  async download(value, source, incognito, capture = {}) {
    const link = PrismLink.parse(value);
    if (!link) return {ok: false, message: this.text("badLink")};
    const request = {action: "download", source, url: link.href, incognito: Boolean(incognito)};
    if (source === "capture") {
      const page = PrismLink.parse(capture.pageUrl);
      if (!page || !Number.isSafeInteger(capture.deadline) || capture.deadline <= Date.now()) {
        return {ok: false, message: this.text("staysInSafari")};
      }
      request.pageUrl = page.href;
      request.deadline = Math.min(capture.deadline, Date.now() + 12000);
    }
    return this.send(request);
  }
});
