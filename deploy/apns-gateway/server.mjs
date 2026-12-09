#!/usr/bin/env node
/**
 * Spike Connect APNs & PushKit VoIP Push Gateway (docs/ios-plan.md §4).
 *
 * Zero external npm dependencies (uses Node.js built-in http, http2, crypto, fs).
 * - iOS devices POST /register with { apns_token, voip_token, bundle_id } -> receives an opaque
 *   wake-up URL: https://<PUBLIC_ORIGIN>/apns/<opaque-id>
 * - spike-relay POSTs content-free wake-ups to /apns/<opaque-id> (or /voip/<opaque-id>).
 * - The relay never sees an Apple token; this gateway never sees message content or senders.
 */

import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import http2 from "node:http2";

const PORT = Number(process.env.PORT || 8790);
const PUBLIC_ORIGIN = (process.env.PUBLIC_ORIGIN || `http://127.0.0.1:${PORT}`).replace(/\/$/, "");
const APNS_KEY_PATH = process.env.APNS_KEY_PATH || "";
const APNS_KEY_ID = process.env.APNS_KEY_ID || "";
const APNS_TEAM_ID = process.env.APNS_TEAM_ID || "";
const APNS_BUNDLE_ID = process.env.APNS_BUNDLE_ID || "network.spike.connect";
const APNS_SANDBOX = process.env.APNS_SANDBOX === "1" || process.env.APNS_SANDBOX === "true";
const STORE_PATH = process.env.STORE_PATH || "/tmp/spike-apns-tokens.json";
const MAX_DEVICES = Number(process.env.MAX_DEVICES || 10_000);
const REGISTER_LIMIT_PER_MIN = Number(process.env.REGISTER_LIMIT_PER_MIN || 20);
const HEX_TOKEN_RE = /^[0-9a-fA-F]{64,256}$/;

const registerHits = new Map();
function allowRegister(ip) {
  const now = Date.now();
  const windowStart = now - 60_000;
  const list = (registerHits.get(ip) || []).filter((t) => t > windowStart);
  if (list.length >= REGISTER_LIMIT_PER_MIN) return false;
  list.push(now);
  registerHits.set(ip, list);
  if (registerHits.size > 5000) registerHits.clear();
  return true;
}

function sendJson(res, status, obj) {
  res.writeHead(status, {
    "content-type": "application/json",
    "x-content-type-options": "nosniff",
    "cache-control": "no-store",
  });
  res.end(JSON.stringify(obj));
}

const APNS_HOST = APNS_SANDBOX ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";

let apnsPrivateKey = null;
if (APNS_KEY_PATH && fs.existsSync(APNS_KEY_PATH)) {
  apnsPrivateKey = fs.readFileSync(APNS_KEY_PATH, "utf8");
}

// Persistent opaque-id -> { apns_token, voip_token, bundle_id, updated_at }
const tokens = new Map();
if (fs.existsSync(STORE_PATH)) {
  try {
    const saved = JSON.parse(fs.readFileSync(STORE_PATH, "utf8"));
    for (const [k, v] of Object.entries(saved)) tokens.set(k, v);
  } catch {
    // ignore corrupt cache
  }
}

function saveStore() {
  try {
    fs.writeFileSync(STORE_PATH, JSON.stringify(Object.fromEntries(tokens), null, 2), { mode: 0o600 });
  } catch (err) {
    console.error("Failed to persist token map:", err.message);
  }
}

function base64url(buf) {
  return Buffer.from(buf).toString("base64").replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

let cachedJwt = null;
let cachedJwtAt = 0;

function makeApnsJwt() {
  const now = Math.floor(Date.now() / 1000);
  if (cachedJwt && now - cachedJwtAt < 45 * 60) {
    return cachedJwt;
  }
  if (!apnsPrivateKey || !APNS_KEY_ID || !APNS_TEAM_ID) {
    throw new Error("APNS_KEY_PATH, APNS_KEY_ID, and APNS_TEAM_ID must be configured");
  }
  const header = base64url(JSON.stringify({ alg: "ES256", kid: APNS_KEY_ID }));
  const claims = base64url(JSON.stringify({ iss: APNS_TEAM_ID, iat: now }));
  const unsigned = `${header}.${claims}`;
  const sig = crypto.sign("sha256", Buffer.from(unsigned), {
    key: apnsPrivateKey,
    dsaEncoding: "ieee-p1363",
  });
  cachedJwt = `${unsigned}.${base64url(sig)}`;
  cachedJwtAt = now;
  return cachedJwt;
}

function sendApnsPush({ deviceToken, topic, pushType, payload }) {
  return new Promise((resolve, reject) => {
    const jwt = makeApnsJwt();
    const client = http2.connect(APNS_HOST);
    client.on("error", (err) => {
      client.close();
      reject(err);
    });

    const body = Buffer.from(JSON.stringify(payload));
    const req = client.request({
      ":method": "POST",
      ":path": `/3/device/${deviceToken}`,
      authorization: `bearer ${jwt}`,
      "apns-topic": topic,
      "apns-push-type": pushType,
      "apns-priority": "10",
      "content-type": "application/json",
      "content-length": body.length,
    });

    let status = 0;
    let respData = "";
    req.on("response", (headers) => {
      status = Number(headers[":status"] || 0);
    });
    req.setEncoding("utf8");
    req.on("data", (chunk) => {
      respData += chunk;
    });
    req.on("end", () => {
      client.close();
      resolve({ status, body: respData });
    });
    req.on("error", (err) => {
      client.close();
      reject(err);
    });
    req.end(body);
  });
}

function readBody(req, maxBytes = 16_384) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (c) => {
      size += c.length;
      if (size > maxBytes) {
        req.destroy();
        reject(new Error("body too large"));
        return;
      }
      chunks.push(c);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);

    if (req.method === "GET" && url.pathname === "/health") {
      sendJson(res, 200, {
        ok: true,
        apns_configured: Boolean(apnsPrivateKey && APNS_KEY_ID && APNS_TEAM_ID),
        devices: tokens.size,
      });
      return;
    }

    if (req.method === "POST" && url.pathname === "/register") {
      const clientIp = String(req.headers["x-forwarded-for"] || req.socket.remoteAddress || "unknown")
        .split(",")[0]
        .trim();
      if (!allowRegister(clientIp)) {
        sendJson(res, 429, { err: "rate limit exceeded" });
        return;
      }
      if (tokens.size >= MAX_DEVICES) {
        sendJson(res, 503, { err: "device registry full" });
        return;
      }
      const raw = await readBody(req);
      let data;
      try {
        data = JSON.parse(raw || "{}");
      } catch {
        sendJson(res, 400, { err: "invalid json" });
        return;
      }
      const apnsToken = String(data.apns_token || "").trim();
      const voipToken = String(data.voip_token || "").trim();
      const bundleId = String(data.bundle_id || APNS_BUNDLE_ID).trim() || APNS_BUNDLE_ID;
      if (bundleId !== APNS_BUNDLE_ID) {
        sendJson(res, 403, { err: "bundle_id not allowed" });
        return;
      }
      if (!apnsToken && !voipToken) {
        sendJson(res, 400, { err: "apns_token or voip_token required" });
        return;
      }
      if ((apnsToken && !HEX_TOKEN_RE.test(apnsToken)) || (voipToken && !HEX_TOKEN_RE.test(voipToken))) {
        sendJson(res, 400, { err: "invalid hex push token" });
        return;
      }
      const opaque = crypto.randomBytes(24).toString("base64url");
      tokens.set(opaque, { apns_token: apnsToken, voip_token: voipToken, bundle_id: bundleId, updated_at: Date.now() });
      saveStore();
      sendJson(res, 200, {
        wakeup_url: `${PUBLIC_ORIGIN}/apns/${opaque}`,
        voip_url: `${PUBLIC_ORIGIN}/voip/${opaque}`,
      });
      return;
    }

    const match = url.pathname.match(/^\/(apns|voip)\/([A-Za-z0-9_-]{16,128})$/);
    if (req.method === "POST" && match) {
      const kind = match[1];
      const opaque = match[2];
      const entry = tokens.get(opaque);
      if (!entry) {
        sendJson(res, 404, { err: "unknown token" });
        return;
      }
      await readBody(req); // drain content-free body from spike-relay

      const useVoip = kind === "voip" && Boolean(entry.voip_token);
      const deviceToken = useVoip ? entry.voip_token : entry.apns_token;
      if (!deviceToken) {
        sendJson(res, 400, { err: "no matching Apple token registered" });
        return;
      }

      const topic = useVoip ? `${entry.bundle_id}.voip` : entry.bundle_id;
      const pushType = useVoip ? "voip" : "alert";
      const payload = useVoip
        ? { aps: {}, call: true }
        : {
            aps: {
              alert: { title: "Spike Connect", body: "New message" },
              sound: "default",
              "mutable-content": 1,
            },
          };

      const apnsResult = await sendApnsPush({ deviceToken, topic, pushType, payload });
      if (apnsResult.status === 410) {
        tokens.delete(opaque);
        saveStore();
      }
      sendJson(res, apnsResult.status >= 200 && apnsResult.status < 300 ? 200 : 502, {
        ok: apnsResult.status === 200,
        apns_status: apnsResult.status,
      });
      return;
    }

    sendJson(res, 404, { err: "not found" });
  } catch (err) {
    const status = err && err.message === "body too large" ? 413 : 500;
    sendJson(res, status, { err: status === 413 ? "body too large" : "internal error" });
  }
});

server.listen(PORT, () => {
  console.log(`Spike APNs Gateway listening on :${PORT} -> ${APNS_HOST} (configured=${Boolean(apnsPrivateKey)})`);
});
