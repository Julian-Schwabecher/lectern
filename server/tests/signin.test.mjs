// Signing in, and the limits as they are shipped.
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { Server, bytes, newId, sleep } from "./lib.mjs";

let s;
before(async () => (s = await Server.start("signin", { shippedLimits: true, change: "\nCODE_SECONDS=3\n" })));
after(() => s?.remove());
let lastIp = 0;
const ip = () => `100.64.1.${++lastIp}`; // a new address for each test, so that they don't share limits
const address = () => `${randomUUID()}@example.com`;
const other = (code) => String((Number(code) + 1) % 1e6).padStart(6, "0");

test("a code works once, and only for its address", async () => {
  const more = { ip: ip() };
  const [email, second] = [address(), address()];
  assert.deepEqual((await s.askCode(email, more)).value, {});
  await s.askCode(second, more);
  const code = await s.code(email);
  assert.equal((await s.verify(second, code, more)).status, 403);
  assert.equal((await s.verify(email, other(code), more)).status, 403);
  assert.equal((await s.verify(`  ${email.toUpperCase()} `, code, more)).status, 200);
  const reused = await s.verify(email, code, more);
  assert.deepEqual([reused.status, reused.value.code], [403, "wrong_code"]);
});

test("a code expires", async () => {
  const more = { ip: ip() };
  const email = address();
  await s.askCode(email, more);
  const code = await s.code(email);
  await sleep(4500);
  assert.equal((await s.verify(email, code, more)).status, 403);
});

test("the email has the code and no link", async () => {
  const more = { ip: ip() };
  const person = await s.signIn(address(), more);
  const list = await (await fetch(`http://127.0.0.1:${s.mail}/api/v1/search?query=${encodeURIComponent(`to:"${person.email}"`)}`)).json();
  const message = await (await fetch(`http://127.0.0.1:${s.mail}/api/v1/message/${list.messages[0].ID}`)).json();
  assert.equal(message.Subject, "Your code for Lectern");
  assert.match(message.HTML, /Your code for Lectern/);
  assert.doesNotMatch(message.HTML, /https?:|href/);
});

test("asking doesn't tell whether there is an account", async () => {
  // Someone who signed in long ago, as far as the limits know: only the gateway forgets.
  const known = await s.signIn(address(), { ip: ip() });
  await s.docker("restart", "--timeout", "1", s.container("gateway"));
  await s.findPorts();
  const more = { ip: ip() };
  const ask = async (email, extra = {}) => {
    const started = performance.now();
    const { status, value, headers } = await s.post("/auth/v1/otp", { email, ...extra }, more);
    return { status, value, headers: [...headers.keys()].sort().join(), ms: performance.now() - started };
  };
  // create_user: false would make Auth tell; the gateway doesn't pass it on.
  const [a, b, c] = [await ask(known.email), await ask(address()), await ask(address(), { create_user: false })];
  for (const x of [a, b, c]) {
    assert.deepEqual([x.status, x.value, x.headers], [200, {}, a.headers]);
    assert.ok(x.ms >= 990 && x.ms < 1400, `${x.ms} ms`);
  }
  const wrong = async (email) => (({ status, value }) => ({ status, value }))(await s.verify(email, "000000", more));
  assert.deepEqual(await wrong(known.email), await wrong(address()));
});

test("the limit on codes per address", async () => {
  const email = address();
  assert.equal((await s.askCode(email, { ip: ip() })).status, 200);
  const again = await s.askCode(email.toUpperCase(), { ip: ip() }); // also from elsewhere
  assert.equal(again.status, 429);
  assert.ok(Number(again.headers.get("retry-after")) > 50);
});

test("the limit on codes per IP address", async () => {
  const more = { ip: ip() };
  const answers = await Promise.all(Array.from({ length: 22 }, () => s.askCode(address(), more)));
  assert.deepEqual(answers.map((a) => a.status).sort(), [...Array(20).fill(200), 429, 429]);
  assert.equal((await s.askCode(address(), { ip: ip() })).status, 200);
});

test("too many wrong codes", async () => {
  const email = address();
  await s.askCode(email, { ip: ip() });
  // Many at once and from many places, so that nothing slips past the count
  const code = await s.code(email);
  const wrong = await Promise.all(Array.from({ length: 12 }, () => s.verify(email, other(code), { ip: ip() })));
  assert.deepEqual(wrong.map((a) => a.status).sort(), [...Array(5).fill(403), ...Array(7).fill(429)]);
  assert.equal((await s.verify(email, code, { ip: ip() })).status, 429); // even the right one

  const more = { ip: ip() };
  const many = await Promise.all(Array.from({ length: 33 }, () => s.verify(address(), "123456", more)));
  assert.equal(many.filter((a) => a.status === 429).length, 3);
});

test("malformed sign-ins", async () => {
  const more = { ip: ip() };
  for (const email of ["", "x", "a@b", "a b@example.com", "a@example.com,b@example.com", "a@example.com\nBcc: b@example.com", null, {}, ["a@example.com"].concat("x")])
    assert.equal((await s.askCode(email, more)).status, 400, JSON.stringify(email));
  for (const token of ["", "12345", "1234567", "abcdef", null, "１２３４５６"]) assert.equal((await s.verify(address(), token, more)).status, 400);
  assert.equal((await s.post("/auth/v1/otp", null, { ...more, raw: "{" })).status, 400);
  assert.equal((await s.post("/auth/v1/otp", { email: address(), x: "y".repeat(10_000) }, more)).status, 400);
});

test("sessions: refresh, sign out, and other Macs", async () => {
  const more = { ip: ip() };
  const refresh = (token) => s.post("/auth/v1/token?grant_type=refresh_token", { refresh_token: token }, more);
  const me = await s.signIn(address(), more);
  const next = await refresh(me.refresh);
  assert.equal(next.status, 200);
  assert.notEqual(next.value.refresh_token, me.refresh);
  assert.equal((await s.call({ token: next.value.access_token }, "hello")).status, 200);
  assert.equal((await refresh("nonsense")).status, 401);

  // A second session, made here because an address gets one code per minute
  const session = await s.sql(`insert into auth.sessions (id, user_id, created_at, updated_at) values (gen_random_uuid(), '${me.id}', now(), now()) returning id`);
  const claims = JSON.parse(Buffer.from(me.token.split(".")[1], "base64url"));
  const otherMac = { token: s.makeToken({ ...claims, session_id: session }) };
  assert.equal((await s.call(otherMac, "hello")).status, 200);
  assert.equal((await s.post("/auth/v1/logout?scope=local", {}, { token: me.token, ...more })).status, 200);
  assert.equal((await s.call(me, "hello")).status, 401); // at once, not when the token expires
  assert.equal((await refresh(next.value.refresh_token)).status, 401);
  assert.equal((await s.call(otherMac, "hello")).status, 200);
});

test("the limits on space and calls", async () => {
  const me = await s.signIn(address(), { ip: ip() });
  me.epoch = (await s.ok(me, "start_account", { key_check: bytes(32) })).epoch;
  await s.sql("update lectern.setting set value = 1000 where name = 'bytes_per_person'");
  assert.equal((await s.ok(me, "hello")).bytes_allowed, 1000);
  const [a, b] = [newId(), newId()];
  assert.equal((await s.put(me, a, 0, { body: bytes(600) })).status, "saved");
  assert.equal((await s.put(me, b, 0, { body: bytes(401) })).status, "full");
  assert.equal((await s.put(me, b, 0, { body: bytes(400) })).status, "saved");
  assert.equal((await s.put(me, a, 1, { body: bytes(601) })).status, "full");
  await s.sql("update lectern.setting set value = 500 where name = 'bytes_per_person'"); // over the limit now
  assert.equal((await s.put(me, a, 1, { body: bytes(599) })).status, "saved");
  assert.equal((await s.put(me, b, 1, { deleted: true, body: null })).status, "saved");
  assert.equal((await s.ok(me, "hello")).bytes_used, 599);

  await s.sql("update lectern.setting set value = 20 where name = 'calls_per_minute'");
  await sleep(60_000 - (Date.now() % 60_000) > 5000 ? 0 : 5100); // not across the turn of a minute
  const answers = await Promise.all(Array.from({ length: 45 }, () => s.call(me, "hello")));
  assert.ok(answers.filter((x) => x.status === 200).length <= 20);
  const refused = answers.find((x) => x.status === 429);
  assert.equal(refused.value.code, "too_many_calls");
  assert.equal(refused.headers.get("retry-after"), "60");
  await s.sql("update lectern.setting set value = 1200 where name = 'calls_per_minute'");
  assert.equal((await s.call(me, "hello")).status, 200);
});

test("the logs have no codes, tokens or bodies", async () => {
  const { found, checked, text } = await s.secretsInLogs();
  assert.ok(checked > 20);
  assert.ok(text.includes('"route":"verify"'));
  assert.ok(!text.toLowerCase().includes("@example.com"), "an address is in the log");
  assert.deepEqual(found, []);
});
