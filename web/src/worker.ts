import { PGlite } from '@electric-sql/pglite';
import check from '../../sql/check.sql?raw';
import computer from '../../sql/computer.sql?raw';
import decode from '../../sql/decode.sql?raw';
import flow from '../../sql/flow.sql?raw';
import keys from '../../sql/keys.sql?raw';
import processor from '../../sql/processor.sql?raw';
import questions from '../../sql/questions.sql?raw';
import tables from '../../sql/tables.sql?raw';
import { load, type Recording } from './load.ts';
import { type Answer, run, type Variables } from './psql.ts';

export type Request = { id: number; open: string } | { id: number; ask: string; variables: Variables };
export type Reply = { id: number; say: string } | { id: number; answers: Answer[] } | { id: number; error: string };

const reply = (message: Reply): void => postMessage(message);
let db: PGlite | undefined;

/** A whole file. When the connection breaks off, it tries again. */
async function fetched(file: string): Promise<Blob> {
    for (let tries = 1; ; tries++) {
        try {
            const response = await fetch(new URL(`../${file}`, location.href));
            if (response.ok) return await response.blob();
            throw new Error(`the server says ${response.status}`);
        } catch (error) {
            if (tries === 3) throw new Error(`${file} did not arrive, ${error instanceof Error ? error.message : error}`);
        }
    }
}

async function open(id: number, crash: string): Promise<void> {
    const say = (what: string): void => reply({ id, say: what });
    say('Starting PostgreSQL');
    const [ready, recording] = await Promise.all([
        fetched('empty.bin').then((loadDataDir) => PGlite.create({ loadDataDir })),
        fetched(`${crash}.bin`).then((file) => new Response(file.stream().pipeThrough(new DecompressionStream('gzip'))).json() as Promise<Recording>),
    ]);
    await load(ready, crash, { check, computer, decode, flow, keys, processor, questions, tables }, recording, say);
    db = ready;
}

async function ask(sql: string): Promise<Answer[]> {
    if (!db) throw new Error('The database is not there yet.');
    return (await db.exec(sql, { rowMode: 'array' })).map((r) => ({ fields: r.fields.map((f) => f.name), rows: r.rows as unknown as unknown[][] }));
}

/** One after the other, in the order in which they came. */
let before: Promise<void> = Promise.resolve();
addEventListener('message', ({ data }: MessageEvent<Request>) => {
    before = before.then(async () => {
        try {
            if ('open' in data) await open(data.id, data.open);
            reply({ id: data.id, answers: 'ask' in data ? await run(ask, data.ask, data.variables) : [] });
        } catch (error) {
            // A failed statement may have left a transaction open.
            await db?.exec('rollback').catch(() => {});
            reply({ id: data.id, error: error instanceof Error ? error.message : String(error) });
        }
    });
});
