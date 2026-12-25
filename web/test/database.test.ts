import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { PGlite } from '@electric-sql/pglite';
import { FILES, load, type Recording, type Sql, TABLES } from '../src/load.ts';
import { CHANGED, MEMORY, RIGHT, TABLES as WHICH } from '../src/more.ts';
import { type Answer, fill, run } from '../src/psql.ts';

const read = (file: string): string => readFileSync(new URL(`../../${file}`, import.meta.url), 'utf8');
const sql = Object.fromEntries(FILES.map((f) => [f, read(`sql/${f}.sql`)])) as Sql;

test('variables are put in, types are left alone', () => {
    assert.equal(fill("select :t::text, '12:30', :other, x::bit(8)", { t: '5' }), "select 5::text, '12:30', :other, x::bit(8)");
});

test('\\gset keeps an answer for the next statement', async () => {
    const asked: string[] = [];
    const answers = await run(
        async (text) => (asked.push(text.trim()), [{ fields: ['t'], rows: [[7]] }]),
        'select 1 as t \\gset flip_\nselect :flip_t + :x;',
        { x: '2' },
    );
    assert.deepEqual(asked, ['select 1 as t', 'select 7 + 2;']);
    assert.equal(answers.length, 1);
    await assert.rejects(run(async () => [], '\\copy a from b'), /does not know \\copy/);
});

for (const n of [1, 2, 3])
    test(`crash ${n}: PostgreSQL in WebAssembly says the same as the one on a server`, async (t) => {
        const recording = Object.fromEntries(TABLES.map((t) => [t, read(`web/recordings/crash${n}/${t}.copy`)])) as Recording;
        const db = await PGlite.create();
        t.after(() => db.close());
        await load(db, `crash${n}`, sql, recording, () => {});
        const ask = async (text: string): Promise<Answer[]> =>
            (await db.exec(text, { rowMode: 'array' })).map((r) => ({ fields: r.fields.map((f) => f.name), rows: r.rows as unknown as unknown[][] }));
        const [why] = await run(ask, read('questions/crash.sql'));
        assert.equal(why!.rows.map((r) => r.map((v) => v ?? '').join('|')).join('\n'), read(`tests/crash${n}.txt`).trimEnd());
        const [checked] = await run(ask, 'select checked, wrong from checked');
        assert.equal(checked!.rows.length, 5);
        for (const [some, wrong] of checked!.rows) assert.ok(Number(some) > 10 && wrong === 0);
        if (n > 1) return;
        for (const question of ['depth', 'flip', 'shared', 'time', 'waste']) assert.ok((await run(ask, read(`questions/${question}.sql`)))[0]!.rows.length > 0, question);
        const page = async (text: string): Promise<unknown[][]> => (await run(ask, text, { t: '15000' }))[0]!.rows;
        assert.deepEqual((await page(MEMORY)).length, 16);
        assert.ok((await page(WHICH)).length > 10);
        assert.deepEqual((await page(CHANGED)).map((r) => r[2]), [0, 1, 0, 0, 0]);
        assert.deepEqual((await page(RIGHT)).map((r) => r[2]), [0, 0, 0, 0, 0]);
    });
