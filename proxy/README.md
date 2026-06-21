# Werk AI proxy

A one-function serverless proxy (Vercel) that holds the real Anthropic API key and forwards the
app's `/v1/messages` requests. The key lives only in this server's environment — never in the app
binary — so a TestFlight tester can't extract it.

## What's here

- `api/messages.js` — the function. Checks `Authorization: Bearer <PROXY_TOKEN>`, then forwards the
  request body to `https://api.anthropic.com/v1/messages` with the real key.
- `.env.local` — **gitignored**, created for you. Holds `ANTHROPIC_API_KEY` (your real key, moved
  off the app) and `PROXY_TOKEN` (the shared token, also baked into the app).

## Deploy (one time)

```bash
cd proxy
npm i -g vercel          # if you don't have it
vercel login
vercel link              # create/link a project (accept defaults)

# Push the two secrets to Vercel (production). Paste the values from .env.local when prompted:
vercel env add ANTHROPIC_API_KEY production
vercel env add PROXY_TOKEN production

vercel deploy --prod     # prints the deployment URL
```

Then put the deployed host into the app: edit `Werk/Secrets.swift` and set

```swift
static let proxyURL = "https://<your-deployment>.vercel.app/api/messages"
```

(`proxyToken` there is already set and matches `PROXY_TOKEN` above.)

## Spend cap (do this — it's the real backstop)

The proxy token is shipped in the app and therefore extractable, so protect the key with a hard
limit on the **Anthropic Workspace** the key belongs to:

1. console.anthropic.com → **Settings → Workspaces** → create a workspace, e.g. "Werk Proxy".
2. Set a **monthly spend limit** on it (e.g. $20).
3. Create an **API key inside that workspace** and use *that* key as `ANTHROPIC_API_KEY`.

Even in a worst case, abuse is capped to that limit, and you rotate one key without shipping an app
update.

## Quick test

```bash
curl -s https://<your-deployment>.vercel.app/api/messages \
  -H "Authorization: Bearer $(grep PROXY_TOKEN .env.local | cut -d= -f2)" \
  -H "content-type: application/json" \
  -d '{"model":"claude-opus-4-8","max_tokens":16,"messages":[{"role":"user","content":"ping"}]}'
```

A 200 with a JSON body means the proxy + key + token are wired correctly. A 401 means the token
doesn't match; a 500 means `ANTHROPIC_API_KEY` isn't set on the server.
