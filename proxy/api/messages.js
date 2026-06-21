// Werk AI proxy — a single serverless function that holds the real Anthropic key and forwards
// the app's Messages-API requests. The key lives only in the ANTHROPIC_API_KEY env var on this
// server, never in the app binary, so there is nothing for a tester to extract.
//
// Abuse gate: callers must present `Authorization: Bearer <PROXY_TOKEN>`. The token is also shipped
// in the app (and therefore extractable), so it only deters casual abuse — the real backstop is a
// hard monthly spend cap on the Anthropic Workspace this key belongs to. See README.md.

const ANTHROPIC_URL = "https://api.anthropic.com/v1/messages";
const ANTHROPIC_VERSION = "2023-06-01";

export default async function handler(req, res) {
  if (req.method !== "POST") {
    return res.status(405).json({ error: "Method not allowed" });
  }

  const expected = process.env.PROXY_TOKEN;
  const auth = req.headers["authorization"] || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7) : "";
  if (!expected || token !== expected) {
    return res.status(401).json({ error: "Unauthorized" });
  }

  const apiKey = process.env.ANTHROPIC_API_KEY;
  if (!apiKey) {
    return res.status(500).json({ error: "Proxy misconfigured: ANTHROPIC_API_KEY not set" });
  }

  // Vercel parses JSON bodies automatically; re-serialize to forward verbatim.
  const payload = typeof req.body === "string" ? req.body : JSON.stringify(req.body ?? {});

  try {
    const upstream = await fetch(ANTHROPIC_URL, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": apiKey,
        "anthropic-version": ANTHROPIC_VERSION,
      },
      body: payload,
    });

    const text = await upstream.text();
    res.status(upstream.status);
    res.setHeader("content-type", upstream.headers.get("content-type") || "application/json");
    return res.send(text);
  } catch (err) {
    return res.status(502).json({ error: "Upstream request failed", detail: String(err) });
  }
}
