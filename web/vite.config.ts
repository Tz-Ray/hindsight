import { copyFileSync, readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { PGlite } from '@electric-sql/pglite';
import { defineConfig, type Plugin } from 'vite';
import { TABLES } from './src/load.ts';

/** An empty database, and one file for each recording. The page unpacks them and copies the one into the other. */
function recordings(): Plugin {
    return {
        name: 'recordings',
        async generateBundle() {
            // An empty database takes PostgreSQL longer to make than to unpack.
            const db = await PGlite.create();
            this.emitFile({ type: 'asset', fileName: 'empty.bin', source: new Uint8Array(await (await db.dumpDataDir('gzip')).arrayBuffer()) });
            await db.close();
            for (const crash of ['crash1', 'crash2', 'crash3']) {
                const tables = Object.fromEntries(TABLES.map((t) => [t, readFileSync(new URL(`recordings/${crash}/${t}.copy`, import.meta.url), 'utf8')]));
                this.emitFile({ type: 'asset', fileName: `${crash}.bin`, source: gzipSync(JSON.stringify(tables), { level: 9 }) });
            }
        },
        writeBundle: () => copyFileSync(new URL('node_modules/@electric-sql/pglite/LICENSE', import.meta.url), new URL('dist/PGlite-LICENSE.txt', import.meta.url)),
    };
}

export default defineConfig({
    base: './',
    build: { target: 'es2023', modulePreload: false },
    worker: { format: 'es' },
    optimizeDeps: { exclude: ['@electric-sql/pglite'] },
    plugins: [recordings()],
});
