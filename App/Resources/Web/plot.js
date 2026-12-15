/* FlowPen mini plotter: safe expression parser (no eval) + canvas function plot. */
(function (global) {
  "use strict";

  // ---------- Expression parser ----------
  var FUNCS = {
    sin: Math.sin, cos: Math.cos, tan: Math.tan,
    asin: Math.asin, acos: Math.acos, atan: Math.atan,
    arcsin: Math.asin, arccos: Math.acos, arctan: Math.atan,
    sinh: Math.sinh, cosh: Math.cosh, tanh: Math.tanh,
    sqrt: Math.sqrt, abs: Math.abs, exp: Math.exp,
    ln: Math.log, log: function (v) { return Math.log10(v); },
    cot: function (v) { return 1 / Math.tan(v); },
    sec: function (v) { return 1 / Math.cos(v); },
    csc: function (v) { return 1 / Math.sin(v); },
    floor: Math.floor, ceil: Math.ceil, round: Math.round,
    sign: Math.sign
  };
  var CONSTS = { pi: Math.PI, e: Math.E };
  var FUNC_NAMES = Object.keys(FUNCS).sort(function (a, b) { return b.length - a.length; });

  function tokenize(src) {
    var s = String(src)
      .replace(/\*\*/g, "^")
      .replace(/[·×]/g, "*")
      .replace(/÷/g, "/")
      .replace(/[−–]/g, "-")
      .replace(/π/g, "pi")
      .replace(/√/g, "sqrt")
      .replace(/\\cdot|\\times/g, "*")
      .replace(/\\(sin|cos|tan|ln|log|exp|sqrt|pi)/g, "$1")
      .replace(/[{]/g, "(").replace(/[}]/g, ")")
      .toLowerCase();
    // Drop "y =", "f(x) =" prefixes.
    s = s.replace(/^\s*[a-z]\s*(\(\s*x\s*\))?\s*=/, "");
    var out = [], i = 0;
    while (i < s.length) {
      var c = s[i];
      if (c === " " || c === "\t") { i++; continue; }
      if (/[0-9.]/.test(c)) {
        var m = /^(\d+\.?\d*|\.\d+)(e[+-]?\d+)?/.exec(s.slice(i));
        if (!m) throw new Error("bad number");
        out.push({ t: "num", v: parseFloat(m[0]) }); i += m[0].length; continue;
      }
      if (/[a-z]/.test(c)) {
        var rest = s.slice(i), matched = null;
        for (var k = 0; k < FUNC_NAMES.length; k++) {
          if (rest.indexOf(FUNC_NAMES[k]) === 0) { matched = FUNC_NAMES[k]; break; }
        }
        if (matched) { out.push({ t: "fn", v: matched }); i += matched.length; continue; }
        if (rest.indexOf("pi") === 0) { out.push({ t: "num", v: Math.PI }); i += 2; continue; }
        if (c === "x") { out.push({ t: "x" }); i++; continue; }
        if (c === "e") { out.push({ t: "num", v: Math.E }); i++; continue; }
        throw new Error("unknown symbol " + c);
      }
      if ("+-*/^()".indexOf(c) >= 0) { out.push({ t: c }); i++; continue; }
      if (c === "[") { out.push({ t: "(" }); i++; continue; }
      if (c === "]") { out.push({ t: ")" }); i++; continue; }
      if (c === "|") { out.push({ t: "|" }); i++; continue; }
      throw new Error("unexpected " + c);
    }
    // Insert implicit multiplication: 2x, 2(x), (x)(x), x sin(x), 3pi, )x
    var res = [];
    for (var j = 0; j < out.length; j++) {
      var a = res[res.length - 1], b = out[j];
      if (a && endsOperand(a) && startsOperand(b)) res.push({ t: "*" });
      res.push(b);
    }
    return res;
  }
  function endsOperand(tok) { return tok.t === "num" || tok.t === "x" || tok.t === ")"; }
  function startsOperand(tok) { return tok.t === "num" || tok.t === "x" || tok.t === "(" || tok.t === "fn"; }

  // Grammar: expr := term (('+'|'-') term)* ; term := unary (('*'|'/') unary)* ;
  // unary := ('-'|'+') unary | power ; power := atom ('^' unary)? ; atom := num | x | fn atom | '(' expr ')' | '|' expr '|'
  function parse(src) {
    var toks = tokenize(src), p = 0, depth = 0;
    function peek() { return toks[p]; }
    function eat(t) { if (!toks[p] || toks[p].t !== t) throw new Error("expected " + t); return toks[p++]; }
    function expr() {
      if (++depth > 200) throw new Error("too deep");
      var n = term();
      while (peek() && (peek().t === "+" || peek().t === "-")) { var op = toks[p++].t; n = { op: op, a: n, b: term() }; }
      depth--; return n;
    }
    function term() {
      var n = unary();
      while (peek() && (peek().t === "*" || peek().t === "/")) { var op = toks[p++].t; n = { op: op, a: n, b: unary() }; }
      return n;
    }
    function unary() {
      if (peek() && peek().t === "-") { p++; return { op: "neg", a: unary() }; }
      if (peek() && peek().t === "+") { p++; return unary(); }
      return power();
    }
    function power() {
      var base = atom();
      if (peek() && peek().t === "^") { p++; return { op: "^", a: base, b: unary() }; }
      return base;
    }
    function atom() {
      var tk = peek();
      if (!tk) throw new Error("unexpected end");
      if (tk.t === "num") { p++; return { num: tk.v }; }
      if (tk.t === "x") { p++; return { x: true }; }
      if (tk.t === "fn") {
        p++;
        var arg;
        if (peek() && peek().t === "(") { p++; arg = expr(); eat(")"); }
        else arg = power(); // sin x, sin 2x handled as sin(2)*x like most calculators? keep simple: sin x
        // Allow sin^2(x) style: fn '^' n '(' ... ')'
        return { fn: tk.v, a: arg };
      }
      if (tk.t === "(") { p++; var n = expr(); eat(")"); return n; }
      if (tk.t === "|") { p++; var m = expr(); eat("|"); return { fn: "abs", a: m }; }
      throw new Error("unexpected " + tk.t);
    }
    var tree = expr();
    if (p !== toks.length) throw new Error("trailing input");
    return tree;
  }

  function evaluate(n, x) {
    if (n.num !== undefined) return n.num;
    if (n.x) return x;
    if (n.fn) return FUNCS[n.fn](evaluate(n.a, x));
    switch (n.op) {
      case "+": return evaluate(n.a, x) + evaluate(n.b, x);
      case "-": return evaluate(n.a, x) - evaluate(n.b, x);
      case "*": return evaluate(n.a, x) * evaluate(n.b, x);
      case "/": return evaluate(n.a, x) / evaluate(n.b, x);
      case "^": return Math.pow(evaluate(n.a, x), evaluate(n.b, x));
      case "neg": return -evaluate(n.a, x);
    }
    return NaN;
  }

  function compile(src) {
    var tree = parse(src);
    return function (x) { var v = evaluate(tree, x); return isFinite(v) ? v : NaN; };
  }

  // ---------- Plot ----------
  function cssVar(name) {
    return getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  }
  function niceStep(span, target) {
    var raw = span / Math.max(1, target);
    var mag = Math.pow(10, Math.floor(Math.log10(raw)));
    var f = raw / mag;
    return (f < 1.5 ? 1 : f < 3 ? 2 : f < 7 ? 5 : 10) * mag;
  }
  function fmt(v, step) {
    if (Math.abs(v) < step / 1e6) return "0";
    var d = Math.max(0, -Math.floor(Math.log10(step)));
    return v.toFixed(Math.min(d, 4)).replace(/\.0+$/, "");
  }
  function range(arr, fallback) {
    if (Array.isArray(arr) && arr.length === 2 && isFinite(+arr[0]) && isFinite(+arr[1]) && +arr[1] > +arr[0]) {
      return [+arr[0], +arr[1]];
    }
    return fallback;
  }

  /** Builds a graph card element from the JSON spec. Throws on invalid specs. */
  function buildGraph(spec, width, opts) {
    if (!spec || !Array.isArray(spec.functions)) throw new Error("no functions");
    var fns = spec.functions.slice(0, 6).map(function (f) {
      var expr = typeof f === "string" ? f : f.expr;
      return { expr: expr, label: (f && f.label) || expr, fn: compile(expr) };
    });
    var xr = range(spec.x, [-10, 10]);
    var N = 600;
    var samples = fns.map(function (f) {
      var pts = [];
      for (var i = 0; i <= N; i++) { var x = xr[0] + (xr[1] - xr[0]) * i / N; pts.push([x, f.fn(x)]); }
      return pts;
    });
    var yr = range(spec.y, null);
    if (!yr) {
      var ys = [];
      samples.forEach(function (s) { s.forEach(function (p) { if (!isNaN(p[1])) ys.push(p[1]); }); });
      (spec.points || []).forEach(function (pt) { if (isFinite(+pt.y)) ys.push(+pt.y); });
      ys.sort(function (a, b) { return a - b; });
      if (ys.length) {
        var lo = ys[Math.floor(ys.length * 0.03)], hi = ys[Math.ceil(ys.length * 0.97) - 1];
        if (hi - lo < 1e-9) { lo -= 1; hi += 1; }
        var pad = (hi - lo) * 0.12; yr = [lo - pad, hi + pad];
      } else yr = [-10, 10];
    }

    opts = opts || {};
    var card = document.createElement("div");
    card.className = "fp-graph";
    // Header strip: eyebrow "GRAPH" + the plotted functions as a legend.
    var head = document.createElement("div");
    head.className = "fp-graph-head";
    var eyebrow = document.createElement("span");
    eyebrow.className = "eyebrow";
    eyebrow.textContent = opts.label || "Graph";
    head.appendChild(eyebrow);
    var legend = document.createElement("span");
    legend.className = "legend";
    head.appendChild(legend);
    card.appendChild(head);
    var canvas = document.createElement("canvas");
    card.appendChild(canvas);
    var dpr = global.devicePixelRatio || 2;
    // Card has 1px borders and 8px canvas padding on each side.
    var W = Math.max(200, width - 18), H = opts.compact ? 176 : 220;
    canvas.width = Math.round(W * dpr); canvas.height = Math.round(H * dpr);
    canvas.style.height = H + "px";
    var ctx = canvas.getContext("2d");
    ctx.scale(dpr, dpr);

    var colors = [cssVar("--accent"), cssVar("--series-2"), cssVar("--series-3"), cssVar("--series-4")];
    var textC = cssVar("--text-tertiary"), gridC = cssVar("--rule-soft") || cssVar("--stroke"),
        primary = cssVar("--text-secondary"), dotFill = cssVar("--surface");
    var mono = "ui-monospace, 'SF Mono', Menlo, monospace";
    var L = 34, R = 10, T = 10, B = 22; // plot margins for labels
    var pw = W - L - R, ph = H - T - B;
    function sx(x) { return L + (x - xr[0]) / (xr[1] - xr[0]) * pw; }
    function sy(y) { return T + (1 - (y - yr[0]) / (yr[1] - yr[0])) * ph; }

    // Grid + ticks (1px soft rules, mono 10 labels)
    ctx.font = "10px " + mono;
    ctx.lineWidth = 1;
    var xs = niceStep(xr[1] - xr[0], Math.max(4, Math.round(pw / 70)));
    var ysS = niceStep(yr[1] - yr[0], Math.max(3, Math.round(ph / 45)));
    ctx.strokeStyle = gridC; ctx.fillStyle = textC;
    ctx.textAlign = "center"; ctx.textBaseline = "top";
    for (var gx = Math.ceil(xr[0] / xs) * xs; gx <= xr[1] + 1e-9; gx += xs) {
      var px = Math.round(sx(gx)) + 0.5;
      ctx.beginPath(); ctx.moveTo(px, T); ctx.lineTo(px, T + ph); ctx.stroke();
      ctx.fillText(fmt(gx, xs), px, T + ph + 6);
    }
    ctx.textAlign = "right"; ctx.textBaseline = "middle";
    for (var gy = Math.ceil(yr[0] / ysS) * ysS; gy <= yr[1] + 1e-9; gy += ysS) {
      var py = Math.round(sy(gy)) + 0.5;
      ctx.beginPath(); ctx.moveTo(L, py); ctx.lineTo(L + pw, py); ctx.stroke();
      ctx.fillText(fmt(gy, ysS), L - 6, py);
    }
    // Axes (1px, tertiary)
    ctx.strokeStyle = textC; ctx.lineWidth = 1;
    var axisY = (yr[0] <= 0 && yr[1] >= 0) ? Math.round(sy(0)) + 0.5 : T + ph + 0.5;
    if (xr[0] <= 0 && xr[1] >= 0) { var ax = Math.round(sx(0)) + 0.5; ctx.beginPath(); ctx.moveTo(ax, T); ctx.lineTo(ax, T + ph); ctx.stroke(); }
    if (yr[0] <= 0 && yr[1] >= 0) { ctx.beginPath(); ctx.moveTo(L, axisY); ctx.lineTo(L + pw, axisY); ctx.stroke(); }

    // Curves (clipped, break at gaps / asymptotes)
    ctx.save();
    ctx.beginPath(); ctx.rect(L, T, pw, ph); ctx.clip();
    ctx.lineWidth = 2.5; ctx.lineJoin = "round"; ctx.lineCap = "round";
    var spanY = yr[1] - yr[0];
    samples.forEach(function (pts, k) {
      ctx.strokeStyle = colors[k % colors.length];
      ctx.beginPath();
      var pen = false, prev = null;
      pts.forEach(function (p) {
        var y = p[1];
        if (isNaN(y) || (prev !== null && Math.abs(y - prev) > spanY * 1.5)) { pen = false; prev = isNaN(y) ? null : y; if (isNaN(y)) return; }
        var cy = Math.max(T - ph, Math.min(T + 2 * ph, sy(y)));
        if (!pen) { ctx.moveTo(sx(p[0]), cy); pen = true; } else ctx.lineTo(sx(p[0]), cy);
        prev = y;
      });
      ctx.stroke();
    });
    ctx.restore();

    // Screen-space curve samples, used to keep point labels off the curves.
    var curvePts = [];
    samples.forEach(function (pts) {
      pts.forEach(function (p) { if (!isNaN(p[1])) curvePts.push([sx(p[0]), sy(p[1])]); });
    });
    var placed = [];
    function labelScore(r) {
      var score = 0, pad = 3;
      if (r.x < L || r.x + r.w > L + pw || r.y < T || r.y + r.h > T + ph) score += 1000;
      for (var i = 0; i < curvePts.length; i++) {
        var c = curvePts[i];
        if (c[0] >= r.x - pad && c[0] <= r.x + r.w + pad && c[1] >= r.y - pad && c[1] <= r.y + r.h + pad) score += 10;
      }
      placed.forEach(function (q) {
        if (r.x < q.x + q.w && r.x + r.w > q.x && r.y < q.y + q.h && r.y + r.h > q.y) score += 200;
      });
      return score;
    }

    // Key points: dashed drop line to the x-axis, 9pt ring (surface fill, 2pt AI line), mono label.
    (spec.points || []).slice(0, 12).forEach(function (pt) {
      var x = +pt.x, y = +pt.y;
      if (!isFinite(x) || !isFinite(y)) return;
      var px = sx(x), py = sy(y);
      if (px < L - 1 || px > L + pw + 1 || py < T - 1 || py > T + ph + 1) return;
      if (Math.abs(py - axisY) > 6) {
        ctx.save();
        ctx.setLineDash([3, 3]); ctx.lineWidth = 1; ctx.strokeStyle = colors[0]; ctx.globalAlpha = 0.6;
        ctx.beginPath(); ctx.moveTo(Math.round(px) + 0.5, py); ctx.lineTo(Math.round(px) + 0.5, axisY); ctx.stroke();
        ctx.restore();
      }
      ctx.beginPath(); ctx.arc(px, py, 4.5, 0, Math.PI * 2);
      ctx.fillStyle = dotFill; ctx.fill();
      ctx.lineWidth = 2; ctx.strokeStyle = colors[0]; ctx.stroke();
      var label = (pt.label ? String(pt.label).slice(0, 18) + " " : "") + "(" + fmtPt(x) + ", " + fmtPt(y) + ")";
      label = label.toLocaleUpperCase();
      ctx.font = "500 10px " + mono;
      ctx.fillStyle = primary; ctx.textBaseline = "top"; ctx.textAlign = "left";
      var tw = ctx.measureText(label).width, th = 12;
      // Try 8 spots around the point; keep the one that covers the fewest curve samples.
      var cands = [
        [8, -th - 6], [-8 - tw, -th - 6], [8, 6], [-8 - tw, 6],
        [10, -th / 2], [-10 - tw, -th / 2], [-tw / 2, -th - 10], [-tw / 2, 10]
      ];
      var best = null;
      cands.forEach(function (c) {
        var r = { x: px + c[0], y: py + c[1], w: tw, h: th };
        var sc = labelScore(r);
        if (!best || sc < best.s) best = { r: r, s: sc };
      });
      placed.push(best.r);
      var lx = best.r.x, ly = best.r.y;
      // Halo in the block colour keeps the label legible where it crosses a curve or grid line.
      ctx.lineWidth = 3; ctx.lineJoin = "round"; ctx.strokeStyle = cssVar("--surface-sunken");
      ctx.strokeText(label, lx, ly);
      ctx.fillText(label, lx, ly);
    });

    fns.forEach(function (f, k) {
      var s = document.createElement("span");
      s.style.setProperty("--c", colors[k % colors.length]);
      s.textContent = String(f.label).slice(0, 40);
      legend.appendChild(s);
    });
    return card;
  }

  function fmtPt(v) {
    var r = Math.round(v * 100) / 100;
    return String(r).replace("-", "\u2212");
  }

  global.FPPlot = { compile: compile, buildGraph: buildGraph };
})(window);
