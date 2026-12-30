// What happens when something breaks: a cut connection, a crash, and a restart.
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";
import { Server, bytes, newId, sleep } from "./lib.mjs";

let s;
before(async () => (s = await Server.start("recovery")));
after(() => s?.remove());

test("a cut connection", async () => {
  const me = await s.person();
  const send = (write, share) => new Promise((resolve) => {
    const text = JSON.stringify(write);
    const socket = net.connect(s.local, "127.0.0.1", () => {
      socket.write(`POST /rest/v1/rpc/put HTTP/1.1\r\nHost: x\r\napikey: ${s.secrets.PUBLISHABLE_KEY}\r\nAuthorization: Bearer ${me.token}\r\nContent-Type: application/json\r\nContent-Length: ${text.length}\r\n\r\n`);
      socket.write(text.slice(0, text.length * share), () => setTimeout(() => (socket.destroy(), resolve()), 5));
    });
    socket.on("error", resolve);
  });
  for (const share of [0, 0.3, 0.9, 1, 1, 1]) {
    const write = s.write(me, newId(), 0, { body: bytes(2 ** 20) });
    await send(write, share);
    await sleep(300);
    const saved = await s.sql(`select count(*) from lectern.record where id = '${write.id}'`);
    if (share < 1) assert.equal(saved, "0");
    // Whether it was saved or not, sending it again has the right end.
    const answer = await s.ok(me, "put", write);
    assert.deepEqual([answer.status, answer.rev], ["saved", 1]);
  }
  const records = await s.all(me);
  assert.deepEqual(records.map((r) => r.seq), [1, 2, 3, 4, 5, 6]);
});

test("the database is killed while it is written to", async () => {
  const me = await s.person();
  let on = true;
  let retries = 0;
  // Each writer changes its own record again and again, and repeats a write until it has an answer.
  const writers = Array.from({ length: 8 }, async () => {
    const id = newId();
    let rev = 0;
    let body;
    while (on) {
      const write = s.write(me, id, rev, { body: bytes(50_000) });
      for (;;) {
        const answer = await s.call(me, "put", write).catch(() => null);
        if (answer?.status === 200) {
          assert.deepEqual([answer.value.status, answer.value.rev], ["saved", rev + 1]);
          break;
        }
        retries++;
        await sleep(100);
      }
      rev++;
      body = write.body;
    }
    return { id, rev, body };
  });
  await sleep(1000);
  await s.docker("kill", "--signal", "KILL", s.container("db")); // as when the power goes
  await sleep(500);
  await s.docker("start", s.container("db"));
  await sleep(6000);
  const soFar = retries;
  await s.docker("exec", s.container("db"), "sh", "-c", "kill -9 $(pgrep -f 'postgres: main: authenticator' | head -1)"); // one process, which makes the rest restart
  await sleep(4000);
  on = false;
  const written = await Promise.all(writers);
  assert.ok(soFar > 0 && retries > soFar, `${soFar} then ${retries} retries`);
  const records = new Map((await s.all(me)).map((r) => [r.id, r]));
  for (const { id, rev, body } of written) {
    assert.ok(rev > 3);
    assert.equal(records.get(id).rev, rev);
    assert.equal(records.get(id).body, body);
  }
  assert.match(await s.run("summary"), /accounts with wrong counters 0/);
});

test("everything stops and starts in any order", async () => {
  const me = await s.person();
  await s.put(me, newId(), 0);
  // As after a reboot: Docker starts all containers at once and knows no order.
  const all = ["gateway", "rest", "auth", "mail", "db"].map(s.container);
  await s.docker("kill", ...all);
  for (const name of all) assert.equal(await s.docker("inspect", "-f", "{{.HostConfig.RestartPolicy.Name}}", name), "unless-stopped");
  await s.docker("start", ...all);
  await sleep(1000);
  for (let i = 0; i < 100; i++) {
    await s.findPorts().catch(() => {});
    const health = await fetch(`http://127.0.0.1:${s.local}/health`).then((r) => r.status, () => 0);
    if (health === 200) break;
    await sleep(200);
  }
  assert.equal((await s.all(me)).length, 1);
  await s.signIn();
  assert.equal(await s.sql("select count(*) from supabase_migrations.schema_migrations"), String(readdirSync(join(import.meta.dirname, "..", "migrations")).length));
});

test("the logs have no codes, tokens or bodies, also after a crash", async () => {
  const { found, checked } = await s.secretsInLogs();
  assert.ok(checked > 50);
  assert.deepEqual(found, []);
});
