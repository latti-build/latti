/* Lattice — progressive enhancement for plain HTML. No framework, no network.
   Everything works without this script except: the copy buttons, tab keyboard
   handling, the in-page navigation's current-section marker, the graph toggle
   and the theme switch. Load it once; it enhances the document on load, and
   Lattice.enhance(root) enhances content added later. Idempotent. */
(function () {
  "use strict";
  var DONE = "ltEnhanced";
  var isMac = /Mac|iPhone|iPad/.test((navigator.platform || "") + (navigator.userAgent || ""));

  function store(key, value) {
    try { if (value === undefined) return window.localStorage.getItem(key); window.localStorage.setItem(key, value); } catch (e) { return null; }
    return null;
  }

  /* ---- Copy ---- */
  function copyText(btn) {
    var explicit = btn.getAttribute("data-copy");
    if (explicit !== null) return explicit;
    var cmd = btn.closest(".lt-cmd");
    if (cmd) {
      var scope = cmd.querySelector(".lt-tabpanel:not([hidden])") || cmd;
      return Array.prototype.map.call(scope.querySelectorAll(".lt-cmd-text"), function (n) { return n.textContent; }).join("\n");
    }
    var block = btn.closest(".lt-codeblock");
    var code = block && block.querySelector("pre code");
    return code ? code.textContent.replace(/\n$/, "") : "";
  }
  function selectFor(btn) {
    var host = btn.closest(".lt-cmd, .lt-codeblock");
    var target = host && (host.querySelector(".lt-tabpanel:not([hidden]) pre") || host.querySelector("pre"));
    if (!target) return;
    var range = document.createRange(); range.selectNodeContents(target);
    var sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(range);
  }
  function setState(btn, state) {
    var live = btn.querySelector("[aria-live]") || (btn.parentNode && btn.parentNode.querySelector("[aria-live]"));
    btn.setAttribute("data-state", state);
    if (state === "copied") { if (live) live.textContent = "Copied to clipboard"; }
    if (state === "failed") {
      var idle = btn.querySelector(".lt-copy-label");
      if (idle) idle.textContent = "Press " + (isMac ? "⌘C" : "Ctrl+C");
      if (live) live.textContent = "Copy failed. The text is selected; press " + (isMac ? "Command C" : "Control C") + ".";
      selectFor(btn);
    }
    clearTimeout(btn._ltTimer);
    btn._ltTimer = setTimeout(function () {
      btn.removeAttribute("data-state");
      var idle = btn.querySelector(".lt-copy-label");
      if (idle && idle.getAttribute("data-label")) idle.textContent = idle.getAttribute("data-label");
      if (live) live.textContent = "";
    }, state === "failed" ? 6000 : 2000);
  }
  function onCopy(btn) {
    var text = copyText(btn);
    var ok = function () { setState(btn, "copied"); };
    var fail = function () { setState(btn, "failed"); };
    if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(ok, fail);
    else {
      try {
        var ta = document.createElement("textarea");
        ta.value = text; ta.setAttribute("readonly", ""); ta.style.position = "fixed"; ta.style.opacity = "0";
        document.body.appendChild(ta); ta.select();
        var res = document.execCommand("copy"); document.body.removeChild(ta);
        res ? ok() : fail();
      } catch (e) { fail(); }
    }
  }

  /* ---- Tabs (platform switch) ---- */
  function selectTab(tab, focus) {
    var list = tab.closest("[role=tablist]");
    var tabs = list.querySelectorAll("[role=tab]");
    Array.prototype.forEach.call(tabs, function (t) {
      var on = t === tab;
      t.setAttribute("aria-selected", on ? "true" : "false");
      t.tabIndex = on ? 0 : -1;
      var panel = document.getElementById(t.getAttribute("aria-controls"));
      if (panel) panel.hidden = !on;
    });
    if (focus) tab.focus();
  }
  function enhanceTabs(list) {
    var tabs = Array.prototype.slice.call(list.querySelectorAll("[role=tab]"));
    var remembered = store("lattice.platform");
    tabs.forEach(function (t) {
      t.addEventListener("click", function () {
        selectTab(t, false);
        var p = t.getAttribute("data-platform");
        if (p) {
          store("lattice.platform", p);
          document.querySelectorAll('[role=tab][data-platform="' + p + '"]').forEach(function (o) { if (o !== t) selectTab(o, false); });
        }
      });
      t.addEventListener("keydown", function (e) {
        var i = tabs.indexOf(t), n = null;
        if (e.key === "ArrowRight") n = tabs[(i + 1) % tabs.length];
        if (e.key === "ArrowLeft") n = tabs[(i - 1 + tabs.length) % tabs.length];
        if (e.key === "Home") n = tabs[0];
        if (e.key === "End") n = tabs[tabs.length - 1];
        if (n) { e.preventDefault(); n.click(); n.focus(); }
      });
    });
    var start = remembered && tabs.filter(function (t) { return t.getAttribute("data-platform") === remembered; })[0];
    selectTab(start || tabs.filter(function (t) { return t.getAttribute("aria-selected") === "true"; })[0] || tabs[0], false);
  }

  /* ---- In-page navigation: mark the section being read ---- */
  function enhanceToc(toc) {
    if (!("IntersectionObserver" in window)) return;
    var links = Array.prototype.slice.call(toc.querySelectorAll('ol a[href^="#"]'));
    var map = new Map();
    links.forEach(function (a) {
      var h = document.getElementById(decodeURIComponent(a.getAttribute("href").slice(1)));
      if (h) map.set(h, a);
    });
    var visible = new Set();
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (en) { en.isIntersecting ? visible.add(en.target) : visible.delete(en.target); });
      var first = null;
      map.forEach(function (a, h) { if (!first && visible.has(h)) first = a; });
      if (first) links.forEach(function (a) { a === first ? a.setAttribute("aria-current", "location") : a.removeAttribute("aria-current"); });
    }, { rootMargin: "0px 0px -60% 0px" });
    map.forEach(function (_, h) { io.observe(h); });
  }

  /* ---- Graph: show or hide the highlighted path ---- */
  function enhanceGraphToggle(btn) {
    btn.addEventListener("click", function () {
      var fig = btn.closest(".lt-graph") || document.getElementById(btn.getAttribute("aria-controls"));
      if (!fig) return;
      var on = fig.getAttribute("data-highlight") !== "on";
      fig.setAttribute("data-highlight", on ? "on" : "off");
      btn.setAttribute("aria-pressed", on ? "true" : "false");
    });
  }

  /* ---- Theme ---- */
  var theme = {
    get: function () { return store("lattice.theme") || "system"; },
    resolve: function (pref) {
      if (pref === "light" || pref === "dark") return pref;
      return window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
    },
    set: function (pref, root) {
      (root || document.documentElement).setAttribute("data-theme", theme.resolve(pref));
      if (!root) store("lattice.theme", pref);
    }
  };
  function enhanceThemeToggle(btn) {
    btn.addEventListener("click", function () {
      var scope = btn.getAttribute("data-scope") ? document.querySelector(btn.getAttribute("data-scope")) : null;
      var target = scope || document.documentElement;
      var next = target.getAttribute("data-theme") === "dark" ? "light" : "dark";
      if (scope) scope.setAttribute("data-theme", next); else theme.set(next);
      btn.setAttribute("aria-pressed", next === "dark" ? "true" : "false");
      var label = btn.querySelector("[data-theme-label]");
      if (label) label.textContent = next === "dark" ? "Dark" : "Light";
    });
  }

  function each(root, sel, fn) {
    Array.prototype.forEach.call(root.querySelectorAll(sel), function (el) {
      if (el.dataset[DONE + sel.length]) return;
      el.dataset[DONE + sel.length] = "1";
      fn(el);
    });
  }
  function enhance(root) {
    root = root || document;
    each(root, ".lt-copy", function (b) {
      var idle = b.querySelector(".lt-copy-label");
      if (idle) idle.setAttribute("data-label", idle.textContent);
      b.addEventListener("click", function () { onCopy(b); });
    });
    each(root, "[role=tablist]", enhanceTabs);
    each(root, ".lt-toc", enhanceToc);
    each(root, "[data-lt-graph-toggle]", enhanceGraphToggle);
    each(root, "[data-lt-theme-toggle]", enhanceThemeToggle);
  }

  window.Lattice = { version: "0.1.0", enhance: enhance, theme: theme };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", function () { enhance(document); });
  else enhance(document);
})();
