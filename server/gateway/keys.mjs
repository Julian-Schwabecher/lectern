// Prints new secrets as lines for the secrets file. Run by "lectern-server init".
import { generateKeyPairSync, randomBytes, randomUUID } from "node:crypto";

const secret = () => randomBytes(32).toString("hex");
const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
const { d, ...open } = privateKey.export({ format: "jwk" });
const shared = { ...open, kid: randomUUID(), alg: "ES256", use: "sig" };

console.log(`POSTGRES_PASSWORD=${secret()}
AUTH_DB_PASSWORD=${secret()}
REST_DB_PASSWORD=${secret()}
JWT_SECRET=${secret()}
JWT_KEYS='${JSON.stringify([{ ...shared, d, key_ops: ["sign", "verify"] }])}'
JWT_JWKS='${JSON.stringify({ keys: [{ ...shared, key_ops: ["verify"] }] })}'
PUBLISHABLE_KEY=sb_publishable_${randomBytes(24).toString("base64url")}
BACKUP_KEY=${secret()}`);
