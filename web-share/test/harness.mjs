// Loads src/index.js the way Wrangler would (text imports inlined) and
// backs D1 with an in-memory SQLite database carrying every migration.
import { readFileSync, readdirSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

const src = name => new URL(`../src/${name}`, import.meta.url);

export async function loadWorker() {
  let source = readFileSync(src("index.js"), "utf8");
  source = source.replace(/import (\w+) from "\.\/([\w.-]+\.(?:html|css|txt))";/g,
    (_, name, file) => `const ${name} = ${JSON.stringify(readFileSync(src(file), "utf8"))};`);
  source = source.replace(/"\.\/([\w-]+\.js)"/g, (_, file) => JSON.stringify(src(file).href));
  const module = await import("data:text/javascript;base64," + Buffer.from(source).toString("base64"));
  return module.default;
}

/// `beforeMigration(db, file)` runs before each migration file, to seed
/// rows a data migration reads (0007's team_grant_teams snapshot).
export function makeEnv({ beforeMigration } = {}) {
  const db = new DatabaseSync(":memory:");
  const migrations = new URL("../migrations/", import.meta.url);
  for (const file of readdirSync(migrations).sort()) {
    beforeMigration?.(db, file);
    db.exec(readFileSync(new URL(file, migrations), "utf8"));
  }
  const env = {
    SYNC_BUCKET: memoryBucket(),
    CREATE_RATE_LIMITER: { limit: async () => ({ success: true }) },
    DB: {
      prepare(sql) {
        return {
          bind(...args) {
            const statement = db.prepare(sql);
            return {
              run: async () => statement.run(...args),
              first: async () => statement.get(...args) ?? null,
              all: async () => ({ results: statement.all(...args) }),
            };
          },
        };
      },
    },
  };
  return { db, env };
}

/// The slice of the R2 binding the sync API uses, in memory.
export function memoryBucket() {
  const objects = new Map();
  return {
    objects,
    async put(key, bytes) {
      objects.set(key, new Uint8Array(bytes));
      return { key };
    },
    async get(key) {
      const bytes = objects.get(key);
      if (!bytes) return null;
      return { arrayBuffer: async () => bytes.slice().buffer };
    },
    async delete(keys) {
      for (const key of Array.isArray(keys) ? keys : [keys]) objects.delete(key);
    },
    async list({ prefix = "", cursor } = {}) {
      const all = [...objects.keys()].filter(key => key.startsWith(prefix)).sort();
      const start = cursor ? Number(cursor) : 0;
      const page = all.slice(start, start + 2);
      const truncated = start + 2 < all.length;
      return { objects: page.map(key => ({ key })), truncated, cursor: truncated ? String(start + 2) : undefined };
    },
  };
}
