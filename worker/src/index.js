// FlowPen API proxy: keeps the Anthropic key server-side, picks the model,
// adds the system prompt, enforces a per-device daily quota and streams the
// Anthropic SSE response straight back to the app (no re-parsing, low CPU).

const MODELS = {
  haiku: "claude-haiku-5-5",
  sonnet: "claude-sonnet-5-5",
  opus: "claude-opus-5-5",
};

// Which model each quick action uses in "auto" mode, and at what effort.
const ROUTES = {
  translate: { tier: "haiku", effort: "low" },
  summarize: { tier: "haiku", effort: "low" },
  solve: { tier: "sonnet", effort: "medium" },
  check: { tier: "sonnet", effort: "medium" },
  hint: { tier: "sonnet", effort: "low" },
  simple: { tier: "sonnet", effort: "low" },
  method: { tier: "sonnet", effort: "low" },
  similar: { tier: "sonnet", effort: "low" },
  custom: { tier: "sonnet", effort: "low" },
  followup: { tier: "sonnet", effort: "low" },
};

const MODE_INSTRUCTIONS = {
  solve: "Solve the selected problem step by step. Number the steps, keep each step short, and finish with a clearly marked final answer. If it is multiple choice, name the correct option and check it against the choices.",
  hint: "Do NOT give the full solution or the final answer. Give one or two short hints that point the student to the key idea or first step, so they can continue on their own.",
  check: "The selection contains the student's own (often handwritten) work on the problem. Check it carefully. Say whether it is correct. If not, point to the exact first step that goes wrong, explain why, and show the corrected step. Be encouraging and brief.",
  simple: "The student did not understand this. Explain it very simply, as to a smart 15-year-old, with an everyday analogy if it helps. Avoid jargon; define any term you must use.",
  method: "Explain or solve this using a DIFFERENT method than the most common one (for example graphical vs algebraic, or a shortcut used in exams). Say briefly which method you are using and why it helps.",
  similar: "Write ONE new practice problem of the same type and difficulty. Give the problem first, then the answer and a short solution under a heading so the student can try before reading it.",
  translate: "Translate the selected text into the answer language. If the selection is a single word or short term, give its meaning in context, part of speech, and one example sentence.",
  summarize: "Summarize the selected text in a few short bullet points that capture the key ideas a student needs to remember.",
  custom: "Answer the student's question about the selection.",
  followup: "Answer the student's follow-up question in the context of the conversation so far.",
};

function systemPrompt(lang, mode, pageInfo, followups) {
  const language = lang === "tr" ? "Turkish" : lang === "en" ? "English" : "the language the student writes in (default to the language of the document)";
  return [
    "You are FlowPen, a patient, precise study tutor inside an iPad PDF app.",
    "The student circled part of a page in their study material and tapped a quick action. You receive (1) a crop of exactly what they circled and (2) the whole page with that region outlined, so you can use surrounding context (question numbers, given values, figures, answer choices) when the crop alone is incomplete. Extracted page text may also be included; trust the images when they disagree.",
    pageInfo ? `Document context: ${pageInfo}` : "",
    `Answer in ${language}.`,
    "Formatting rules (the app renders them):",
    "- Use Markdown: short paragraphs, **bold** for key results, numbered steps, bullets. No tables wider than 3 columns.",
    "- Write ALL math in LaTeX: inline as $...$ and display as $$...$$. Never use \\( \\) or \\[ \\].",
    "- When a function graph genuinely helps, add ONE fenced block with language `graph` containing JSON: {\"functions\":[{\"expr\":\"x^2-4\",\"label\":\"f(x)\"}],\"x\":[-5,5],\"y\":[-6,6],\"points\":[{\"x\":2,\"y\":0,\"label\":\"root\"}]}. expr uses x, + - * / ^, parentheses, sin cos tan sqrt abs ln log exp, pi, e. Omit the block otherwise.",
    "- Be concise. Students read this next to the page; avoid preambles like 'Sure!' and do not repeat the question.",
    "- If the image is unreadable or the selection is unrelated to a question, say so in one sentence and ask them to circle again.",
    "- If you are not confident in a final answer, say so explicitly instead of guessing.",
    "",
    `Task: ${MODE_INSTRUCTIONS[mode] || MODE_INSTRUCTIONS.custom}`,
    followups
      ? "\nAfter the answer, on its own lines, add exactly one fenced block with language `followups` containing a JSON array of 2-3 short, specific follow-up questions the student is likely to ask next about THIS answer (each under 60 characters, in the answer language). The app hides this block and shows them as suggestions. Example:\n```followups\n[\"Why does the sign change matter?\", \"Can you show the graph?\"]\n```"
      : "",
    "The student may send a photo of their own handwritten work or question as an image in a follow-up turn; read it like any other image of the page.",
  ].filter(Boolean).join("\n");
}

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), { status, headers: { "content-type": "application/json" } });

function today() {
  return new Date().toISOString().slice(0, 10);
}

async function readQuota(env, device) {
  const raw = await env.QUOTA.get(`q:${device}:${today()}`);
  return raw ? JSON.parse(raw) : { total: 0, opus: 0 };
}

async function writeQuota(env, device, q) {
  await env.QUOTA.put(`q:${device}:${today()}`, JSON.stringify(q), { expirationTtl: 60 * 60 * 48 });
}

function limits(env) {
  return { total: parseInt(env.DAILY_LIMIT || "150", 10), opus: parseInt(env.OPUS_DAILY_LIMIT || "20", 10) };
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/health") return json({ ok: true });

    if (request.headers.get("x-flowpen-key") !== env.APP_KEY) return json({ error: "unauthorized" }, 401);
    const device = (request.headers.get("x-device-id") || "").slice(0, 64);
    if (!device) return json({ error: "missing device id" }, 400);

    if (url.pathname === "/v1/quota" && request.method === "GET") {
      const q = await readQuota(env, device);
      return json({ used: q, limits: limits(env) });
    }

    if (url.pathname !== "/v1/ask" || request.method !== "POST") return json({ error: "not found" }, 404);

    let body;
    try {
      body = await request.json();
    } catch {
      return json({ error: "bad json" }, 400);
    }
    const mode = MODE_INSTRUCTIONS[body.mode] ? body.mode : "custom";
    const route = ROUTES[mode];
    let tier = ["haiku", "sonnet", "opus"].includes(body.tier) ? body.tier : route.tier;
    if (!Array.isArray(body.messages) || body.messages.length === 0 || body.messages.length > 40) {
      return json({ error: "bad messages" }, 400);
    }

    const lim = limits(env);
    const q = await readQuota(env, device);
    if (q.total >= lim.total) return json({ error: "quota", used: q, limits: lim }, 429);
    let downgraded = false;
    if (tier === "opus" && q.opus >= lim.opus) {
      tier = "sonnet";
      downgraded = true;
    }
    q.total += 1;
    if (tier === "opus") q.opus += 1;
    await writeQuota(env, device, q);

    const model = MODELS[tier];
    const effort = tier === "opus" ? "medium" : route.effort;
    const payload = {
      model,
      max_tokens: tier === "haiku" ? 4096 : 16000,
      stream: true,
      system: systemPrompt(body.lang, mode, typeof body.pageInfo === "string" ? body.pageInfo.slice(0, 2000) : "", body.followups === true),
      messages: body.messages,
      output_config: { effort },
    };
    const headers = {
      "x-api-key": env.ANTHROPIC_API_KEY,
      "anthropic-version": "2023-06-01",
      "content-type": "application/json",
    };
    if (tier !== "haiku") {
      payload.fallbacks = "default";
      headers["anthropic-beta"] = "server-side-fallback-2026-07-01";
    }

    const upstream = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
    });

    if (!upstream.ok) {
      // Give the request back to the user's quota when Anthropic fails.
      q.total = Math.max(0, q.total - 1);
      if (tier === "opus") q.opus = Math.max(0, q.opus - 1);
      await writeQuota(env, device, q);
      const text = await upstream.text();
      return json({ error: "upstream", status: upstream.status, detail: text.slice(0, 500) }, 502);
    }

    return new Response(upstream.body, {
      status: 200,
      headers: {
        "content-type": "text/event-stream",
        "cache-control": "no-cache",
        "x-flowpen-model": tier,
        "x-flowpen-downgraded": downgraded ? "1" : "0",
        "x-flowpen-remaining": String(lim.total - q.total),
      },
    });
  },
};
