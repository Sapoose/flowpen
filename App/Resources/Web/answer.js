/* FlowPen answer renderer.
 *
 * Swift API (all idempotent, safe to call often):
 *   setThread(turns)          turns = [{role:"user"|"assistant", text:String}] already finished
 *   render(markdown, opts)    live (streaming) answer; opts = {streaming:Bool, dim:Bool}
 *   setLabels({...})          localized UI strings (newBelow, graph, youAsked, hint, note, warning…)
 *   setCompact(Bool)          16px body (card mode)
 *   scrollToBottom()
 *   setTheme({light:{...}, dark:{...}})  CSS custom properties from Theme.swift
 * Messages to Swift via webkit.messageHandlers.fp: {type:"height", value}, {type:"link", url},
 * {type:"quote", text, rect}, {type:"ready"}.
 * User turns may carry `image` (data-URL thumbnail of a handwritten reply) and start with
 * "> quoted text" lines (rendered as a quote above the question). A trailing ```followups block
 * (model-suggested questions) is never shown.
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
  var contentWidth = 0;       // reset on resize / compact change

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
      else if (lang === "check") parts.push({ prose: false, check: true, body: body, closed: closed });
      else parts.push({ prose: false, text: src.slice(start, m.index + m[0].length) + (closed ? "" : "\n" + m[2]) });
      last = m.index + m[0].length;
      if (m[0].length === 0) re.lastIndex++;
    }
    parts.push({ prose: true, text: src.slice(last) });

    var out = parts.map(function (p) {
      if (p.check) {
        if (!p.closed) return streaming ? "\n\n" + hold('<div class="chk pending">' + escapeHTML(label("checking")) + "</div>") + "\n\n" : "";
        var html = renderCheck(p.body);
        return html ? "\n\n" + hold(html) + "\n\n" : "";
      }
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
    if (!slots.length) return;
    // Width of the text column; cached so mounting never forces a synchronous layout.
    if (!contentWidth) contentWidth = document.getElementById("root").clientWidth - 2 * parseFloat(getComputedStyle(document.body).getPropertyValue("--pad-x") || "16");
    var width = contentWidth > 0 ? contentWidth : 360;
    for (var i = 0; i < slots.length; i++) {
      var key = slots[i].getAttribute("data-key") || "";
      var el = graphCache.get(key);
      if (!el || el._w !== width) {
        try {
          el = FPPlot.buildGraph(JSON.parse(key), width,
                                 { compact: document.body.classList.contains("compact"), label: label("graph") });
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
    while (target.lastElementChild &&
           (target.lastElementChild.classList.contains("blk") ||
            !/^(PRE|DIV|TABLE|SPAN)$/.test(target.lastElementChild.tagName))) {
      target = target.lastElementChild;
    }
    if (target.classList && target.classList.contains("katex")) target = root;
    var c = document.createElement("span");
    c.className = "caret";
    target.appendChild(c);
  }

  // ---------- Textbook structure: steps, final answer, callouts, framed tables ----------
  // Labels come from the model's own words ("Final answer", "Cevap", "Hint 1"), so they are
  // always in the answer language. Runs per block (the streaming tail is one small block).
  var STEP_RE = /^(?:step|adım|aşama)\s*(\d{1,2})\s*(?:[:.)\-\u2013\u2014]\s*|$)/i;
  var FINAL_WORDS = "final answer|the answer|correct answer|answer|result|son cevap|nihai cevap|doğru cevap|cevap|sonuç|yanıt";
  var FINAL_RE = new RegExp("^(" + FINAL_WORDS + ")\\s*[:\uFF1A]\\s*", "i");
  var FINAL_HEAD_RE = new RegExp("^(" + FINAL_WORDS + ")\\s*[:\uFF1A]?\\s*$", "i");
  var CALLOUT_RE = /^((?:hint|tip|note|remember|key idea|warning|careful|caution|watch out|common mistake|important|check|ipucu|İpucu|not|hatırla|anahtar fikir|dikkat|uyarı|sık yapılan hata|önemli|kontrol)(?:\s*\d{1,2})?)\s*[:\uFF1A]\s*/i;
  var ALERT_RE = /^\[!(note|tip|hint|important|warning|caution|check)\]\s*/i;

  function calloutKind(word) {
    var w = word.replace(/İ/g, "i").toLowerCase();
    if (/^(hint|tip|key idea|ipucu|anahtar)/.test(w)) return "hint";
    if (/^(warning|careful|caution|watch|common|important|dikkat|uyarı|sık|önemli)/.test(w)) return "warn";
    if (/^(check|kontrol)/.test(w)) return "good";
    return "note";
  }
  function pad2(n) { n = parseInt(n, 10); return (n < 10 ? "0" : "") + n; }

  /** Removes the first `count` characters of text (after leading whitespace) from `node`. */
  function stripText(node, count) {
    var walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT, null);
    var t, lead = true;
    while (count > 0 && (t = walker.nextNode())) {
      var v = t.nodeValue;
      if (lead) { var trimmed = v.replace(/^\s+/, ""); v = trimmed; lead = v.length === 0; }
      var take = Math.min(count, v.length);
      t.nodeValue = v.slice(take);
      count -= take;
    }
    // Drop now-empty leading <strong>/<em>.
    var f = node.firstChild;
    while (f && f.nodeType === 1 && /^(STRONG|EM|B)$/.test(f.tagName) && !f.textContent.trim()) {
      var n = f.nextSibling; node.removeChild(f); f = n;
    }
    if (f && f.nodeType === 3) f.nodeValue = f.nodeValue.replace(/^\s+/, "");
  }
  function startsWithStrong(p) {
    var f = p.firstChild;
    while (f && f.nodeType === 3 && !f.nodeValue.trim()) f = f.nextSibling;
    return !!(f && f.nodeType === 1 && (f.tagName === "STRONG" || f.tagName === "B"));
  }
  function moveChildren(from, to) { while (from.firstChild) to.appendChild(from.firstChild); return to; }
  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined) e.textContent = text;
    return e;
  }

  function decorate(root) {
    var kids = root.children, i, k;
    for (i = 0; i < kids.length; i++) {
      var node = kids[i], tag = node.tagName, text, m;
      if (/^H[1-6]$/.test(tag)) {
        text = node.textContent.trim();
        if (FINAL_HEAD_RE.test(text)) {
          node.className = "final-h";
          root.classList.add("blk-final-h");
        } else if ((m = STEP_RE.exec(text))) {
          stripText(node, m[0].length);
          node.classList.add("step-h");
          node.insertBefore(el("span", "step-n", pad2(m[1])), node.firstChild);
        }
      } else if (tag === "P" && startsWithStrong(node)) {
        text = node.textContent.replace(/^\s+/, "");
        if ((m = FINAL_RE.exec(text))) {
          stripText(node, m[0].length);
          var box = el("div", "final");
          box.appendChild(el("span", "final-k", m[1]));
          box.appendChild(moveChildren(node, el("div", "final-v")));
          root.replaceChild(box, node);
        } else if ((m = STEP_RE.exec(text)) && m[0].length < text.length) {
          stripText(node, m[0].length);
          var step = el("div", "step-p");
          step.appendChild(el("span", "step-n", pad2(m[1])));
          var body = el("div", "step-body");
          body.appendChild(moveChildren(node, el("p")));
          step.appendChild(body);
          root.replaceChild(step, node);
        } else if ((m = CALLOUT_RE.exec(text))) {
          stripText(node, m[0].length);
          var c = el("aside", "callout " + calloutKind(m[1]));
          c.appendChild(el("span", "callout-k", m[1]));
          c.appendChild(moveChildren(node, el("p")));
          root.replaceChild(c, node);
        }
      } else if (tag === "BLOCKQUOTE") {
        var first = node.firstElementChild, kind = "note", word = null;
        if (first && first.tagName === "P") {
          text = first.textContent.replace(/^\s+/, "");
          if ((m = ALERT_RE.exec(text)) && m[1].toLowerCase() === "check") {
            // "CHECK THIS": the model is unsure how it read something. Ask the student.
            stripText(first, m[0].length);
            var ask = el("aside", "callout verify");
            ask.appendChild(el("span", "verify-k", label("checkThis")));
            var vb = moveChildren(node, el("div", "callout-body"));
            ask.appendChild(vb);
            var row = el("div", "verify-actions");
            var yes = el("button", "verify-yes", label("yes")); yes.type = "button";
            var no = el("button", "verify-no", label("noFix")); no.type = "button";
            row.appendChild(yes); row.appendChild(no);
            ask.appendChild(row);
            root.replaceChild(ask, node);
            continue;
          } else if ((m = ALERT_RE.exec(text))) {
            stripText(first, m[0].length);
            kind = calloutKind(m[1] === "caution" ? "warning" : m[1]);
            word = label(kind === "hint" ? "hint" : kind === "warn" ? "warning" : "note");
          } else if (startsWithStrong(first) && (m = CALLOUT_RE.exec(text))) {
            stripText(first, m[0].length);
            kind = calloutKind(m[1]); word = m[1];
          }
        }
        if (word) {
          var aside = el("aside", "callout " + kind);
          aside.appendChild(el("span", "callout-k", word));
          var cb = moveChildren(node, el("div", "callout-body"));
          aside.appendChild(cb);
          root.replaceChild(aside, node);
        }
      } else if (tag === "TABLE") {
        var wrap = el("div", "table-wrap");
        root.replaceChild(wrap, node);
        wrap.appendChild(node);
      }
    }
  }

  function enhance(root) {
    numberLists(root);
    decorate(root);
    mountGraphs(root);
  }

  // ---------- Follow-up suggestions block: never shown ----------
  function stripFollowups(md, streaming) {
    var s = String(md || "");
    var i = s.indexOf("```followups");
    if (i >= 0) {
      var end = s.indexOf("```", i + 12);
      s = end >= 0 ? s.slice(0, i) + s.slice(end + 3) : s.slice(0, i);
    }
    // While streaming, hide a fence that is still being typed ("`", "``", "```fol…").
    if (streaming) s = s.replace(/\n[ \t]*`{1,3}(f[a-z]*)?[ \t]*$/, "\n");
    return s;
  }

  // ---------- User turns ----------
  /** "> quote" lines become a quote block above the question; optional drawing thumbnail. */
  function makeQuestion(text, image, time) {
    var q = el("div", "question");
    q.setAttribute("data-label", label("youAsked") + (time ? " · " + time : ""));
    var lines = String(text || "").split("\n"), quote = [], i = 0;
    while (i < lines.length && /^>\s?/.test(lines[i])) { quote.push(lines[i].replace(/^>\s?/, "")); i++; }
    var rest = lines.slice(i).join("\n").replace(/^\s+/, "");
    if (quote.length) q.appendChild(el("div", "q-quote", quote.join("\n")));
    if (image && /^data:image\/jpeg;base64,[A-Za-z0-9+\/=]+$/.test(image)) {
      var img = el("img", "q-img");
      img.src = image;
      img.alt = "";
      q.appendChild(img);
    }
    if (rest) q.appendChild(el("div", "q-text", rest));
    return q;
  }

  // ---------- Line-by-line check (```check JSON) ----------
  var crop = { url: "", aspect: 1 };
  function renderCheck(body) {
    var data;
    try { data = JSON.parse(body); } catch (e) { return ""; }
    if (!data || !Array.isArray(data.lines) || !data.lines.length) return "";
    var counts = { ok: 0, missing: 0, wrong: 0 };
    var rows = data.lines.slice(0, 30).map(function (l, i) {
      var st = /^(ok|missing|wrong)$/.test(l.status) ? l.status : "missing";
      counts[st]++;
      var mark = st === "ok" ? "✓" : st === "wrong" ? "✕" : "–";
      var snippet = "";
      var b = Array.isArray(l.box) && l.box.length === 4 ? l.box.map(Number) : null;
      if (b && crop.url && b[2] > b[0] && b[3] > b[1] && b.every(function (v) { return v >= 0 && v <= 1; })) {
        // Show the student's own ink for that line: the crop image, zoomed to the box.
        var bw = b[2] - b[0], bh = b[3] - b[1];
        var h = 34, w = Math.min(220, Math.max(60, h * (bw / bh) / crop.aspect));
        h = Math.min(44, w * (bh / bw) * crop.aspect);
        var px = bw < 1 ? (b[0] / (1 - bw)) * 100 : 0, py = bh < 1 ? (b[1] / (1 - bh)) * 100 : 0;
        snippet = '<span class="chk-ink" style="width:' + w.toFixed(0) + "px;height:" + h.toFixed(0) +
          "px;background-image:url(" + crop.url + ");background-size:" + (100 / bw).toFixed(2) + "% " + (100 / bh).toFixed(2) +
          "%;background-position:" + px.toFixed(2) + "% " + py.toFixed(2) + '%"></span>';
      } else if (l.text) {
        snippet = '<span class="chk-tex">' + renderTeX(String(l.text), false) + "</span>";
      }
      return '<div class="chk-row ' + st + '" id="chk-' + (i + 1) + '"><span class="chk-mark">' + mark +
        '</span><span class="chk-line"><span class="chk-n">S' + (i + 1) + "</span>" + snippet +
        '</span><span class="chk-why">' + escapeHTML(String(l.reason || "")) + "</span></div>";
    }).join("");
    var tally = [];
    if (counts.ok) tally.push(counts.ok + " " + label("correct"));
    if (counts.missing) tally.push(counts.missing + " " + label("missing"));
    if (counts.wrong) tally.push(counts.wrong + " " + label("wrong"));
    return '<div class="chk">' +
      (data.summary ? '<h2 class="chk-summary">' + escapeHTML(String(data.summary)) + "</h2>" : "") +
      '<div class="chk-head"><span>' + escapeHTML(label("yourLines")) + "</span><span>" + escapeHTML(tally.join(" · ")) + "</span></div>" +
      rows + "</div>";
  }

  // ---------- Guided steps ("Try first") ----------
  var guidedState = new Map();   // key -> { revealed: n, hints: Set, final: bool }
  var HINT_RE = /^(hint|ipucu|i̇pucu|İpucu)\s*[:\uFF1A]/i;
  function blockText(b) { return (b.textContent || "").replace(/\s+/g, " ").trim(); }

  /** Groups a turn's blocks into steps; hides later steps and the final answer until asked. */
  function applyGuided(container, key, streaming) {
    var state = guidedState.get(key);
    if (!state) { state = { revealed: 0, hints: new Set(), final: false }; guidedState.set(key, state); }
    var blocks = Array.prototype.slice.call(container.children);
    var steps = [], finals = [], cur = null;
    blocks.forEach(function (b) {
      b.classList.remove("g-hidden", "g-locked", "g-current", "g-final");
      var old = b.querySelectorAll(".g-actions, .g-lock, .g-final-box");
      for (var i = 0; i < old.length; i++) old[i].remove();
      var hint = b.querySelectorAll(".g-hint");
      for (var j = 0; j < hint.length; j++) hint[j].classList.remove("g-hint", "g-hint-hidden");
      if (b.querySelector(".final, .final-h") || b.classList.contains("blk-final-h")) { finals.push(b); cur = null; return; }
      if (b.querySelector(".step-h")) { cur = { head: b, body: [] }; steps.push(cur); return; }
      if (cur) cur.body.push(b);
    });
    if (!steps.length) return;
    steps.forEach(function (st, i) {
      // The step's "Hint:" paragraph (in the heading block or the body) stays hidden until asked.
      var hints = [];
      [st.head].concat(st.body).forEach(function (b) {
        var ps = b.querySelectorAll("p, .callout");
        for (var k = 0; k < ps.length; k++) {
          if (HINT_RE.test(blockText(ps[k])) || ps[k].classList.contains("hint")) {
            ps[k].classList.add("g-hint");
            hints.push({ el: ps[k], inHead: b === st.head });
          }
        }
      });
      var shown = state.final || i < state.revealed || state.hints.has(i);
      hints.forEach(function (h) { if (!shown) h.el.classList.add("g-hint-hidden"); });
      if (i < state.revealed || state.final) return;
      if (i === state.revealed) {
        st.head.classList.add("g-current");
        st.body.forEach(function (b) { b.classList.add("g-hidden"); });
        if (!streaming) {
          var acts = el("div", "g-actions");
          // A revealed hint that lives in the (hidden) body is shown under the title.
          if (state.hints.has(i)) {
            hints.forEach(function (h) {
              if (h.inHead) return;
              var c = h.el.cloneNode(true); c.classList.remove("g-hint", "g-hint-hidden"); c.classList.add("g-hint-shown");
              acts.appendChild(c);
            });
          }
          [["write", label("writeIt")], ["hint", label("smallHint")], ["show", label("show")]].forEach(function (a) {
            if (a[0] === "hint" && (state.hints.has(i) || !hints.length)) return;
            var btn = el("button", "g-btn g-act-" + a[0], a[1]); btn.type = "button";
            btn.setAttribute("data-act", a[0]); btn.setAttribute("data-step", String(i));
            btn.setAttribute("data-key", key);
            acts.appendChild(btn);
          });
          st.head.appendChild(acts);
        }
      } else {
        st.head.classList.add("g-locked");
        st.head.appendChild(el("span", "g-lock", label("unlocksAfter").replace("{n}", pad2(i))));
        st.body.forEach(function (b) { b.classList.add("g-hidden"); });
      }
    });
    if (!state.final) {
      finals.forEach(function (b) { b.classList.add("g-hidden"); });
      if (finals.length && !streaming) {
        var box = el("div", "g-final-box");
        box.appendChild(el("span", "g-final-k", label("answerLabel")));
        box.appendChild(el("span", "g-final-v", label("hiddenAnswer")));
        var sb = el("button", "g-btn g-showfinal", label("show")); sb.type = "button";
        sb.setAttribute("data-act", "final"); sb.setAttribute("data-key", key);
        box.appendChild(sb);
        finals[finals.length - 1].appendChild(box);
        finals[finals.length - 1].classList.add("g-final");
        finals[finals.length - 1].classList.remove("g-hidden");
      }
    }
  }

  function guidedAction(btn) {
    var key = btn.getAttribute("data-key"), act = btn.getAttribute("data-act");
    var state = guidedState.get(key);
    if (!state) return;
    var i = parseInt(btn.getAttribute("data-step") || "0", 10);
    if (act === "write") {
      var head = btn.closest(".blk");
      post({ type: "drawStep", text: head ? blockText(head).replace(btn.parentNode.textContent, "").trim() : "" });
      return;
    }
    if (act === "hint") state.hints.add(i);
    if (act === "show") state.revealed = Math.max(state.revealed, i + 1);
    if (act === "final") { state.final = true; }
    rerenderAll();
  }

  // ---------- Note on page ----------
  /** Adds a small "Note on page" button to step and final-answer blocks of finished turns. */
  function addNoteButtons(container) {
    var blocks = Array.prototype.slice.call(container.children);
    blocks.forEach(function (b, i) {
      var old = b.querySelector(".note-btn");
      if (old) old.remove();
      if (b.classList.contains("g-hidden") || b.classList.contains("g-locked") || b.classList.contains("g-current")) return;
      var isStep = !!b.querySelector(".step-h, .step-p"), isFinal = !!b.querySelector(".final");
      if (!isStep && !isFinal) return;
      var btn = el("button", "note-btn", label("noteOnPage")); btn.type = "button";
      btn.setAttribute("data-idx", String(i));
      b.appendChild(btn);
    });
  }

  function noteAction(btn) {
    var b = btn.closest(".blk");
    if (!b) return;
    var src = b._src || "";
    var title;
    var stepN = b.querySelector(".step-n"), stepH = b.querySelector(".step-h, .step-p");
    if (b.querySelector(".final")) title = label("finalAnswerNote");
    else if (stepH) {
      title = (label("stepWord") + " " + (stepN ? stepN.textContent : "")).trim();
      var h = b.querySelector(".step-h");
      if (h) title += " · " + blockText(h).replace(/^\d+\s*/, "").replace(btn.textContent, "").trim();
      // A heading-only block: take the next block's text too.
      var next = b.nextElementSibling;
      if (h && next && next._src && !next.querySelector(".step-h")) src += "\n\n" + next._src;
    }
    post({ type: "note", title: title || label("noteOnPage"), markdown: src });
    btn.textContent = "✓";
  }

  // ---------- First answer → summary card when the conversation continues ----------
  function summarize(turnEl) {
    var card = el("div", "first-card");
    var steps = turnEl.querySelectorAll(".step-h, .step-p");
    var head = el("div", "first-head");
    head.appendChild(el("span", "first-k", label("firstAnswer") + (steps.length ? " · " + steps.length + " " + label("steps") : "")));
    var tog = el("button", "first-toggle", label("open")); tog.type = "button";
    head.appendChild(tog);
    card.appendChild(head);
    var list = el("div", "first-list");
    for (var i = 0; i < Math.min(steps.length, 6); i++) {
      var row = el("div", "first-row");
      var n = steps[i].querySelector(".step-n");
      row.appendChild(el("span", "first-n", n ? n.textContent : pad2(i + 1)));
      var t = steps[i].classList.contains("step-h") ? steps[i].textContent : (steps[i].querySelector(".step-body") || steps[i]).textContent;
      row.appendChild(el("span", "first-t", t.replace(n ? n.textContent : "", "").trim().slice(0, 90)));
      list.appendChild(row);
    }
    var fin = turnEl.querySelector(".final-v");
    if (fin) {
      var fr = el("div", "first-row first-final");
      fr.appendChild(el("span", "first-n", "→"));
      var fv = el("span", "first-t"); fv.innerHTML = fin.innerHTML; fr.appendChild(fv);
      list.appendChild(fr);
    }
    if (!steps.length && !fin) {
      var p = turnEl.querySelector("p");
      list.appendChild(el("div", "first-row", p ? p.textContent.slice(0, 160) : ""));
    }
    card.appendChild(list);
    tog.addEventListener("click", function () {
      var open = turnEl.classList.toggle("expanded");
      tog.textContent = open ? label("close") : label("open");
      reportHeight();
    });
    return card;
  }

  function stamp(t) {
    var parts = ["AI"];
    if (t.model) parts.push(String(t.model).toUpperCase());
    if (t.time) parts.push(t.time);
    return el("div", "ai-stamp", parts.join(" · "));
  }

  // ---------- Labels ----------
  var labels = { newBelow: "New", askAboutThis: "Ask about this", graphPending: "Drawing graph…", graphInvalid: "This graph could not be drawn.",
                 graph: "Graph", youAsked: "You asked", hint: "Hint", note: "Note", warning: "Watch out",
                 checking: "Checking your lines…", yourLines: "Your lines", correct: "correct", missing: "missing", wrong: "wrong",
                 checkThis: "Check this", yes: "Yes", noFix: "No, fix it", writeIt: "I'll write it", smallHint: "Small hint",
                 show: "Show", unlocksAfter: "Unlocks after step {n}", answerLabel: "Answer", hiddenAnswer: "Hidden — finish first",
                 noteOnPage: "Note on page", firstAnswer: "First answer", steps: "steps", open: "Open", close: "Close",
                 you: "You", finalAnswerNote: "Final answer", stepWord: "Step" };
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

  // Height is only needed by the floating card. Throttled: ≤ 4×/s and only for changes > 8 px.
  var lastHeight = -1, heightTimer = null, lastHeightPost = 0;
  function reportHeight() {
    if (heightTimer) return;
    var wait = Math.max(0, 250 - (Date.now() - lastHeightPost));
    heightTimer = setTimeout(function () {
      heightTimer = null;
      var h = Math.ceil(document.getElementById("root").getBoundingClientRect().height);
      if (lastHeight < 0 || Math.abs(h - lastHeight) > 8) {
        lastHeight = h; lastHeightPost = Date.now();
        post({ type: "height", value: h });
      }
    }, wait);
  }

  // ---------- Incremental block rendering ----------
  /**
   * Splits Markdown into top-level blocks at blank lines outside code fences and $$ math.
   * Blocks starting with indentation (list continuations) are merged into the previous block.
   */
  function splitBlocks(md) {
    var lines = String(md).replace(/\r\n?/g, "\n").split("\n");
    var blocks = [], cur = [], fence = null, inMath = false;
    function flush() { if (cur.length) { blocks.push(cur.join("\n")); cur = []; } }
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      var fm = /^[ \t]*(```|~~~)/.exec(line);
      if (fence) { if (fm && fm[1] === fence) fence = null; cur.push(line); continue; }
      if (fm) { fence = fm[1]; cur.push(line); continue; }
      var dollars = (line.match(/\$\$/g) || []).length;
      if (dollars % 2 === 1) inMath = !inMath;
      if (!inMath && line.trim() === "") { flush(); continue; }
      if (cur.length === 0 && blocks.length && /^[ \t]+\S/.test(line)) {
        // Continuation of the previous block (indented list content): reopen it.
        cur = [blocks.pop(), ""];
      }
      cur.push(line);
    }
    flush();
    return blocks;
  }

  var blockCache = new Map(); // "src" -> element, for finished blocks
  function renderBlock(src, streaming) {
    var el = document.createElement("div");
    el.className = "blk";
    el._src = src;
    el.innerHTML = toHTML(src, streaming);
    enhance(el);
    return el;
  }
  function finishedBlock(src) {
    var el = blockCache.get(src);
    if (!el) {
      el = renderBlock(src, false);
      if (blockCache.size > 400) blockCache.clear();
      blockCache.set(src, el);
    }
    return el;
  }

  /** Renders `md` into `container` reusing unchanged finished blocks; only the tail block is rebuilt. */
  function renderInto(container, md, streaming) {
    var blocks = splitBlocks(md || "");
    var nFinished = streaming ? Math.max(0, blocks.length - 1) : blocks.length;
    var kids = container.children;
    var used = new Set();
    for (var i = 0; i < nFinished; i++) {
      var el = finishedBlock(blocks[i]);
      // The same text twice in one answer (or already placed elsewhere): use a fresh render.
      if (used.has(el) || (el.parentNode && el.parentNode !== container)) el = renderBlock(blocks[i], false);
      used.add(el);
      if (kids[i] !== el) {
        if (kids[i]) container.insertBefore(el, kids[i]); else container.appendChild(el);
      }
    }
    var keep = nFinished;
    if (streaming && blocks.length > nFinished) {
      var tail = renderBlock(blocks[blocks.length - 1], true);
      tail.classList.add("tail");
      if (kids[keep]) container.replaceChild(tail, kids[keep]); else container.appendChild(tail);
      keep++;
    }
    while (container.children.length > keep) container.removeChild(container.lastElementChild);
  }

  // ---------- Public API ----------
  var historyKey = null;
  window.setThread = function (turns) {
    var key = JSON.stringify(turns || []);
    if (key === historyKey) return;
    historyKey = key;
    var root = document.getElementById("history");
    root.textContent = "";
    var list = turns || [];
    var assistantSeen = 0;
    list.forEach(function (t, i) {
      if (t.role === "user") {
        // Never print the question twice: a trailing question that the live turn shows is skipped.
        var liveQ = lastLiveParams && liveHasQuestion ? lastLiveParams.question : null;
        if (i === list.length - 1 && liveQ && liveQ === t.text) return;
        if (t.text || t.image) root.appendChild(makeQuestion(t.text, t.image, t.time));
      } else {
        var turn = document.createElement("div");
        turn.className = "turn";
        if (t.model || t.time) turn.appendChild(stamp(t));
        var body = el("div", "turn-body");
        splitBlocks(stripFollowups(t.text, false)).forEach(function (b) { body.appendChild(renderBlock(b, false)); });
        if (t.guided) applyGuided(body, t.key || ("h" + i), false);
        addNoteButtons(body);
        turn.appendChild(body);
        // The first answer folds into a summary card once the conversation continues.
        if (assistantSeen === 0 && (i < list.length - 1 || liveHasQuestion)) {
          turn.classList.add("collapsible");
          turn.insertBefore(summarize(body), body);
        }
        assistantSeen++;
        root.appendChild(turn);
      }
    });
    afterUpdate(false);
  };

  // Live updates are coalesced to one DOM update per animation frame.
  var lastLive = null, pendingLive = null, rafPending = false, liveQuestion = null, lastLiveImage = "";
  window.render = function (md, opts) {
    opts = opts || {};
    pendingLive = { md: md || "", streaming: !!opts.streaming, dim: !!opts.dim, question: opts.question || "",
                    image: opts.questionImage || "", guided: !!opts.guided, key: opts.key || "live",
                    model: opts.model || "", time: opts.time || "" };
    // Final states (done / cleared / failed) render right away: a deferred frame could leave the
    // finished answer showing twice (history + live) when the web view isn't painting.
    if (!pendingLive.streaming) { flushLive(); return; }
    if (rafPending) return;
    rafPending = true;
    (window.requestAnimationFrame || function (f) { return setTimeout(f, 16); })(flushLive);
  };

  function flushLive() {
    rafPending = false;
    var p = pendingLive;
    if (!p) return;
    pendingLive = null;
    renderLiveNow(p);
  }

  var lastLiveParams = null, liveHasQuestion = false;
  function renderLiveNow(p) {
    p.md = stripFollowups(p.md, p.streaming);
    var key = (p.streaming ? "1" : "0") + (p.dim ? "1" : "0") + (p.guided ? "g" : "") + p.key + "\u0001" + p.question + "\u0000" + p.md;
    if (key === lastLive) return;
    lastLive = key;
    lastLiveParams = p;
    var hadQuestion = liveHasQuestion;
    liveHasQuestion = !!(p.question || p.image) && !!(p.md || p.streaming);
    if (hadQuestion !== liveHasQuestion && historyKey !== null) {
      // A follow-up started/ended: refold the first answer.
      var hk = historyKey; historyKey = null; window.setThread(JSON.parse(hk));
    }
    var live = document.getElementById("live");
    lastLiveImage = p.image || "";
    var qKey = p.question + "\u0000" + (p.image || "");
    if (liveQuestion !== qKey) {
      liveQuestion = qKey;
      live.textContent = "";
      if (p.question || p.image) live.appendChild(makeQuestion(p.question, p.image, p.time));
      var turn = document.createElement("div");
      turn.className = "turn";
      live.appendChild(turn);
    }
    var turnEl = live.lastElementChild;
    var stampEl = turnEl.querySelector(".ai-stamp");
    if (p.model && !stampEl) turnEl.insertBefore(stamp(p), turnEl.firstChild);
    var body = turnEl.querySelector(".turn-body");
    if (!body) { body = el("div", "turn-body"); turnEl.appendChild(body); }
    var old = body.querySelector(".caret");
    if (old) old.remove();
    renderInto(body, p.md, p.streaming);
    if (p.guided) applyGuided(body, p.key, p.streaming);
    if (!p.streaming && !p.dim) addNoteButtons(body);
    live.classList.toggle("dim", p.dim);
    if (p.streaming) addCaret(body.lastElementChild || body);
    afterUpdate(p.streaming);
  }

  window.setLabels = function (l) {
    for (var k in l) if (Object.prototype.hasOwnProperty.call(l, k)) labels[k] = l[k];
    document.getElementById("newLabel").textContent = label("newBelow");
    if (l.lang && /^[a-z]{2}$/.test(l.lang)) document.documentElement.lang = l.lang;
    rerenderAll();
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
  window.setCompact = function (on) {
    var was = document.body.classList.contains("compact");
    document.body.classList.toggle("compact", !!on);
    if (was !== !!on) rerenderAll();
  };
  /** Crop image of the selection (data URL) and its height/width ratio, for check-line ink snippets. */
  window.setCrop = function (url, aspect) {
    if (!/^data:image\/jpeg;base64,[A-Za-z0-9+\/=]+$/.test(url || "")) return;
    if (crop.url === url) return;
    crop.url = url; crop.aspect = aspect > 0 ? aspect : 1;
    rerenderAll();
  };
  /** Scroll to a checked line and flash it (page pin tapped). */
  window.fpFocusCheckLine = function (n) {
    var rows = document.querySelectorAll('[id="chk-' + parseInt(n, 10) + '"]');
    var row = rows[rows.length - 1];
    if (!row) return;
    pinned = false;
    row.scrollIntoView({ block: "center", behavior: "smooth" });
    row.classList.remove("flash"); void row.offsetWidth; row.classList.add("flash");
  };
  /** Report the content height now (card sizing after the web view is reused or resized). */
  window.forceHeight = function () {
    lastHeight = -1;
    clearTimeout(heightTimer); heightTimer = null; lastHeightPost = 0;
    reportHeight();
  };
  window.scrollToBottom = function () { pinned = true; newBtn().hidden = true; afterUpdate(false); };

  function rerenderAll() {
    contentWidth = 0;
    graphCache.clear();
    blockCache.clear();
    var h = historyKey; historyKey = null;
    if (h !== null) window.setThread(JSON.parse(h));
    var lp = lastLiveParams; lastLive = null; liveQuestion = null;
    if (lp) renderLiveNow(lp);
  }

  // ---------- Quote & ask: pill over a text selection ----------
  var quotePill = null, quoteText = "", selTimer = null;
  function hideQuotePill() { if (quotePill) quotePill.hidden = true; quoteText = ""; }
  function updateQuotePill() {
    var sel = window.getSelection && window.getSelection();
    var text = sel && !sel.isCollapsed ? String(sel).replace(/\s+/g, " ").trim() : "";
    var root = document.getElementById("root");
    if (!text || text.length < 2 || !sel.rangeCount || !root.contains(sel.getRangeAt(0).commonAncestorContainer)) {
      hideQuotePill(); return;
    }
    var r = sel.getRangeAt(0).getBoundingClientRect();
    if (!r || (!r.width && !r.height)) { hideQuotePill(); return; }
    quoteText = text;
    if (!quotePill) {
      quotePill = el("button", "quote-pill");
      quotePill.type = "button";
      quotePill.addEventListener("pointerdown", function (e) { e.preventDefault(); });
      quotePill.addEventListener("click", function (e) {
        e.preventDefault();
        if (!quoteText) return;
        var rr = window.getSelection().rangeCount ? window.getSelection().getRangeAt(0).getBoundingClientRect() : null;
        post({ type: "quote", text: quoteText,
               rect: rr ? { x: rr.left, y: rr.top, w: rr.width, h: rr.height } : null });
        window.getSelection().removeAllRanges();
        hideQuotePill();
      });
      document.body.appendChild(quotePill);
    }
    quotePill.textContent = label("askAboutThis");
    quotePill.hidden = false;
    // Below the selection (the iOS edit menu usually sits above it); flip above near the bottom.
    var pw = quotePill.offsetWidth || 120, ph = quotePill.offsetHeight || 32;
    var x = Math.min(Math.max(8, r.left + r.width / 2 - pw / 2), window.innerWidth - pw - 8);
    var y = r.bottom + 10;
    if (y + ph > window.innerHeight - 8) y = Math.max(8, r.top - ph - 10);
    quotePill.style.left = x + "px";
    quotePill.style.top = y + "px";
  }
  document.addEventListener("selectionchange", function () {
    clearTimeout(selTimer);
    selTimer = setTimeout(updateQuotePill, 220);
  });
  window.addEventListener("scroll", function () { if (quotePill && !quotePill.hidden) updateQuotePill(); }, { passive: true });

  document.addEventListener("DOMContentLoaded", function () {
    newBtn().addEventListener("click", function () { window.scrollToBottom(); });
    document.addEventListener("click", function (e) {
      var t = e.target.closest ? e.target : null;
      if (t) {
        var g = t.closest(".g-btn");
        if (g) { e.preventDefault(); guidedAction(g); return; }
        var nb = t.closest(".note-btn");
        if (nb) { e.preventDefault(); noteAction(nb); return; }
        var vy = t.closest(".verify-yes");
        if (vy) { var box = vy.closest(".verify"); box.classList.add("confirmed"); vy.parentNode.remove(); return; }
        var vn = t.closest(".verify-no");
        if (vn) {
          var bx = vn.closest(".verify");
          var body = bx.querySelector(".callout-body");
          post({ type: "quote", text: body ? body.textContent.trim() : "" });
          return;
        }
      }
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
    // Warm the heading face so the first answer title doesn't swap fonts mid-stream.
    if (document.fonts && document.fonts.load) document.fonts.load('600 18px "FPFraunces"').catch(function () {});
    post({ type: "ready" });
  });

  // Exposed for tests / benchmarks.
  window.__fpToHTML = toHTML;
  window.__fpRenderNow = function (md, opts) {
    opts = opts || {};
    renderLiveNow({ md: md || "", streaming: !!opts.streaming, dim: !!opts.dim, question: opts.question || "",
                    image: opts.questionImage || "" });
  };
  window.__fpStripFollowups = stripFollowups;
  window.__fpSplitBlocks = function (md) { return splitBlocks(md); };
})();
