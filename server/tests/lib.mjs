// A throwaway server with made-up people, and the requests the Mac makes.
import { execFile, spawn } from "node:child_process";
import { createPrivateKey, randomBytes, randomUUID, sign } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const exec = promisify(execFile);
const script = join(import.meta.dirname, "..", "lectern-server");
export const LOGIN = "tester@example.com";
export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
export const newId = () => randomBytes(32).toString("hex");
export const bytes = (size) => randomBytes(size).toString("base64");

const LOOSE = `
LIMIT_CODES_PER_ADDRESS=1000/60
LIMIT_CODES_PER_IP=1000/60
LIMIT_WRONG_CODES_PER_ADDRESS=1000/60
LIMIT_WRONG_CODES_PER_IP=1000/60
LIMIT_REQUESTS_PER_IP=1000000/60
LIMIT_EMAILS_PER_HOUR=1000
CODE_ANSWER_MS=1
`;

export class Server {
  // With shippedLimits the limits are those of config/limits.env.
  static async start(name, { shippedLimits = false, change = "" } = {}) {
    const server = new Server();
    server.home = mkdtempSync(join(tmpdir(), "lectern-test-"));
    server.project = `lectern-test-${name}-${process.pid}`;
    const limits = readFileSync(join(import.meta.dirname, "..", "config", "limits.env"), "utf8");
    writeFileSync(join(server.home, "limits.env"), limits + (shippedLimits ? "" : LOOSE) + change);
    server.env = {
      ...process.env, LECTERN_SERVER_HOME: server.home, LECTERN_PROJECT: server.project,
      LECTERN_BACKUPS: join(server.home, "backups"), LECTERN_LIMITS: join(server.home, "limits.env"),
      LOCAL_PORT: "0", TAILNET_PORT: "0", MAIL_PORT: "0",
    };
    server.seen = new Set(); // codes, tokens and bodies, none of which may show up in a log
    try {
      await server.run("init");
      const file = join(server.home, "secrets.env");
      writeFileSync(file, readFileSync(file, "utf8").replace("TAILNET_LOGINS=", `TAILNET_LOGINS=someone@example.com,${LOGIN}`));
      server.secrets = Object.fromEntries(readFileSync(file, "utf8").trim().split("\n")
        .map((line) => [line.slice(0, line.indexOf("=")), line.slice(line.indexOf("=") + 1).replace(/^'|'$/g, "")]));
      await server.run("start");
      await server.findPorts();
    } catch (error) {
      await server.remove();
      throw error;
    }
    return server;
  }
  async run(...args) {
    const { stdout, stderr } = await exec(script, args, { env: this.env, maxBuffer: 1 << 28 });
    return args[0] === "logs" ? stdout + stderr : stdout;
  }
  runWithInput(input, ...args) {
    return new Promise((resolve) => {
      const child = spawn(script, args, { env: this.env });
      let output = "";
      child.stdout.on("data", (d) => (output += d));
      child.stderr.on("data", (d) => (output += d));
      child.on("close", (code) => resolve({ code, output }));
      child.stdin.on("error", () => {});
      child.stdin.end(input);
    });
  }
  async sql(text) {
    const { code, output } = await this.runWithInput(text, "sql", "-At");
    if (code) throw new Error(output);
    return output.trim();
  }
  container = (service) => `${this.project}-${service}-1`;
  async docker(...args) {
    return (await exec("docker", args)).stdout.trim();
  }
  async findPorts() {
    const port = async (service, inside) => (await this.docker("port", this.container(service), String(inside))).split(":").pop();
    [this.local, this.tailnet, this.mail] = await Promise.all([port("gateway", 8000), port("gateway", 8001), port("mail", 8025)]);
    for (let i = 0; i < 100; i++) {
      const answer = await this.post("/rest/v1/rpc/hello", {}).catch(() => null);
      if (answer?.value?.code === "42501") return;
      await sleep(100);
    }
    throw new Error("The functions don't answer.");
  }
  async post(path, body, { token, ip, login = LOGIN, headers = {}, apikey = this.secrets.PUBLISHABLE_KEY, method = "POST", raw } = {}) {
    if (token) this.seen.add(token);
    if (body?.body?.length > 40) this.seen.add(body.body.slice(0, 40));
    const all = { "Content-Type": "application/json", ...headers };
    if (apikey) all.apikey = apikey;
    if (token) all.Authorization = `Bearer ${token}`;
    if (ip) Object.assign(all, { "X-Forwarded-For": ip, "Tailscale-User-Login": login });
    const response = await fetch(`http://127.0.0.1:${ip ? this.tailnet : this.local}${path}`, {
      method, headers: all, body: method === "GET" ? undefined : (raw ?? JSON.stringify(body)),
    });
    const text = await response.text();
    let value;
    try {
      value = JSON.parse(text);
    } catch {
      value = text;
    }
    for (const key of ["access_token", "refresh_token"]) if (value?.[key]) this.seen.add(value[key]);
    return { status: response.status, value, headers: response.headers };
  }
  call(person, name, args = {}, more = {}) {
    return this.post(`/rest/v1/rpc/${name}`, args, { token: person?.token, ...more });
  }
  // The answer of a call that has to work.
  async ok(person, name, args, more) {
    const { status, value } = await this.call(person, name, args, more);
    if (status !== 200) throw new Error(`${name}: ${status} ${JSON.stringify(value)}`);
    return value;
  }
  askCode(email, more) {
    return this.post("/auth/v1/otp", { email }, more);
  }
  // The code of the newest email to an address.
  async code(email, count = 1) {
    for (let i = 0; i < 50; i++) {
      const found = await (await fetch(`http://127.0.0.1:${this.mail}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json();
      if (found.messages.length >= count) {
        const message = await (await fetch(`http://127.0.0.1:${this.mail}/api/v1/message/${found.messages[0].ID}`)).json();
        const code = message.Text.match(/\b\d{6}\b/)[0];
        this.seen.add(code);
        return code;
      }
      await sleep(100);
    }
    throw new Error("No email came.");
  }
  verify(email, token, more) {
    return this.post("/auth/v1/verify", { email, token }, more);
  }
  async signIn(email = `${randomUUID()}@example.com`, more) {
    const before = (await (await fetch(`http://127.0.0.1:${this.mail}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json()).messages.length;
    const asked = await this.askCode(email, more);
    if (asked.status !== 200) throw new Error(`No code: ${asked.status}`);
    const { status, value } = await this.verify(email, await this.code(email, before + 1), more);
    if (status !== 200) throw new Error(`Not signed in: ${status} ${JSON.stringify(value)}`);
    return { email, id: value.user.id, token: value.access_token, refresh: value.refresh_token };
  }
  // Someone with an account, ready to save.
  async person() {
    const person = await this.signIn();
    const { status, epoch } = await this.ok(person, "start_account", { key_check: bytes(32) });
    if (status !== "started") throw new Error(status);
    return Object.assign(person, { epoch });
  }
  write(person, id, base_rev, more = {}) {
    return { epoch: person.epoch, id, base_rev, write_id: randomUUID(), deleted: false, body: bytes(200), ...more };
  }
  put(person, id, base_rev, more) {
    return this.ok(person, "put", this.write(person, id, base_rev, more));
  }
  async all(person) {
    const records = [];
    for (;;) {
      const answer = await this.ok(person, "changes", { epoch: person.epoch, after_seq: records.at(-1)?.seq ?? 0, max_count: 100 });
      records.push(...answer.records);
      if (!answer.more) return records;
    }
  }
  // Every place in the database, in any schema, where a text turns up.
  async traces(...texts) {
    const found = await this.sql(`
      create temp table trace (place text);
      do $$ declare t record; hit boolean; begin
        for t in select c.oid::regclass as name from pg_class c join pg_namespace n on n.oid = c.relnamespace
                 where c.relkind in ('r', 'p') and n.nspname not in ('pg_catalog', 'information_schema') and n.nspname not like 'pg_t%' loop
          execute format('select exists (select from %s x where ${texts.map((text) => `x::text ilike ''%%${text}%%''`).join(" or ")})', t.name) into hit;
          if hit then insert into trace values (t.name::text); end if;
        end loop;
      end $$;
      select place from trace order by place;`);
    return found ? found.split("\n") : [];
  }
  // A token of the server's own making, for a test only: any claims, any key.
  makeToken(claims, { key = createPrivateKey({ key: JSON.parse(this.secrets.JWT_KEYS)[0], format: "jwk" }), header = {} } = {}) {
    const part = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const text = `${part({ alg: "ES256", typ: "JWT", kid: JSON.parse(this.secrets.JWT_KEYS)[0].kid, ...header })}.${part(claims)}`;
    return `${text}.${key ? sign("sha256", Buffer.from(text), { key, dsaEncoding: "ieee-p1363" }).toString("base64url") : ""}`;
  }
  // The last step of each suite.
  async secretsInLogs() {
    const logs = await this.run("logs", "--no-color");
    const inside = await this.docker("exec", this.container("db"), "sh", "-c", "find /var/log /var/lib/postgresql/data/log -type f -size -50M 2>/dev/null | xargs -r cat 2>/dev/null; true");
    const text = logs + inside;
    const parts = [...this.seen].flatMap((s) => (s.startsWith("eyJ") ? s.split(".").slice(1).filter(Boolean) : [s]));
    // A code has six digits, which a time or a number can contain too, so it has to stand alone.
    const found = parts.filter((s) => (/^\d{6}$/.test(s) ? new RegExp(`(?<![\\d.])${s}(?!\\d)`).test(text) : text.includes(s)));
    return { found, checked: parts.length, lines: text.split("\n").length, text };
  }
  async remove() {
    await this.run("compose", "down", "-v", "--timeout", "2").catch(() => {});
    rmSync(this.home, { recursive: true, force: true });
  }
}
