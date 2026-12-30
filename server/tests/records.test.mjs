// The protocol: what each function answers, that nobody reaches another person's data, and that
// writes at the same time lose nothing.
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { createHmac, generateKeyPairSync, randomUUID } from "node:crypto";
import { Server, bytes, newId, sleep } from "./lib.mjs";

let s;
before(async () => (s = await Server.start("records")));
after(() => s?.remove());
const decode = (token) => JSON.parse(Buffer.from(token.split(".")[1], "base64url"));

test("start, save, change, delete and read", async () => {
  const me = await s.signIn();
  assert.deepEqual(await s.ok(me, "hello"), {
    protocol: 1, epoch: null, key_check: null, last_seq: 0, bytes_used: 0, bytes_allowed: 2 ** 30,
  });
  // Before there is an account, no epoch fits.
  assert.equal((await s.ok(me, "put", s.write({ epoch: randomUUID() }, newId(), 0))).status, "wrong_epoch");
  assert.equal((await s.ok(me, "changes", { epoch: randomUUID(), after_seq: 0, max_count: 1 })).status, "wrong_epoch");

  const check = bytes(100); // long enough for encode() to break the line
  const started = await s.ok(me, "start_account", { key_check: check });
  me.epoch = started.epoch;
  assert.equal(started.status, "started");
  assert.deepEqual(await s.ok(me, "start_account", { key_check: bytes(32) }), { status: "exists" });
  const hello = await s.ok(me, "hello");
  assert.equal(hello.key_check, check);
  assert.equal(hello.epoch, me.epoch);

  const [a, b] = [newId(), newId()];
  const first = s.write(me, a, 0, { body: bytes(5000) });
  assert.deepEqual(await s.ok(me, "put", first), { status: "saved", rev: 1, seq: 1 });
  assert.deepEqual(await s.put(me, b, 0), { status: "saved", rev: 1, seq: 2 });
  const second = s.write(me, a, 1, { body: bytes(300) });
  assert.deepEqual(await s.ok(me, "put", second), { status: "saved", rev: 2, seq: 3 });
  // Repeated, it is the same answer; an older write than the current one is a conflict.
  assert.deepEqual(await s.ok(me, "put", second), { status: "saved", rev: 2, seq: 3 });
  assert.deepEqual(await s.ok(me, "put", first), { status: "conflict", rev: 2, seq: 3 });
  assert.deepEqual(await s.put(me, a, 3), { status: "conflict", rev: 2, seq: 3 });
  assert.deepEqual(await s.put(me, newId(), 1), { status: "conflict", rev: 0, seq: 0 });
  assert.equal((await s.ok(me, "hello")).bytes_used, 500);

  const { body, ...gone } = s.write(me, b, 1, { deleted: true });
  assert.deepEqual(await s.ok(me, "put", gone), { status: "saved", rev: 2, seq: 4 });
  const answer = await s.ok(me, "changes", { epoch: me.epoch, after_seq: 0, max_count: 10 });
  assert.equal(answer.status, "ok");
  assert.equal(answer.more, false);
  const [x, y] = answer.records;
  assert.ok(Date.now() - Date.parse(x.updated_at) < 60_000);
  delete x.updated_at, delete y.updated_at;
  assert.deepEqual(x, { id: a, rev: 2, seq: 3, write_id: second.write_id, deleted: false, body: second.body });
  assert.deepEqual(y, { id: b, rev: 2, seq: 4, write_id: gone.write_id, deleted: true, body: null });
  const after = await s.ok(me, "hello");
  assert.equal(after.bytes_used, 300);
  assert.equal(after.last_seq, 4);
  // A deleted record can come back.
  assert.deepEqual(await s.put(me, b, 2), { status: "saved", rev: 3, seq: 5 });
});

test("changes comes in parts", async () => {
  const me = await s.person();
  for (let i = 0; i < 7; i++) await s.put(me, newId(), 0);
  const part = (after_seq, max_count) => s.ok(me, "changes", { epoch: me.epoch, after_seq, max_count });
  const seqs = (answer) => [answer.records.map((r) => r.seq), answer.more];
  assert.deepEqual(seqs(await part(0, 3)), [[1, 2, 3], true]);
  assert.deepEqual(seqs(await part(3, 4)), [[4, 5, 6, 7], false]);
  assert.deepEqual(seqs(await part(6, 1)), [[7], false]);
  assert.deepEqual(seqs(await part(7, 5)), [[], false]);
  // Three of 3 MiB are more than 8 MiB; one of 8 MiB comes alone.
  const big = await s.person();
  for (let i = 0; i < 3; i++) await s.put(big, newId(), 0, { body: bytes(3 * 2 ** 20) });
  await s.put(big, newId(), 0, { body: bytes(8 * 2 ** 20) });
  const read = (after_seq) => s.ok(big, "changes", { epoch: big.epoch, after_seq, max_count: 100 });
  assert.deepEqual(seqs(await read(0)), [[1, 2], true]);
  assert.deepEqual(seqs(await read(2)), [[3], true]);
  assert.deepEqual(seqs(await read(3)), [[4], false]);
});

test("reset and deletion leave nothing behind", async () => {
  const [me, other] = await Promise.all([s.person(), s.person()]);
  for (const person of [me, other]) for (let i = 0; i < 3; i++) await s.put(person, newId(), 0);
  const old = me.epoch;
  assert.equal((await s.ok(me, "reset_account", { epoch: randomUUID(), new_key_check: bytes(32) })).status, "wrong_epoch");
  assert.equal((await s.all(me)).length, 3);
  const check = bytes(32);
  const answer = await s.ok(me, "reset_account", { epoch: old, new_key_check: check });
  assert.equal(answer.status, "reset");
  assert.notEqual(answer.epoch, old);
  assert.equal(await s.sql(`select count(*) from lectern.record where user_id = '${me.id}'`), "0");
  assert.equal((await s.ok(me, "put", s.write(me, newId(), 0))).status, "wrong_epoch");
  assert.equal((await s.ok(me, "changes", { epoch: old, after_seq: 0, max_count: 5 })).status, "wrong_epoch");
  assert.equal((await s.ok(me, "reset_account", { epoch: old, new_key_check: check })).status, "wrong_epoch");
  me.epoch = answer.epoch;
  assert.deepEqual(await s.ok(me, "hello"), { protocol: 1, epoch: me.epoch, key_check: check, last_seq: 0, bytes_used: 0, bytes_allowed: 2 ** 30 });
  assert.deepEqual(await s.put(me, newId(), 0), { status: "saved", rev: 1, seq: 1 });

  const second = await s.signIn(me.email); // another Mac of the same person
  assert.ok((await s.traces(me.id, me.email)).length >= 5);
  assert.deepEqual(await s.ok(me, "delete_account"), { status: "deleted" });
  assert.deepEqual(await s.traces(me.id, me.email), []);
  // Neither Mac's token does anything now, although both are valid for an hour.
  for (const token of [me.token, second.token])
    for (const [name, args] of [["hello", {}], ["start_account", { key_check: check }], ["put", s.write(me, newId(), 0)],
      ["changes", { epoch: me.epoch, after_seq: 0, max_count: 5 }], ["reset_account", { epoch: me.epoch, new_key_check: check }], ["delete_account", {}]]) {
      const { status, value } = await s.call({ token }, name, args);
      assert.equal(status, 401, name);
      assert.equal(value.code, "signed_out");
    }
  assert.equal((await s.post("/auth/v1/token?grant_type=refresh_token", { refresh_token: second.refresh })).status, 401);
  assert.deepEqual(await s.traces(me.id, me.email), []);
  assert.equal((await s.all(other)).length, 3);
  // The address can start again, as someone new.
  const again = await s.signIn(me.email);
  assert.notEqual(again.id, me.id);
  assert.equal((await s.ok(again, "hello")).epoch, null);
});

test("nobody reaches another person's data", async () => {
  const [victim, thief] = await Promise.all([s.person(), s.person()]);
  const id = newId();
  await s.put(victim, id, 0);
  await s.put(victim, newId(), 0);
  const before = JSON.stringify(await s.all(victim));
  const claims = decode(victim.token);
  const now = Math.floor(Date.now() / 1000);
  const { privateKey: wrongKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const [head, body, signature] = thief.token.split(".");
  const part = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const hmacText = `${part({ alg: "HS256", typ: "JWT" })}.${part(claims)}`;
  const tokens = {
    "another person's": thief.token,
    expired: s.makeToken({ ...claims, iat: now - 7200, exp: now - 3600 }),
    "signed with a wrong key": s.makeToken(claims, { key: wrongKey }),
    unsigned: s.makeToken(claims, { key: null, header: { alg: "none" } }),
    "changed after signing": [head, part({ ...decode(thief.token), sub: victim.id }), signature].join("."),
    "signed with the public key": `${hmacText}.${createHmac("sha256", s.secrets.JWT_JWKS).update(hmacText).digest("base64url")}`,
    "for another audience": s.makeToken({ ...claims, aud: "other" }),
    "of a session that never was": s.makeToken({ ...claims, session_id: randomUUID() }),
    "of the victim with the thief's session": s.makeToken({ ...claims, session_id: decode(thief.token).session_id }),
    none: undefined,
  };
  // The maker of these tokens works: one with the right claims is accepted.
  assert.equal((await s.call({ token: s.makeToken(claims) }, "hello")).status, 200);

  const rest = `http://${await s.docker("inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", s.container("rest"))}:3000`;
  for (const [kind, token] of Object.entries(tokens)) {
    const calls = [
      ["hello", {}], ["changes", { epoch: victim.epoch, after_seq: 0, max_count: 100 }],
      ["put", s.write(victim, id, 1)], ["put", { ...s.write(victim, id, 1, { deleted: true }), body: null }],
      ["put", s.write(victim, newId(), 0)], ["reset_account", { epoch: victim.epoch, new_key_check: bytes(32) }],
      ["start_account", { key_check: bytes(32) }],
    ];
    if (token !== thief.token) calls.push(["delete_account", {}]);
    for (const [name, args] of calls) {
      const { status, value } = await s.call({ token }, name, args);
      if (token === thief.token) {
        assert.equal(status, 200);
        if (name === "hello") assert.deepEqual([value.epoch, value.last_seq, value.bytes_used], [thief.epoch, 0, 0]);
        else assert.equal(value.status, name === "start_account" ? "exists" : "wrong_epoch", name);
      } else assert.equal(status, 401, `${kind}: ${name} ${JSON.stringify(value)}`);
    }
    // Naming the victim as an argument doesn't help.
    assert.notEqual((await s.call({ token }, "hello", { user_id: victim.id })).status, 200);
    for (const table of ["record", "account", "setting", "calls", "users"])
      for (const method of ["GET", "POST", "PATCH", "DELETE"]) {
        assert.equal((await s.post(`/rest/v1/${table}`, {}, { token, method })).status, 404);
        // Past the gateway, straight at PostgREST, naming each schema
        for (const profile of [undefined, "public", "lectern", "auth"]) {
          const headers = { "Content-Type": "application/json", ...(token && { Authorization: `Bearer ${token}` }), ...(profile && { "Accept-Profile": profile, "Content-Profile": profile }) };
          const { status } = await fetch(`${rest}/${table}`, { method, headers, body: method === "GET" ? undefined : "{}" });
          assert.ok(status >= 400 && status < 500, `${kind}: ${method} ${profile}.${table} ${status}`);
        }
      }
  }
  assert.equal(JSON.stringify(await s.all(victim)), before);

  // In the database itself, as the role a request runs with
  const as = (role, text) => s.sql(`begin; ${text.grant ?? ""} set local role ${role}; select set_config('request.jwt.claims', '${JSON.stringify(claims)}', true); ${text.query ?? text}`);
  for (const role of ["anon", "authenticated"])
    for (const query of ["select * from lectern.record", "select count(*) from lectern.account", "delete from lectern.record",
      "select lectern.enter()", "select lectern.setting_value('bytes_per_person')", "select * from auth.users", "select * from auth.sessions"])
      await assert.rejects(as(role, query), /permission denied/, `${role}: ${query}`);
  await assert.rejects(as("anon", "select public.hello()"), /permission denied/);
  // The second barrier: were the tables opened by mistake, row-level security still shows nothing.
  const grant = "grant usage on schema lectern to authenticated; grant all on all tables in schema lectern to authenticated;";
  for (const table of ["record", "account", "calls", "setting"])
    assert.equal((await as("authenticated", { grant, query: `select count(*) from lectern.${table};` })).split("\n").pop(), "0");
  // Every function that runs with raised rights has a fixed search_path and is closed to anon.
  assert.equal(await s.sql(`select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'lectern'::regnamespace)
    and (not coalesce('search_path=""' = any (p.proconfig), false) or has_function_privilege('anon', p.oid, 'execute'))`), "0");
});

test("the gateway opens nothing else", async () => {
  const me = await s.person();
  const get = (path, more) => s.post(path, {}, { token: me.token, ...more });
  for (const path of ["/", "/rest/v1/", "/rest/v1/rpc/enter", "/rest/v1/rpc/hello/", "/rest/v1/rpc/graphql", "/graphql/v1", "/auth/v1/signup", "/auth/v1/recover",
    "/auth/v1/magiclink", "/auth/v1/user", "/auth/v1/admin/users", "/auth/v1/settings", "/auth/v1/invite", "/auth/v1/token?grant_type=password",
    "/auth/v1/token?grant_type=pkce", "/auth/v1/otp/../admin/users", "/auth/v1/%2e%2e/admin/users"])
    assert.equal((await get(path)).status, 404, path);
  assert.equal((await get("/rest/v1/rpc/hello", { method: "GET" })).status, 404);
  assert.equal((await get("/rest/v1/rpc/hello", { apikey: null })).status, 401);
  assert.equal((await get("/rest/v1/rpc/hello", { apikey: "sb_publishable_wrong" })).status, 401);
  // On the private network's port, only people on the list
  assert.equal((await get("/rest/v1/rpc/hello", { ip: "100.64.0.9" })).status, 200);
  assert.equal((await get("/rest/v1/rpc/hello", { ip: "100.64.0.9", login: "stranger@example.com" })).status, 403);
  assert.equal((await get("/rest/v1/rpc/hello", { ip: "100.64.0.9", login: "" })).status, 403);
});

test("malformed calls are refused and change nothing", async () => {
  const me = await s.person();
  const good = s.write(me, newId(), 0);
  const cases = [
    { id: good.id.toUpperCase().replace(/^./, "A") }, { id: good.id.slice(1) }, { id: `${good.id}0` }, { id: `${good.id}\n` }, { id: "" }, { id: null }, { id: "../".repeat(21) + "a" },
    { base_rev: -1 }, { base_rev: null }, { base_rev: "x" }, { base_rev: 1.5 }, { base_rev: "9223372036854775808" },
    { write_id: null }, { write_id: "nonsense" }, { epoch: "nonsense" }, { deleted: null }, { deleted: true }, { body: null }, { body: "" },
    { body: "not base64!" }, { body: "AAA" }, { body: "AA=A" }, { body: "=AAA" }, { body: "QUJD\nQUJD" }, { body: "QUJD " }, { body: "QUJ-" }, { body: "ÄÖÜ=" }, { body: 5, deleted: true },
  ];
  for (const change of cases) {
    const { status, value } = await s.call(me, "put", { ...good, ...change });
    assert.equal(status, 400, `${JSON.stringify(change)} ${JSON.stringify(value)}`);
  }
  assert.equal((await s.ok(me, "put", { ...good, epoch: null })).status, "wrong_epoch");
  for (const args of [{ after_seq: -1, max_count: 5 }, { after_seq: null, max_count: 5 }, { after_seq: 0, max_count: 0 }, { after_seq: 0, max_count: 1001 }, { after_seq: 0, max_count: null }])
    assert.equal((await s.call(me, "changes", { epoch: me.epoch, ...args })).status, 400);
  for (const key of [null, "", "?", bytes(1025)]) {
    assert.equal((await s.call(me, "start_account", { key_check: key })).status, 400);
    assert.equal((await s.call(me, "reset_account", { epoch: me.epoch, new_key_check: key })).status, 400);
  }
  for (const raw of ["", "{", "[]", "null", "\0"]) assert.ok((await s.call(me, "put", null, { raw })).status >= 400);
  assert.deepEqual(await s.all(me), []);
  assert.deepEqual(await s.put(me, good.id, 0), { status: "saved", rev: 1, seq: 1 });
});

test("sizes", async () => {
  const me = await s.person();
  const most = 8 * 2 ** 20;
  assert.equal((await s.put(me, newId(), 0, { body: bytes(most) })).status, "saved");
  assert.equal((await s.put(me, newId(), 0, { body: bytes(most + 1) })).status, "too_big");
  assert.equal((await s.put(me, newId(), 0, { body: bytes(13 * 2 ** 20) })).status, "too_big"); // the gateway's answer
  assert.equal((await s.call(me, "hello", { filler: bytes(13 * 2 ** 20) })).status, 413);
  const hello = await s.ok(me, "hello");
  assert.deepEqual([hello.last_seq, hello.bytes_used], [1, most]);
  const [record] = await s.all(me);
  assert.equal(Buffer.from(record.body, "base64").length, most);
});

test("two Macs at once", async () => {
  const me = await s.signIn();
  const mac = await s.signIn(me.email);
  assert.equal(mac.id, me.id);
  const starts = await Promise.all(Array.from({ length: 10 }, (_, i) => s.ok(i % 2 ? me : mac, "start_account", { key_check: bytes(32) })));
  assert.deepEqual(starts.map((a) => a.status).sort(), [...Array(9).fill("exists"), "started"]);
  me.epoch = mac.epoch = starts.find((a) => a.epoch).epoch;
  assert.equal((await s.ok(me, "hello")).epoch, me.epoch);
  const id = newId();
  for (let rev = 0; rev < 15; rev++) {
    const answers = await Promise.all([me, mac, me, mac].map((who) => s.put(who, id, rev)));
    const saved = answers.filter((a) => a.status === "saved");
    assert.equal(saved.length, 1);
    assert.deepEqual(answers.filter((a) => a.status === "conflict"), Array(3).fill({ status: "conflict", rev: rev + 1, seq: saved[0].seq }));
  }
  // The same write sent twice at once is saved once.
  const write = s.write(me, newId(), 0);
  const [a, b] = await Promise.all([s.ok(me, "put", write), s.ok(mac, "put", write)]);
  assert.deepEqual(a, b);
  assert.equal(a.rev, 1);
  // Resets at once: one wins, and nothing of the old epoch is saved after it.
  const [resets, puts] = [[], []];
  await Promise.all(Array.from({ length: 12 }, async (_, i) => i % 4
    ? puts.push(await s.put(me, newId(), 0)) : resets.push(await s.ok(mac, "reset_account", { epoch: me.epoch, new_key_check: bytes(32) }))));
  assert.equal(resets.filter((r) => r.status === "reset").length, 1);
  assert.equal(await s.sql(`select count(*) from lectern.record where user_id = '${me.id}'`), "0");
});

test("a reader misses nothing while many write", async () => {
  const people = await Promise.all([s.person(), s.person()]);
  await Promise.all(people.map(async (me) => {
    const total = 400;
    const ids = Array.from({ length: total }, newId);
    let next = 0;
    let writing = true;
    const saved = new Map();
    const writers = Promise.all(Array.from({ length: 16 }, async () => {
      while (next < total) {
        const id = ids[next++];
        saved.set(id, (await s.put(me, id, 0, { body: bytes(next % 20 ? 500 : 400_000) })).seq);
      }
    })).then(() => (writing = false));
    const got = [];
    let rounds = 0;
    for (let last = false; !last; rounds++) {
      last = !writing; // one more round after the last write
      const answer = await s.ok(me, "changes", { epoch: me.epoch, after_seq: got.at(-1)?.seq ?? 0, max_count: 7 + (rounds % 20) });
      got.push(...answer.records);
      if (answer.more) last = false;
    }
    await writers;
    assert.deepEqual(got.map((r) => r.seq), Array.from({ length: total }, (_, i) => i + 1));
    for (const r of got) assert.equal(saved.get(r.id), r.seq);
    assert.ok(rounds > 10, `only ${rounds} rounds`);
  }));
});

test("deleting an account while it is written to", async () => {
  for (let round = 0; round < 5; round++) {
    const me = await s.person();
    let on = true;
    const answers = [];
    const writers = Array.from({ length: 8 }, async () => {
      while (on) answers.push((await s.call(me, "put", s.write(me, newId(), 0))).status);
    });
    await sleep(60);
    assert.equal((await s.ok(me, "delete_account")).status, "deleted");
    await sleep(30);
    on = false;
    await Promise.all(writers);
    assert.deepEqual([...new Set(answers)].sort(), [200, 401]);
    assert.deepEqual(await s.traces(me.id, me.email), []);
  }
});

test("the logs have no codes, tokens or bodies", async () => {
  const { found, checked, text } = await s.secretsInLogs();
  assert.ok(checked > 1000);
  assert.ok(text.includes('"route":"put"'));
  assert.ok(!text.includes("@example.com"), "an address is in the log");
  assert.deepEqual(found, []);
});
