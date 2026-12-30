// The only door to the server. It lets through the few requests Lectern makes and nothing else,
// limits them per address, and logs neither addresses, codes, tokens nor bodies.
//
// Port 8000 is for this computer. Port 8001 is for the private network: Tailscale Serve passes
// requests on to it and names the person in a header, which has to be on the list.
// Port 8081 is not published; Auth fetches the text of the email there.
import http from "node:http";
import { readFileSync } from "node:fs";
import { timingSafeEqual } from "node:crypto";

const env = process.env;
const AUTH = { host: "auth", port: 9999 };
const REST = { host: "rest", port: 3000 };
const FUNCTIONS = new Set(["hello", "start_account", "put", "changes", "reset_account", "delete_account"]);
const MOST_BYTES = 16 * 1024 * 1024; // of a request; 8 MiB is 11 MiB as base64
const MOST_BYTES_READ = 64 * 1024 * 1024; // of a request that is refused for its size
const LOGINS = new Set((env.TAILNET_LOGINS ?? "").toLowerCase().split(",").map((s) => s.trim()).filter(Boolean));
const CODE_ANSWER_MS = Number(env.CODE_ANSWER_MS ?? 1000);
const EMAIL = /^[^\s@"<>(),;:\\]{1,64}@[a-z0-9.-]{1,190}\.[a-z0-9-]{2,63}$/;
const template = readFileSync(new URL("code.html", import.meta.url));

function readLimit(text) {
  return text.split(",").map((part) => {
    const [most, seconds] = part.split("/").map(Number);
    if (!(most > 0 && seconds > 0)) throw new Error(`Not a limit: ${text}`);
    return { most, ms: seconds * 1000 };
  });
}

// Keeps the time of each use, for limits with small numbers.
class Limit {
  constructor(text) {
    this.windows = readLimit(text);
    this.longest = Math.max(...this.windows.map((w) => w.ms));
    this.times = new Map();
  }
  // Counts one use and returns 0, or returns the seconds to wait and counts nothing.
  use(key) {
    const now = Date.now();
    const times = (this.times.get(key) ?? []).filter((t) => t > now - this.longest);
    for (const { most, ms } of this.windows) {
      const recent = times.filter((t) => t > now - ms);
      if (recent.length >= most) return Math.ceil((recent[recent.length - most] + ms - now) / 1000);
    }
    times.push(now);
    this.times.set(key, times);
    return 0;
  }
  giveBack(key) {
    this.times.get(key)?.pop();
  }
  forgetOld() {
    const now = Date.now();
    for (const [key, times] of this.times) if (!(times.at(-1) > now - this.longest)) this.times.delete(key);
  }
}

// Only counts, for limits with large numbers.
class Counter {
  constructor(text) {
    Object.assign(this, readLimit(text)[0], { start: 0, counts: new Map() });
  }
  use(key) {
    const now = Date.now();
    if (now - this.start >= this.ms) {
      this.start = now;
      this.counts.clear();
    }
    const count = (this.counts.get(key) ?? 0) + 1;
    this.counts.set(key, count);
    return count > this.most ? Math.ceil((this.start + this.ms - now) / 1000) : 0;
  }
}

const codesPerAddress = new Limit(env.LIMIT_CODES_PER_ADDRESS);
const codesPerIp = new Limit(env.LIMIT_CODES_PER_IP);
const wrongPerAddress = new Limit(env.LIMIT_WRONG_CODES_PER_ADDRESS);
const wrongPerIp = new Limit(env.LIMIT_WRONG_CODES_PER_IP);
const requestsPerIp = new Counter(env.LIMIT_REQUESTS_PER_IP);
setInterval(() => {
  for (const limit of [codesPerAddress, codesPerIp, wrongPerAddress, wrongPerIp]) limit.forgetOld();
}, 60_000).unref();

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function reply(res, status, value, headers = {}) {
  if (res.headersSent || res.destroyed) return;
  const text = JSON.stringify(value);
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(text),
    "Cache-Control": "no-store",
    ...headers,
  });
  res.end(text);
}
const fail = (res, status, code, message, headers) => reply(res, status, { code, message }, headers);
const tooMany = (res, seconds, message) => fail(res, 429, "too_many_requests", message, { "Retry-After": String(seconds) });

function same(a, b) {
  const [x, y] = [Buffer.from(a ?? ""), Buffer.from(b)];
  return x.length === y.length && timingSafeEqual(x, y);
}

async function readJson(req) {
  let text = "";
  for await (const chunk of req.setEncoding("utf8")) if ((text += chunk).length > 8192) return null;
  try {
    const value = JSON.parse(text || "{}");
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

// A small request to Auth.
function askAuth(path, body, ip, authorization) {
  return new Promise((resolve, reject) => {
    const text = JSON.stringify(body);
    const headers = { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(text), "X-Client-Ip": ip };
    if (authorization) headers.Authorization = authorization;
    const out = http.request({ ...AUTH, path, method: "POST", headers, timeout: 20_000 }, async (answer) => {
      try {
        let answered = "";
        for await (const chunk of answer.setEncoding("utf8")) answered += chunk;
        resolve({ status: answer.statusCode, value: answered ? JSON.parse(answered) : {} });
      } catch (error) {
        reject(error);
      }
    });
    out.on("timeout", () => out.destroy(new Error("Auth took too long")));
    out.on("error", reject);
    out.end(text);
  });
}

async function sendCode(req, res, ip) {
  const started = Date.now();
  const email = String((await readJson(req))?.email ?? "").trim().toLowerCase();
  if (!EMAIL.test(email)) return fail(res, 400, "malformed", "That is not an email address.");
  const seconds = codesPerIp.use(ip) || codesPerAddress.use(email);
  if (seconds) return tooMany(res, seconds, "Too many codes. Try again later.");
  // Always with create_user: without it, Auth's answer tells whether the address has an account.
  const { status } = await askAuth("/otp", { email, create_user: true }, ip);
  await wait(CODE_ANSWER_MS - (Date.now() - started));
  if (status === 200) return reply(res, 200, {});
  if (status === 429) return tooMany(res, 60, "Too many codes. Try again later.");
  if (status < 500) return fail(res, 400, "malformed", "A code can't be sent to that address.");
  return fail(res, 503, "unavailable", "The code couldn't be sent. Try again later.");
}

async function checkCode(req, res, ip) {
  const body = await readJson(req);
  const email = String(body?.email ?? "").trim().toLowerCase();
  const token = String(body?.token ?? "").trim();
  if (!EMAIL.test(email) || !/^\d{6}$/.test(token))
    return fail(res, 400, "malformed", "An email address and a six-digit code are needed.");
  // Counted before the answer is known, so that many guesses at once don't get past the limit.
  const seconds = wrongPerIp.use(ip) || wrongPerAddress.use(email);
  if (seconds) return tooMany(res, seconds, "Too many wrong codes. Try again later.");
  const { status, value } = await askAuth("/verify", { type: "email", email, token }, ip);
  if (status === 200) {
    wrongPerIp.giveBack(ip);
    wrongPerAddress.giveBack(email);
    return reply(res, 200, value);
  }
  if (status === 429) return tooMany(res, 60, "Too many wrong codes. Try again later.");
  if (status >= 500) return fail(res, 503, "unavailable", "Signing in doesn't work right now. Try again later.");
  return fail(res, 403, "wrong_code", "The code is wrong or no longer valid.");
}

async function refresh(req, res, ip) {
  const token = (await readJson(req))?.refresh_token;
  if (typeof token !== "string" || !token) return fail(res, 400, "malformed", "refresh_token is missing.");
  const { status, value } = await askAuth("/token?grant_type=refresh_token", { refresh_token: token }, ip);
  if (status === 200) return reply(res, 200, value);
  if (status === 429) return tooMany(res, 60, "Too many requests. Try again later.");
  if (status >= 500) return fail(res, 503, "unavailable", "Try again later.");
  return fail(res, 401, "signed_out", "This session has ended. Sign in again.");
}

async function signOut(req, res, ip, authorization, scope) {
  req.resume();
  if (!["global", "local", "others"].includes(scope)) return fail(res, 400, "malformed", "Unknown scope.");
  const { status } = await askAuth(`/logout?scope=${scope}`, {}, ip, authorization);
  if (status === 204 || status === 200) return reply(res, 200, {});
  if (status >= 500) return fail(res, 503, "unavailable", "Try again later.");
  return fail(res, 401, "signed_out", "This session has ended.");
}

function callFunction(req, res, name, authorization) {
  const length = Number(req.headers["content-length"]);
  if (!Number.isSafeInteger(length)) {
    req.resume();
    return fail(res, 411, "malformed", "Content-Length is missing.");
  }
  if (length > MOST_BYTES) {
    const refuse = () =>
      name === "put" ? reply(res, 200, { status: "too_big" }) : fail(res, 413, "malformed", "The request is too big.");
    // Read it to the end first, or the sender sees a broken connection instead of the answer.
    if (length <= MOST_BYTES_READ) return req.resume().on("end", refuse);
    res.setHeader("Connection", "close");
    return refuse();
  }
  const headers = { "Content-Type": "application/json", "Content-Length": length, Accept: "application/json" };
  if (authorization) headers.Authorization = authorization;
  const out = http.request({ ...REST, path: `/rpc/${name}`, method: "POST", headers, timeout: 60_000 }, (answer) => {
    const back = { "Content-Type": "application/json", "Cache-Control": "no-store" };
    for (const key of ["content-length", "retry-after"]) if (answer.headers[key]) back[key] = answer.headers[key];
    res.writeHead(answer.statusCode, back);
    answer.pipe(res);
    answer.on("error", () => res.destroy());
  });
  out.on("timeout", () => out.destroy(new Error("The database took too long")));
  out.on("error", () => fail(res, 503, "unavailable", "Try again later."));
  res.on("close", () => out.destroy());
  req.pipe(out);
}

function reachable(host, port, path) {
  return new Promise((resolve) => {
    const ask = http.get({ host, port, path, timeout: 3000 }, (answer) => {
      answer.resume();
      resolve(answer.statusCode === 200);
    });
    ask.on("timeout", () => ask.destroy());
    ask.on("error", () => resolve(false));
  });
}

const serve = (tailnet) => async (req, res) => {
  const started = Date.now();
  let route = "refused";
  const log = (more) => console.log(JSON.stringify({ time: new Date().toISOString(), route, ...more }));
  res.on("close", () => {
    if (route !== "health") log({ status: res.statusCode, ms: Date.now() - started, cut: !res.writableFinished || undefined });
  });
  const refuse = (status, code, message) => {
    req.resume();
    fail(res, status, code, message);
  };
  try {
    let ip = "this computer";
    if (tailnet) {
      if (!LOGINS.has(String(req.headers["tailscale-user-login"] ?? "").toLowerCase()))
        return refuse(403, "not_allowed", "This server is private.");
      ip = String(req.headers["x-forwarded-for"] ?? "").split(",").at(-1).trim() || "unknown";
    }
    const url = new URL(req.url, "http://gateway");
    if (req.method === "GET" && url.pathname === "/health") {
      route = "health";
      const [auth, rest] = await Promise.all([reachable("auth", 9999, "/health"), reachable("rest", 3001, "/ready")]);
      return reply(res, auth && rest ? 200 : 503, { auth, rest });
    }
    const seconds = requestsPerIp.use(ip);
    if (seconds) {
      req.resume();
      return tooMany(res, seconds, "Too many requests. Try again later.");
    }
    if (!same(req.headers.apikey, env.PUBLISHABLE_KEY))
      return refuse(401, "wrong_apikey", "The apikey header is missing or wrong.");
    // Supabase's libraries send the key here when nobody is signed in.
    let { authorization } = req.headers;
    if (same(authorization?.replace(/^bearer /i, ""), env.PUBLISHABLE_KEY)) authorization = undefined;

    if (req.method === "POST") {
      const name = url.pathname.match(/^\/rest\/v1\/rpc\/([a-z_]+)$/)?.[1];
      if (FUNCTIONS.has(name)) {
        route = name;
        return callFunction(req, res, name, authorization);
      }
      if (url.pathname === "/auth/v1/otp") {
        route = "otp";
        return await sendCode(req, res, ip);
      }
      if (url.pathname === "/auth/v1/verify") {
        route = "verify";
        return await checkCode(req, res, ip);
      }
      if (url.pathname === "/auth/v1/token" && url.searchParams.get("grant_type") === "refresh_token") {
        route = "token";
        return await refresh(req, res, ip);
      }
      if (url.pathname === "/auth/v1/logout") {
        route = "logout";
        return await signOut(req, res, ip, authorization, url.searchParams.get("scope") ?? "global");
      }
    }
    refuse(404, "not_found", "There is nothing here.");
  } catch (error) {
    log({ problem: error.code ?? error.name });
    fail(res, 503, "unavailable", "Try again later.");
  }
};

const servers = [http.createServer(serve(false)).listen(8000), http.createServer(serve(true)).listen(8001)];
servers.push(
  http
    .createServer((req, res) => {
      if (req.url !== "/code.html") return res.writeHead(404).end();
      res.writeHead(200, { "Content-Type": "text/html" }).end(template);
    })
    .listen(8081),
);
process.on("SIGTERM", () => {
  for (const server of servers) {
    server.close();
    server.closeIdleConnections();
  }
  setTimeout(() => process.exit(0), 5000).unref();
});
