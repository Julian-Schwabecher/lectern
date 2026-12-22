(function () {
  var side = document.getElementById("side");
  var menu = document.getElementById("menu");
  function setMenu(open) {
    if (!side || !menu) return;
    side.classList.toggle("open", open);
    menu.setAttribute("aria-expanded", open ? "true" : "false");
  }
  if (menu && side) {
    menu.addEventListener("click", function () {
      setMenu(!side.classList.contains("open"));
    });
    side.addEventListener("click", function (e) {
      if (e.target.closest("a")) setMenu(false);
    });
  }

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
    tocLinks.forEach(function (link) {
      var on = current && link.getAttribute("href") === "#" + current.id;
      if (on) link.setAttribute("aria-current", "true");
      else link.removeAttribute("aria-current");
    });
  }
  if (headings.length) {
    markToc();
    document.addEventListener("scroll", markToc, { passive: true });
  }

  var input = document.getElementById("q");
  var box = document.getElementById("results");
  if (!input || !box) return;

  var index = window.LECTERN_DOCS_SEARCH || [];
  var active = -1;

  function close() {
    box.classList.remove("open");
    box.hidden = true;
    box.innerHTML = "";
    active = -1;
  }
  function escapeHtml(text) {
    return String(text).replace(/[&<>"']/g, function (ch) {
      return ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[ch];
    });
  }
  function hitsFor(q) {
    var terms = q.trim().toLowerCase().split(/\s+/).filter(Boolean);
    if (!terms.length) return [];
    function has(text) {
      return terms.every(function (term) { return text.indexOf(term) !== -1; });
    }
    // The page with this title comes first, then the words in a title, in a heading, in the text.
    function rank(item) {
      var title = item.title.toLowerCase();
      return title === terms.join(" ") ? 0 : has(title) ? 1 : has(item.h) ? 2 : 3;
    }
    return index.filter(function (item) { return has(item.q); })
      .sort(function (a, b) { return rank(a) - rank(b); })
      .slice(0, 8);
  }
  function render(q) {
    q = q.trim();
    if (!q) { close(); return; }
    var hits = hitsFor(q);
    if (!hits.length) {
      box.innerHTML = "<p><b>No matches</b><span>Try install, record, models, or JSON.</span></p>";
    } else {
      box.innerHTML = hits.map(function (item, i) {
        return "<a href='" + escapeHtml(item.href) + "' data-i='" + i + "'><b>" +
          escapeHtml(item.title) + "</b><span>" + escapeHtml(item.blurb) + "</span></a>";
      }).join("");
    }
    box.hidden = false;
    box.classList.add("open");
    active = hits.length ? 0 : -1;
    paintActive();
  }
  function paintActive() {
    Array.prototype.forEach.call(box.querySelectorAll("a"), function (link, i) {
      if (i === active) link.setAttribute("aria-selected", "true");
      else link.removeAttribute("aria-selected");
    });
  }
  input.addEventListener("input", function () { render(input.value); });
  input.addEventListener("keydown", function (e) {
    var links = box.querySelectorAll("a");
    if (e.key === "Escape") {
      input.value = "";
      close();
      input.blur();
      setMenu(false);
    } else if (e.key === "ArrowDown" && links.length) {
      e.preventDefault();
      active = (active + 1) % links.length;
      paintActive();
    } else if (e.key === "ArrowUp" && links.length) {
      e.preventDefault();
      active = (active - 1 + links.length) % links.length;
      paintActive();
    } else if (e.key === "Enter" && active >= 0 && links[active]) {
      e.preventDefault();
      window.location.href = links[active].getAttribute("href");
    }
  });
  document.addEventListener("keydown", function (e) {
    if (e.key === "/" && document.activeElement !== input && !/^(INPUT|TEXTAREA)$/.test(document.activeElement.tagName)) {
      e.preventDefault();
      input.focus();
    }
    if (e.key === "Escape") setMenu(false);
  });
  document.addEventListener("click", function (e) {
    if (!box.contains(e.target) && e.target !== input) close();
    if (side && menu && side.classList.contains("open") && !side.contains(e.target) && e.target !== menu) {
      setMenu(false);
    }
  });
})();
