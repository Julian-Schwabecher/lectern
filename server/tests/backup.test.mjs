// Backups: made, restored, and removed in time.
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Server, bytes, newId } from "./lib.mjs";

let s;
before(async () => (s = await Server.start("backup")));
after(() => s?.remove());

test("backup, restore, and what is removed", async () => {
  const [stays, goes] = await Promise.all([s.person(), s.person()]);
  for (const person of [stays, goes]) for (let i = 0; i < 5; i++) await s.put(person, newId(), 0, { body: bytes(30_000) });
  const folder = s.env.LECTERN_BACKUPS;
  const files = () => readdirSync(folder).sort();
  const live = await s.run("summary");
  await Promise.all([1, 2, 3].map(() => s.run("backup")));
  assert.equal(files().length, 3); // made in the same second, none replaces another
  const [first, ...rest] = files();
  for (const name of rest) rmSync(join(folder, name));
  assert.equal(statSync(join(folder, first)).mode & 0o777, 0o600);
  const raw = readFileSync(join(folder, first));
  assert.ok(!raw.includes(stays.email) && !raw.includes("PGDMP"), "the backup is not encrypted");

  // In a throwaway database it has the same records, to the byte. The live one is not touched.
  // A damaged one, a cut one, and one for another key are noticed.
  const damaged = Buffer.from(raw);
  damaged[Math.floor(raw.length / 2)] ^= 1;
  writeFileSync(join(s.home, "damaged.gpg"), damaged);
  writeFileSync(join(s.home, "cut.gpg"), raw.subarray(0, raw.length - 5000));
  const restored = await s.run("restore-test", join(folder, first));
  for (const line of live.trim().split("\n")) assert.ok(restored.includes(line), `${line}\n${restored}`);
  assert.equal(await s.run("summary"), live);
  for (const name of ["damaged.gpg", "cut.gpg"]) assert.notEqual((await s.runWithInput("", "restore-test", join(s.home, name))).code, 0);
  const file = join(s.home, "secrets.env");
  const secrets = readFileSync(file, "utf8");
  writeFileSync(file, secrets.replace(/^BACKUP_KEY=.*/m, "BACKUP_KEY=wrong"));
  assert.notEqual((await s.runWithInput("", "restore-test", join(folder, first))).code, 0);
  writeFileSync(file, secrets);

  // The daily job: a deleted account is not in the new backup, and the old one goes after 7 days.
  await s.ok(goes, "delete_account");
  const age = (name, days) => utimesSync(join(folder, name), new Date(Date.now() - days * 864e5), new Date(Date.now() - days * 864e5));
  writeFileSync(join(folder, "someone-elses.txt"), "x");
  age("someone-elses.txt", 30);
  age(first, 6.5);
  await s.askCode("never@example.com");
  await s.askCode("today@example.com");
  await s.sql("update auth.users set created_at = now() - interval '2 days' where email = 'never@example.com'");
  await s.run("daily");
  assert.equal(await s.sql("select string_agg(email, ',') from auth.users where email in ('never@example.com', 'today@example.com')"), "today@example.com");
  assert.equal(files().length, 3);
  age(first, 6.999);
  await s.run("prune");
  assert.ok(!existsSync(join(folder, first)));
  const [second] = files();
  assert.ok(existsSync(join(folder, "someone-elses.txt")));

  // Put back for real: everyone gets a new epoch and signs in again.
  const before = await s.all(stays);
  const { key_check } = await s.ok(stays, "hello");
  await s.put(stays, newId(), 0);
  // Changed after the backup, so its rev is ahead of the one that comes back
  assert.equal((await s.put(stays, before[0].id, 1)).rev, 2);
  assert.notEqual((await s.runWithInput("no\n", "restore", join(folder, second))).code, 0);
  assert.equal((await s.all(stays)).length, 6);
  assert.notEqual((await s.runWithInput("replace\n", "restore", join(s.home, "cut.gpg"))).code, 0);
  assert.equal((await s.all(stays)).length, 6); // a damaged backup replaces nothing
  const { code, output } = await s.runWithInput("replace\n", "restore", join(folder, second));
  assert.equal(code, 0, output);
  await s.findPorts();
  assert.equal((await s.call(stays, "hello")).status, 401);
  assert.deepEqual(await s.traces(goes.id, goes.email), []);
  const again = await s.signIn(stays.email);
  assert.equal(again.id, stays.id);
  const { epoch, key_check: sameCheck } = await s.ok(again, "hello");
  assert.equal(sameCheck, key_check);
  assert.notEqual(epoch, stays.epoch);
  again.epoch = epoch;
  const restoredRecords = await s.all(again);
  assert.deepEqual(restoredRecords, before);
  assert.equal(JSON.stringify(restoredRecords), JSON.stringify(before));
  assert.equal((await s.put(again, newId(), 0)).seq, 6);
  // A record has the rev it had in the backup, and goes on from there.
  assert.equal(restoredRecords[0].rev, 1);
  assert.deepEqual(await s.put(again, before[0].id, 2), { status: "conflict", rev: 1, seq: 1 });
  assert.deepEqual(await s.put(again, before[0].id, 1), { status: "saved", rev: 2, seq: 7 });
  // The barriers came back too.
  await assert.rejects(s.sql("set role authenticated; select * from lectern.record"), /permission denied/);
  await assert.rejects(s.sql("set role anon; select public.hello()"), /permission denied/);
  assert.equal(await s.sql("select count(*) from pg_class where relnamespace = 'lectern'::regnamespace and relkind = 'r' and not relrowsecurity"), "0");
});
