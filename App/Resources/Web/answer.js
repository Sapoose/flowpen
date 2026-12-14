/* FlowPen answer renderer.
 *
 * Swift API (all idempotent, safe to call often):
 *   setThread(turns)          turns = [{role:"user"|"assistant", text:String}] already finished
 *   render(markdown, opts)    live (streaming) answer; opts = {streaming:Bool, dim:Bool}
 *   setLabels({newBelow})     localized UI strings
 *   setCompact(Bool)          16px body (card mode)
 *   scrollToBottom()
 *   setTheme({light:{...}, dark:{...}})  CSS custom properties from Theme.swift
 * Messages to Swift via webkit.messageHandlers.fp: {type:"height", value}, {type:"link", url},
 * {type:"ready"}.
 */
(function () {
  "use strict";

  function post(msg) {
    try { window.webkit.messageHandlers.fp.postMessage(msg); } catch (e) { /* not in WKWebView */ }
  }

  function escapeHTML(s) {
    return String(s).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }

  // ---------- marked setup: no raw HTML, safe links ----------
  if (window.marked) {
    marked.use({
      gfm: true,
      breaks: false,
      renderer: {
        html: function (token) { return escapeHTML(token && token.text !== undefined ? token.text : token); },
        link: function (token) {
          var href = String(token.href || "");
          var text = this.parser.parseInline(token.tokens || []);
          if (!/^https?:\/\//i.test(href)) return text;
          return '<a href="' + escapeHTML(href) + '">' + text + "</a>";
        },
        image: function (token) { return escapeHTML(token.text || ""); }
      }
    });
  }

  // ---------- Math protection ----------
  var katexCache = new Map();
  function renderTeX(tex, display) {
    var key = (display ? "D:" : "I:") + tex;
    var hit = katexCache.get(key);
    if (hit !== undefined) return hit;
    var html;
    try {
      html = katex.renderToString(tex, {
        displayMode: display, throwOnError: false, strict: "ignore", trust: false,
        output: "html", maxExpand: 500, maxSize: 20
      });
    } catch (e) {
      html = '<span class="math-error">' + escapeHTML(tex) + "</span>";
    }
    if (display) html = '<span class="math-display">' + html + "</span>";
    if (katexCache.size > 800) katexCache.clear();
    katexCache.set(key, html);
    return html;
  }

  var graphCache = new Map(); // key -> element

  /**
   * Converts Markdown with $..$ / $$..$$ math and ```graph blocks into safe HTML.
   * Math and graphs are swapped for alphanumeric placeholders before marked runs and
   * restored afterwards, so marked never sees (and mangles) LaTeX underscores/asterisks.
   * Code fences and inline code are left untouched.
   */
  function toHTML(md, streaming) {
    var stash = [];
    function hold(html) { stash.push(html); return "FPZQ" + (stash.length - 1) + "QZPF"; }

    var src = String(md).replace(/\r\n?/g, "\n");
    // Normalize \[..\] and \(..\) just in case the model ignores the rule.
    src = src.replace(/\\\[([\s\S]+?)\\\]/g, function (_, t) { return "$$" + t + "$$"; })
             .replace(/\\\(([\s\S]+?)\\\)/g, function (_, t) { return "$" + t + "$"; });

    // Split into fenced code segments and prose.
    var parts = [], re = /(^|\n)[ \t]*(```|~~~)([^\n]*)\n([\s\S]*?)(\n[ \t]*\2[ \t]*(?=\n|$)|$)/g, last = 0, m;
    while ((m = re.exec(src)) !== null) {
      var start = m.index + m[1].length;
      parts.push({ prose: true, text: src.slice(last, start) });
      var lang = m[3].trim().toLowerCase(), body = m[4], closed = m[5] !== "";
      if (lang === "graph") parts.push({ prose: false, graph: true, body: body, closed: closed });
      else parts.push({ prose: false, text: src.slice(start, m.index + m[0].length) + (closed ? "" : "\n" + m[2]) });
      last = m.index + m[0].length;
      if (m[0].length === 0) re.lastIndex++;
    }
    parts.push({ prose: true, text: src.slice(last) });

    var out = parts.map(function (p) {
      if (p.graph) {
        if (!p.closed && streaming) return "\n\n" + hold('<div class="fp-graph pending">' + escapeHTML(label("graphPending")) + "</div>") + "\n\n";
        return "\n\n" + hold('<div class="fp-graph-slot" data-key="' + escapeHTML(p.body.trim()) + '"></div>') + "\n\n";
      }
      if (!p.prose) return p.text;
      return protectMath(p.text, hold, streaming);
    }).join("");

    var html = window.marked ? marked.parse(out) : "<p>" + escapeHTML(out) + "</p>";
    // Display placeholders alone in a paragraph -> unwrap.
    html = html.replace(/<p>\s*(FPZQ\d+QZPF)\s*<\/p>/g, "$1");
    html = html.replace(/FPZQ(\d+)QZPF/g, function (_, i) { return stash[+i] || ""; });
    return html;
  }

  function protectMath(text, hold, streaming) {
    // Keep inline code spans out of math detection.
    var codes = [];
    text = text.replace(/(`+)([\s\S]*?[^`])\1(?!`)/g, function (all) { codes.push(all); return "FPCODE" + (codes.length - 1) + "X"; });

    // $$ display $$ (may span lines)
    text = text.replace(/\$\$([\s\S]+?)\$\$/g, function (_, tex) {
      return hold(renderTeX(tex.trim(), true));
    });
    // Unclosed trailing $$ while streaming: hide until it closes.
    if (streaming) text = text.replace(/\$\$[\s\S]*$/, "");

    // $ inline $ : opening not followed by space, closing not preceded by space or followed by a digit.
    text = text.replace(/(^|[^\\$])\$(?!\s)((?:\\.|[^$\\\n])+?)(?<!\s)\$(?!\d)/g, function (_, pre, tex) {
      return pre + hold(renderTeX(tex, false));
    });
    if (streaming) {
      // Hide an inline formula that is still being typed (odd trailing $ on the last line).
      text = text.replace(/(^|[^\\$])\$(?!\s)[^$\n]*$/, "$1");
    }
    text = text.replace(/\\\$/g, "$");

    return text.replace(/FPCODE(\d+)X/g, function (_, i) { return codes[+i]; });
  }

  // ---------- Post-processing ----------
  function numberLists(root) {
    var lists = root.querySelectorAll("ol");
    for (var i = 0; i < lists.length; i++) {
      var n = parseInt(lists[i].getAttribute("start") || "1", 10);
      if (isNaN(n)) n = 1;
      var items = lists[i].children;
      for (var j = 0; j < items.length; j++) {
        if (items[j].tagName === "LI") { items[j].setAttribute("data-n", (n < 10 ? "0" : "") + n); n++; }
      }
    }
  }

  function mountGraphs(root) {
    var slots = root.querySelectorAll(".fp-graph-slot");
    var width = root.clientWidth || document.body.clientWidth || 360;
    for (var i = 0; i < slots.length; i++) {
      var key = slots[i].getAttribute("data-key") || "";
      var el = graphCache.get(key);
      if (!el || el._w !== width) {
        try {
          el = FPPlot.buildGraph(JSON.parse(key), width);
        } catch (e) {
          el = document.createElement("div");
          el.className = "fp-graph invalid";
          el.textContent = label("graphInvalid");
        }
        el._w = width;
        graphCache.set(key, el);
      }
      slots[i].replaceWith(el);
    }
  }

  function addCaret(root) {
    var target = root;
    while (target.lastElementChild && !/^(PRE|DIV|TABLE|SPAN)$/.test(target.lastElementChild.tagName)) {
      target = target.lastElementChild;
    }
    if (target.classList && target.classList.contains("katex")) target = root;
    var c = document.createElement("span");
    c.className = "caret";
    target.appendChild(c);
  }

  function enhance(root) {
    numberLists(root);
    mountGraphs(root);
  }

  // ---------- Labels ----------
  var labels = { newBelow: "New", graphPending: "Drawing graph…", graphInvalid: "This graph could not be drawn." };
  function label(k) { return labels[k] || k; }

  // ---------- Scroll pinning ----------
  var pinned = true;
  function atBottom() {
    var el = document.scrollingElement || document.documentElement;
    return el.scrollHeight - el.scrollTop - window.innerHeight < 40;
  }
  window.addEventListener("scroll", function () {
    pinned = atBottom();
    if (pinned) newBtn().hidden = true;
  }, { passive: true });
  function newBtn() { return document.getElementById("newBelow"); }

  function afterUpdate(streaming) {
    if (pinned) {
      window.scrollTo(0, (document.scrollingElement || document.documentElement).scrollHeight);
    } else if (streaming) {
      newBtn().hidden = false;
    }
    reportHeight();
  }

  var lastHeight = -1;
  function reportHeight() {
    var h = Math.ceil(document.getElementById("root").getBoundingClientRect().height);
    if (h !== lastHeight) { lastHeight = h; post({ type: "height", value: h }); }
  }

  // ---------- Public API ----------
  var historyKey = null;
  window.setThread = function (turns) {
    var key = JSON.stringify(turns || []);
    if (key === historyKey) return;
    historyKey = key;
    var root = document.getElementById("history");
    var html = "";
    (turns || []).forEach(function (t, i) {
      if (t.role === "user") {
        if (i > 0) html += '<div class="divider"></div>';
        if (t.text) html += '<div class="question">' + escapeHTML(t.text) + "</div>";
      } else {
        html += '<div class="turn">' + toHTML(t.text || "", false) + "</div>";
      }
    });
    root.innerHTML = html;
    enhance(root);
    afterUpdate(false);
  };

  var lastLive = null;
  window.render = function (md, opts) {
    opts = opts || {};
    var streaming = !!opts.streaming;
    var key = (streaming ? "1" : "0") + (opts.dim ? "1" : "0") + (opts.question || "") + "\u0000" + md;
    if (key === lastLive) return;
    lastLive = key;
    var live = document.getElementById("live");
    var html = "";
    if (opts.question) html += '<div class="divider"></div><div class="question">' + escapeHTML(opts.question) + "</div>";
    html += '<div class="turn">' + toHTML(md || "", streaming) + "</div>";
    live.innerHTML = html;
    live.classList.toggle("dim", !!opts.dim);
    enhance(live);
    if (streaming) addCaret(live.lastElementChild || live);
    afterUpdate(streaming);
  };

  window.setLabels = function (l) {
    for (var k in l) if (Object.prototype.hasOwnProperty.call(l, k)) labels[k] = l[k];
    document.getElementById("newLabel").textContent = label("newBelow");
  };
  /**
   * Theme tokens from Swift (Theme.swift resolved for light and dark):
   * {light:{"--text-primary":"rgba(...)",...}, dark:{...}}. Rebuilt as a <style> so
   * prefers-color-scheme keeps switching live.
   */
  window.setTheme = function (theme) {
    function block(map) {
      var out = "";
      for (var k in map) {
        if (!Object.prototype.hasOwnProperty.call(map, k)) continue;
        var v = String(map[k]);
        if (/^--[a-z0-9-]+$/.test(k) && /^(#[0-9a-fA-F]{6}|rgba?\([0-9., ]+\))$/.test(v)) out += k + ":" + v + ";";
      }
      return out;
    }
    var css = ":root{" + block((theme && theme.light) || {}) + "}" +
              "@media (prefers-color-scheme: dark){:root{" + block((theme && theme.dark) || {}) + "}}";
    var el = document.getElementById("fp-theme");
    if (!el) { el = document.createElement("style"); el.id = "fp-theme"; document.head.appendChild(el); }
    el.textContent = css;
    rerenderAll();
  };
  window.setCompact = function (on) { document.body.classList.toggle("compact", !!on); reportHeight(); };
  window.scrollToBottom = function () { pinned = true; newBtn().hidden = true; afterUpdate(false); };

  function rerenderAll() {
    graphCache.clear();
    var h = historyKey; historyKey = null;
    if (h !== null) window.setThread(JSON.parse(h));
    var l = lastLive; lastLive = null;
    if (l !== null) {
      // key = flags + question + NUL + md
      var nul = l.indexOf("\u0000");
      window.render(l.slice(nul + 1), { streaming: l[0] === "1", dim: l[1] === "1", question: l.slice(2, nul) });
    }
  }

  document.addEventListener("DOMContentLoaded", function () {
    newBtn().addEventListener("click", function () { window.scrollToBottom(); });
    document.addEventListener("click", function (e) {
      var a = e.target.closest && e.target.closest("a");
      if (a) { e.preventDefault(); post({ type: "link", url: a.getAttribute("href") }); }
    });
    if (window.ResizeObserver) new ResizeObserver(function () { reportHeight(); }).observe(document.getElementById("root"));
    var widthNow = document.body.clientWidth;
    window.addEventListener("resize", function () {
      if (Math.abs(document.body.clientWidth - widthNow) > 4) { widthNow = document.body.clientWidth; rerenderAll(); }
      reportHeight();
    });
    if (window.matchMedia) {
      var mq = window.matchMedia("(prefers-color-scheme: dark)");
      var onChange = function () { rerenderAll(); };
      if (mq.addEventListener) mq.addEventListener("change", onChange); else if (mq.addListener) mq.addListener(onChange);
    }
    post({ type: "ready" });
  });

  // Exposed for tests.
  window.__fpToHTML = toHTML;
})();
