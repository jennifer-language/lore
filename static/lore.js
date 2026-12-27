// SPDX-License-Identifier: LGPL-3.0-only
// SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
//
// The little JavaScript lore has; every page works without it. A file, never
// inline, so the Content-Security-Policy needs no 'unsafe-inline'.
//
// Colour mode: a reader's choice (auto, light, dark) is remembered in the
// browser and set as data-theme on the root; without one the page keeps the
// theme_mode the server wrote.
//
// Password strength: on the change-password form, the new password's
// estimated strength from POST /password/strength, shown as it is typed.
//
// Search in an export: no server answers /search, so the header's form
// (data-index) searches search.json here; without JavaScript it opens the
// list of all pages.
//
// Presence: an open edit form renews "editing" every 30 seconds (POST
// /presence/NAME), shows who else is editing, and says it left when the page
// is closed, so a closed tab drops out within a minute.
(function () {
  "use strict";
  var KEY = "lore-theme-mode";
  var root = document.documentElement;
  var serverMode = root.getAttribute("data-theme") || "auto";

  function stored() {
    try {
      return window.localStorage.getItem(KEY);
    } catch (e) {
      return null;
    }
  }

  function apply(mode) {
    if (mode === "light" || mode === "dark") {
      root.setAttribute("data-theme", mode);
    } else {
      root.removeAttribute("data-theme");
    }
  }

  var mode = stored() || serverMode;
  apply(mode);

  document.addEventListener("DOMContentLoaded", function () {
    var group = document.getElementById("lore-modes");
    if (!group) {
      return;
    }
    var buttons = group.querySelectorAll("[data-mode]");
    function mark() {
      buttons.forEach(function (b) {
        b.setAttribute("aria-checked", b.getAttribute("data-mode") === mode ? "true" : "false");
      });
    }
    buttons.forEach(function (b) {
      b.addEventListener("click", function () {
        mode = b.getAttribute("data-mode");
        try {
          window.localStorage.setItem(KEY, mode);
        } catch (e) {
          // A private window: the choice lasts for this page only.
        }
        apply(mode);
        mark();
      });
    });
    mark();
    group.hidden = false;
  });

  document.addEventListener("DOMContentLoaded", function () {
    var input = document.getElementById("lore-new");
    var out = document.getElementById("lore-strength");
    if (!input || !out || !window.fetch) {
      return;
    }
    var csrf = input.form.querySelector('input[name="csrf"]');
    var timer = null;
    input.addEventListener("input", function () {
      window.clearTimeout(timer);
      timer = window.setTimeout(function () {
        if (input.value === "") {
          out.textContent = "";
          return;
        }
        window.fetch(input.form.action + "/strength", {
          method: "POST",
          credentials: "same-origin",
          headers: {
            "Content-Type": "application/x-www-form-urlencoded",
            "X-CSRF-Token": csrf ? csrf.value : ""
          },
          body: "password=" + encodeURIComponent(input.value)
        }).then(function (resp) {
          return resp.ok ? resp.json() : null;
        }).then(function (s) {
          out.textContent = s ? "Strength: " + s.label + " (about " + s.bits + " bits)" : "";
        }).catch(function () {
          out.textContent = "";
        });
      }, 300);
    });
  });

  document.addEventListener("DOMContentLoaded", function () {
    var note = document.getElementById("lore-presence");
    var form = document.querySelector("form.lore-edit");
    if (!note || !form || !window.fetch) {
      return;
    }
    var url = note.getAttribute("data-url");
    var csrf = form.querySelector('input[name="csrf"]').value;
    function beat() {
      window.fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "X-CSRF-Token": csrf
        },
        body: ""
      }).then(function (resp) {
        return resp.ok ? resp.json() : null;
      }).then(function (s) {
        if (s) {
          note.textContent = s.editing;
          note.hidden = s.editing === "";
        }
      }).catch(function () {
        // Offline for a moment: the next beat tries again.
      });
    }
    beat();
    window.setInterval(beat, 30000);
    window.addEventListener("pagehide", function () {
      if (navigator.sendBeacon) {
        navigator.sendBeacon(url, new URLSearchParams({ csrf: csrf, leave: "1" }));
      }
    });
  });

  document.addEventListener("DOMContentLoaded", function () {
    var form = document.querySelector("form.lore-search[data-index]");
    var main = document.getElementById("content");
    if (!form || !main || !window.fetch) {
      return;
    }
    var indexUrl = form.getAttribute("data-index");
    var root = indexUrl.slice(0, indexUrl.length - "search.json".length);
    function terms(text) {
      return text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase()
        .split(/[^\p{L}\p{N}]+/u).filter(function (t) { return t !== ""; });
    }
    form.addEventListener("submit", function (event) {
      var wanted = terms(form.querySelector("input[name=q]").value);
      if (wanted.length === 0) {
        return;
      }
      event.preventDefault();
      window.fetch(indexUrl).then(function (resp) {
        return resp.json();
      }).then(function (pages) {
        var hits = pages.filter(function (p) {
          var have = terms(p.n + " " + p.t + " " + p.x);
          return wanted.every(function (t) { return have.indexOf(t) >= 0; });
        });
        main.textContent = "";
        var h = document.createElement("h1");
        h.textContent = "Search";
        main.appendChild(h);
        var list = document.createElement("ol");
        list.className = "lore-results";
        hits.forEach(function (p) {
          var li = document.createElement("li");
          var a = document.createElement("a");
          a.href = root + p.u;
          a.textContent = p.t || p.n;
          li.appendChild(a);
          list.appendChild(li);
        });
        main.appendChild(hits.length > 0 ? list : document.createTextNode(
          "No page holds every one of these words."));
      }).catch(function () {
        form.submit();
      });
    });
  });
  // Live preview: the text, rendered in its own format a moment after the
  // writer stops typing. The Preview button does the same without
  // JavaScript (and converts, when another format is chosen).
  document.addEventListener("DOMContentLoaded", function () {
    var form = document.querySelector("form.lore-edit[data-preview]");
    var pane = document.getElementById("lore-live");
    if (!form || !pane || !window.fetch) {
      return;
    }
    var url = form.getAttribute("data-preview");
    var text = form.querySelector("textarea[name=body]");
    var format = form.querySelector('input[name="text_format"]');
    var csrf = form.querySelector('input[name="csrf"]').value;
    var timer = null;
    function render() {
      window.fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "X-CSRF-Token": csrf
        },
        body: new URLSearchParams({ csrf: csrf, format: format.value, body: text.value })
      }).then(function (resp) {
        return resp.ok ? resp.json() : null;
      }).then(function (p) {
        if (p) {
          // The server's HTML: doctree escaped it, raw HTML dropped.
          pane.innerHTML = p.html;
          pane.hidden = false;
        }
      }).catch(function () {
        // Offline for a moment: the next keystroke tries again.
      });
    }
    text.addEventListener("input", function () {
      window.clearTimeout(timer);
      timer = window.setTimeout(render, 700);
    });
  });
})();
