/*
 * Docs frame: the phone menu, the "On this page" marker, and search.
 * No dependencies. The search index (search.js) is built by tools/build_docs.py and loads
 * the first time the search box is used. tools/check_docs.py runs search() below.
 *
 * Index shape: {pages: [[file, title, weight], ...],
 *               sections: [[page, heading, anchor, text, parent heading], ...]}
 */
(function () {
  "use strict";

  // ---------------------------------------------------------------- ranking

  // Without a prototype, so that a search for "constructor" finds no built-in function here.
  function table(words) { return Object.assign(Object.create(null), words); }
  var STOP = table({
    a: 1, an: 1, the: 1, to: 1, of: 1, in: 1, on: 1, for: 1, and: 1, or: 1, is: 1, are: 1,
    do: 1, does: 1, how: 1, i: 1, my: 1, can: 1, it: 1, with: 1, what: 1
  });
  // Used for a word only when no page uses the word itself.
  var SYNONYMS = table({
    storage: ["disk", "space"],
    disk: ["storage"],
    shortcut: ["hotkey"],
    shortcuts: ["hotkey"],
    hotkey: ["shortcut"],
    srt: ["subtitles"],
    subtitle: ["srt"],
    subtitles: ["srt"],
    crash: ["stops", "failed", "troubleshooting"],
    crashes: ["stops", "failed", "troubleshooting"],
    mic: ["microphone"],
    price: ["cost", "free"],
    cost: ["free"],
    delete: ["remove", "uninstall"],
    gatekeeper: ["notarized"],
    malware: ["notarized"],
    unverified: ["notarized"],
    unidentified: ["notarized"],
    wont: ["cannot", "blocks"],
    cant: ["cannot"],
    blocked: ["blocks"],
    sparkle: ["updates"],
    flashcard: ["anki"],
    flashcards: ["anki"],
    timetables: ["timetable"]
  });

  // "8GB" and "8 GB" are the same two words.
  function words(text) {
    return String(text).toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "")
      .replace(/['\u2019]/g, "").replace(/(\d)([a-z])/g, "$1 $2").match(/[a-z0-9]+/g) || [];
  }
  // A word matches when it starts with the term, so "lid" finds "lid" and not "slide".
  function hit(word, term) {
    return term.length < 2 ? word === term : word.indexOf(term) === 0;
  }
  // "blocked" also finds "blocks" and "blocking". Only a long word loses its ending.
  function stem(term) {
    var m = /^([a-z0-9]{4,}?)(?:ed|ing)$/.exec(term);
    return m ? m[1] : term;
  }
  function count(list, term) {
    var n = 0;
    for (var i = 0; i < list.length; i++) if (hit(list[i], term)) n++;
    return n;
  }

  function prepare(data) {
    if (data.rows) return data;
    data.rows = data.sections.map(function (s, n) {
      var page = data.pages[s[0]];
      var tw = words(page[1]);
      return {
        n: n, page: s[0], file: page[0], title: page[1], weight: page[2] || 1,
        head: s[1], anchor: s[2], text: s[3], parent: s[4] || "",
        tw: tw,
        // The page intro has no heading of its own, so its title counts as the heading.
        hw: s[1] ? words(s[1]) : tw,
        pw: words(s[4] || ""),
        bw: words(s[3])
      };
    });
    data.rows.forEach(function (r) {
      r.bn = " " + r.bw.join(" ");
      r.hn = " " + r.hw.join(" ");
      r.tn = " " + r.tw.join(" ");
    });
    return data;
  }

  function parse(q) {
    var all = words(q);
    var terms = all.filter(function (w) { return !STOP[w]; });
    return terms.length ? terms : all;
  }

  function rowScore(row, forms) {
    // forms: for each query word, the words that may stand for it.
    var total = 0;
    for (var i = 0; i < forms.length; i++) {
      var best = 0;
      for (var j = 0; j < forms[i].length; j++) {
        var f = forms[i][j].term;
        var s = 0;
        if (count(row.tw, f)) s += 10;
        if (count(row.hw, f)) s += 5;
        if (!row.head && count(row.tw, f)) s += 4; // a page's own title brings up that page first
        if (count(row.pw, f)) s += 2;
        var c = count(row.bw, f);
        if (c) s += (1 + Math.min(c - 1, 5) * 0.3) * (s ? 1 : row.weight);
        s *= forms[i][j].weight;
        if (s > best) best = s;
      }
      if (!best) return 0;
      total += best;
    }
    return total;
  }

  function phraseBonus(row, terms) {
    if (terms.length < 2) return 0;
    var p = " " + terms.join(" ");
    return (row.tn.indexOf(p) !== -1 ? 6 : 0) + (row.hn.indexOf(p) !== -1 ? 6 : 0) +
      (row.bn.indexOf(p) !== -1 ? 3 : 0);
  }

  // All matching sections, best first. Every query word must match (as the start of a word).
  function search(data, q) {
    prepare(data);
    var terms = parse(q);
    if (!terms.length) return { terms: [], forms: [], hits: [] };
    var forms = terms.map(function (t) {
      var s = stem(t);
      var literal = data.rows.some(function (r) {
        return count(r.tw, s) || count(r.hw, s) || count(r.pw, s) || count(r.bw, s);
      });
      var list = [{ term: s, weight: 1 }];
      if (!literal) (SYNONYMS[t] || []).forEach(function (w) { list.push({ term: w, weight: 0.7 }); });
      return list;
    });
    var hits = [];
    data.rows.forEach(function (row) {
      var s = rowScore(row, forms);
      if (s) hits.push({ row: row, score: s + phraseBonus(row, terms) });
    });
    hits.sort(function (a, b) { return b.score - a.score || a.row.n - b.row.n; });
    return { terms: terms, forms: forms, hits: hits };
  }

  // The first screen: best sections first, at most two from one page, so one long page
  // does not push every other page out.
  function top(hits, limit, perPage) {
    var seen = {}, out = [];
    for (var i = 0; i < hits.length && out.length < limit; i++) {
      var p = hits[i].row.page;
      if ((seen[p] || 0) >= perPage) continue;
      seen[p] = (seen[p] || 0) + 1;
      out.push(hits[i]);
    }
    return out;
  }

  function escapeHtml(text) {
    return String(text).replace(/[&<>"']/g, function (ch) {
      return ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[ch];
    });
  }
  function matcher(forms) {
    var list = [];
    forms.forEach(function (f) { f.forEach(function (x) { if (list.indexOf(x.term) === -1) list.push(x.term); }); });
    if (!list.length) return null;
    // The index drops apostrophes, so "wont" has to mark "won't" too.
    var loose = list.map(function (w) { return w.split("").join("['\u2019]?"); });
    return new RegExp("(^|[^A-Za-z0-9])((?:" + loose.join("|") + ")[A-Za-z0-9]*)", "gi");
  }
  function mark(text, re) {
    if (!re) return escapeHtml(text);
    var out = "", last = 0, m;
    re.lastIndex = 0;
    while ((m = re.exec(text))) {
      var start = m.index + m[1].length;
      out += escapeHtml(text.slice(last, start)) + "<mark>" + escapeHtml(m[2]) + "</mark>";
      last = start + m[2].length;
    }
    return out + escapeHtml(text.slice(last));
  }
  function snippet(text, re) {
    if (!text) return "";
    var span = 150, from = 0;
    if (re) {
      re.lastIndex = 0;
      var m = re.exec(text);
      if (m) {
        from = Math.max(0, m.index + m[1].length - 45);
        if (from > 0) {
          var sp = text.indexOf(" ", from);
          from = sp === -1 || sp - from > 20 ? from : sp + 1;
        }
      }
    }
    var cut = text.slice(from, from + span);
    if (from + span < text.length) {
      var lastSpace = cut.lastIndexOf(" ");
      if (lastSpace > span - 30) cut = cut.slice(0, lastSpace);
    }
    return (from > 0 ? "\u2026" : "") + mark(cut, re) + (from + cut.length < text.length ? "\u2026" : "");
  }

  if (typeof module === "object" && module.exports) {
    module.exports = { search: search, top: top };
  }
  if (typeof document === "undefined") return;

  // ---------------------------------------------------------------- menu

  var me = document.currentScript;
  var indexSrc = (me && me.getAttribute("data-search")) || "search.js";
  var side = document.getElementById("side");
  var menu = document.getElementById("menu");
  var wide = window.matchMedia ? window.matchMedia("(min-width: 821px)") : null;

  // Scroll the sidebar itself (not the page) so the current page is in view.
  function revealCurrent() {
    if (!side) return;
    var cur = side.querySelector('[aria-current="page"]');
    if (!cur || !side.clientHeight) return;
    var top = cur.offsetTop, bottom = top + cur.offsetHeight;
    if (top < side.scrollTop + 8 || bottom > side.scrollTop + side.clientHeight - 8) {
      side.scrollTop = Math.max(0, top - (side.clientHeight - cur.offsetHeight) / 2);
    }
  }
  function menuOpen() { return !!(side && side.classList.contains("open")); }
  function setMenu(open, returnFocus) {
    if (!side || !menu) return;
    side.classList.toggle("open", open);
    document.body.classList.toggle("menu-open", open);
    menu.setAttribute("aria-expanded", open ? "true" : "false");
    // The open menu covers the page, so the Tab key stays out of what is behind it.
    Array.prototype.forEach.call(document.querySelectorAll(".main, .toc, .foot"), function (el) { el.inert = open; });
    if (open) revealCurrent();
    else if (returnFocus) menu.focus();
  }
  if (menu && side) {
    menu.addEventListener("click", function () { setMenu(!menuOpen()); });
    side.addEventListener("click", function (e) {
      if (e.target.closest("a")) setMenu(false);
    });
    if (wide && wide.addEventListener) {
      wide.addEventListener("change", function () { if (wide.matches) setMenu(false); });
    }
  }
  revealCurrent();

  // ---------------------------------------------------------------- on this page

  var tocLinks = Array.prototype.slice.call(document.querySelectorAll(".toc a[href^='#']"));
  var headings = tocLinks.map(function (link) {
    return document.getElementById(decodeURIComponent(link.getAttribute("href").slice(1)));
  }).filter(Boolean);
  function markToc() {
    if (!headings.length) return;
    var current = headings[0];
    headings.forEach(function (heading) {
      if (heading.getBoundingClientRect().top <= 110) current = heading;
    });
    // The last sections can't scroll to the top. At the end of the page the one that was asked for counts, if it is in view.
    if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2) {
      var asked = headings.filter(function (heading) { return location.hash === "#" + heading.id; })[0];
      var top = asked ? asked.getBoundingClientRect().top : -1;
      if (top >= 0 && top < window.innerHeight) current = asked;
      else if (window.scrollY > 0) current = headings[headings.length - 1];
    }
    tocLinks.forEach(function (link) {
      var on = current && link.getAttribute("href") === "#" + current.id;
      if (on) link.setAttribute("aria-current", "true");
      else link.removeAttribute("aria-current");
    });
  }
  if (headings.length) {
    markToc();
    document.addEventListener("scroll", markToc, { passive: true });
    window.addEventListener("hashchange", markToc);
  }

  // ---------------------------------------------------------------- search box

  var input = document.getElementById("q");
  var box = document.getElementById("results-box");
  var list = document.getElementById("results");
  var empty = document.getElementById("r-empty");
  var status = document.getElementById("search-status");
  if (!input || !box || !list) return;

  var LIMIT = 8, ALL_LIMIT = 60;
  var data = null, loading = false, result = null, shown = [], expanded = false, active = -1;
  var announceTimer = 0;

  function loadIndex() {
    if (data || loading) return;
    loading = true;
    var script = document.createElement("script");
    script.src = indexSrc;
    script.onload = function () {
      data = window.LECTERN_DOCS_SEARCH;
      loading = false;
      if (document.activeElement === input && input.value.trim()) render(input.value, false);
    };
    script.onerror = function () { loading = false; };
    document.head.appendChild(script);
  }

  function announce(text) {
    window.clearTimeout(announceTimer);
    announceTimer = window.setTimeout(function () { if (status) status.textContent = text; }, 300);
  }
  function options() { return list.querySelectorAll('[role="option"]'); }

  function close() {
    box.hidden = true;
    list.innerHTML = "";
    empty.hidden = true;
    input.setAttribute("aria-expanded", "false");
    input.removeAttribute("aria-activedescendant");
    active = -1;
    shown = [];
  }
  function setActive(n) {
    var opts = options();
    if (!opts.length) { active = -1; input.removeAttribute("aria-activedescendant"); return; }
    active = (n + opts.length) % opts.length;
    Array.prototype.forEach.call(opts, function (el, i) {
      if (i === active) el.setAttribute("aria-selected", "true");
      else el.removeAttribute("aria-selected");
    });
    input.setAttribute("aria-activedescendant", opts[active].id);
    opts[active].scrollIntoView({ block: "nearest" });
  }

  function row(hit, i, re) {
    var r = hit.row;
    var href = r.file + (r.anchor ? "#" + r.anchor : "");
    var where = r.head
      ? '<span class="r-page">' + escapeHtml(r.title) + (r.parent && r.parent !== r.title ? " \u203a " + escapeHtml(r.parent) : "") + "</span>" +
        '<b class="r-head">' + mark(r.head, re) + "</b>"
      : '<b class="r-head">' + mark(r.title, re) + "</b>";
    var snip = snippet(r.text, re);
    return '<a role="option" id="r' + i + '" tabindex="-1" href="' + escapeHtml(href) + '">' + where +
      (snip ? '<span class="r-snip">' + snip + "</span>" : "") + "</a>";
  }

  function render(q, keepActive) {
    q = q.trim();
    if (!q) { close(); return; }
    if (!data) { loadIndex(); return; }
    result = search(data, q);
    var total = result.hits.length;
    var re = matcher(result.forms);
    shown = expanded ? result.hits.slice(0, ALL_LIMIT) : top(result.hits, LIMIT, 2);
    var html = shown.map(function (h, i) { return row(h, i, re); }).join("");
    var more = total - shown.length;
    if (more > 0) {
      html += '<a role="option" id="rmore" class="r-more" tabindex="-1" href="#">' +
        "<b>Showing " + shown.length + " of " + total + " matches</b>" +
        '<span class="r-snip">' + (total > ALL_LIMIT && expanded ? "Narrow the search to see the rest." : "Show all") + "</span></a>";
    }
    list.innerHTML = html;
    box.hidden = false;
    if (!total) {
      empty.hidden = false;
      empty.innerHTML = "No matches for \u201c" + escapeHtml(q) + "\u201d. Try fewer or different words, or see " +
        '<a href="troubleshooting.html">Troubleshooting</a>. You can also ' +
        '<a href="https://github.com/Julian-Schwabecher/lectern/issues">report a problem</a>.';
      input.setAttribute("aria-expanded", "false");
      input.removeAttribute("aria-activedescendant");
      active = -1;
      announce("No matches for " + q + ".");
      return;
    }
    empty.hidden = true;
    input.setAttribute("aria-expanded", "true");
    setActive(keepActive && active >= 0 && active < options().length ? active : 0);
    announce(more > 0 && !expanded
      ? "Showing " + shown.length + " of " + total + " matches."
      : total + (total === 1 ? " match." : " matches."));
  }

  function choose(el) {
    if (!el) return;
    if (el.id === "rmore") {
      if (!expanded) { expanded = true; render(input.value, false); }
      return;
    }
    var href = el.getAttribute("href");
    close();
    window.location.href = href;
  }

  input.addEventListener("focus", loadIndex);
  input.addEventListener("input", function () {
    loadIndex();
    expanded = false;
    render(input.value, false);
  });
  input.addEventListener("keydown", function (e) {
    var open = !box.hidden;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      if (!open) {
        if (input.value.trim()) render(input.value, false);
      } else if (options().length) {
        setActive(active + (e.key === "ArrowDown" ? 1 : -1));
      }
      e.preventDefault();
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (!open && input.value.trim() && data) render(input.value, false);
      var opts = options();
      if (opts.length) choose(opts[Math.max(active, 0)]);
    } else if (e.key === "Escape") {
      if (open) {
        close();
        e.preventDefault();
        e.stopPropagation();
      } else if (!menuOpen() && input.value) {
        input.value = "";
        e.preventDefault();
        e.stopPropagation();
      }
    }
  });

  // Results are not tab stops. A click inside them must not take focus from the input.
  box.addEventListener("mousedown", function (e) { e.preventDefault(); });
  box.addEventListener("click", function (e) {
    var el = e.target.closest('[role="option"]');
    if (!el) return;
    if (el.id === "rmore") { e.preventDefault(); choose(el); }
    else close();
  });
  box.addEventListener("keydown", function (e) {
    if (e.key === "Escape") {
      close();
      input.focus();
      e.preventDefault();
      e.stopPropagation();
    }
  });
  function leave(e) {
    var to = e.relatedTarget;
    if (!to || (to !== input && !box.contains(to))) close();
  }
  input.addEventListener("focusout", leave);
  box.addEventListener("focusout", leave);

  document.addEventListener("keydown", function (e) {
    var tag = document.activeElement && document.activeElement.tagName;
    var typing = /^(INPUT|TEXTAREA|SELECT)$/.test(tag || "") || (document.activeElement && document.activeElement.isContentEditable);
    if (e.key === "/" && !typing && !e.ctrlKey && !e.metaKey && !e.altKey) {
      e.preventDefault();
      input.focus();
    } else if (e.key === "Escape" && menuOpen()) {
      setMenu(false, true);
    }
  });
  document.addEventListener("click", function (e) {
    // "Show all" redraws the list, so the row that was clicked is gone from the page by now.
    if (!box.hidden && e.target.isConnected && !box.contains(e.target) && e.target !== input) close();
    if (menuOpen() && !side.contains(e.target) && !menu.contains(e.target)) setMenu(false);
  });
})();
