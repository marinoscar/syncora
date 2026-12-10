// Writes schema/snapshot.schema.json from the built contract (run `npm run build` first; `npm run schema` does both).
import { mkdirSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { buildSnapshotJsonSchema } = require('../dist/index.js');
const target = join(dirname(fileURLToPath(import.meta.url)), '..', 'schema', 'snapshot.schema.json');
mkdirSync(dirname(target), { recursive: true });
writeFileSync(target, `${JSON.stringify(buildSnapshotJsonSchema(), null, 2)}\n`);
console.log(`wrote ${target}`);
