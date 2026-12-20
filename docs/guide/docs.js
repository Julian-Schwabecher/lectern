(function () {
  var side = document.getElementById("side");
  var menu = document.getElementById("menu");
  if (menu && side) {
    menu.addEventListener("click", function () {
      var open = side.classList.toggle("open");
      menu.setAttribute("aria-expanded", open ? "true" : "false");
    });
  }

  var input = document.getElementById("q");
  var box = document.getElementById("results");
  if (!input || !box) return;

  var index = [];
  fetch("search.json").then(function (r) { return r.json(); }).then(function (data) {
    index = data;
  }).catch(function () {});

  function close() { box.classList.remove("open"); box.innerHTML = ""; }
  function render(q) {
    q = q.trim().toLowerCase();
    if (!q) { close(); return; }
    var hits = index.filter(function (item) {
      return item.q.indexOf(q) !== -1;
    }).slice(0, 8);
    if (!hits.length) {
      box.innerHTML = "<a href='#'><b>No matches</b><span>Try install, record, models, or JSON.</span></a>";
    } else {
      box.innerHTML = hits.map(function (item) {
        return "<a href='" + item.href + "'><b>" + item.title + "</b><span>" + item.blurb + "</span></a>";
      }).join("");
    }
    box.classList.add("open");
  }
  input.addEventListener("input", function () { render(input.value); });
  input.addEventListener("keydown", function (e) {
    if (e.key === "Escape") { input.value = ""; close(); input.blur(); }
  });
  document.addEventListener("click", function (e) {
    if (!box.contains(e.target) && e.target !== input) close();
  });
})();
