/* Lattice website — enhancements the design system's script does not make.
   Runs before lattice.js (both deferred, in order), which then wires up the
   copy buttons added here. Every page reads and works without it. */
(function () {
  "use strict";

  // The theme switch only works with script, so it is hidden without it.
  var toggle = document.querySelector("[data-lt-theme-toggle]");
  if (toggle) {
    toggle.hidden = false;
    toggle.setAttribute("aria-pressed", document.documentElement.getAttribute("data-theme") === "dark" ? "true" : "false");
  }

  // Markdown code blocks become the design system's code block: a head with
  // the language, when there is one, and a copy button.
  var copyIcon = '<svg viewBox="0 0 16 16" aria-hidden="true"><rect x="5.5" y="5.5" width="8" height="8" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M10.5 3.5v-1a1 1 0 0 0-1-1h-6a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h1" fill="none" stroke="currentColor" stroke-width="1.5"/></svg>';
  var doneIcon = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 8.5l3 3 7-7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  document.querySelectorAll(".lt-prose pre").forEach(function (pre) {
    if (pre.closest(".lt-codeblock, .lt-cmd")) return;
    var code = pre.querySelector("code");
    var lang = code && code.getAttribute("data-lang");
    var block = document.createElement("div");
    block.className = "lt-codeblock";
    var head = document.createElement("div");
    head.className = "lt-codeblock-head";
    head.innerHTML = '<span></span><button type="button" class="lt-copy" aria-label="Copy code"><span class="lt-copy-idle">' + copyIcon +
      '<span class="lt-copy-label">Copy</span></span><span class="lt-copy-done">' + doneIcon + 'Copied</span></button><span class="lt-sr" aria-live="polite"></span>';
    head.firstChild.textContent = lang && lang !== "text" ? lang : "";
    pre.parentNode.insertBefore(block, pre);
    block.appendChild(head);
    block.appendChild(pre);
    pre.tabIndex = 0;
  });
})();
