/** The page as `npm run build` left it, in a real browser: `npm run test:page`. Takes the Chrome in $CHROME, or `google-chrome`. */
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join, normalize } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const TYPES: Record<string, string> = { html: 'text/html', js: 'text/javascript', css: 'text/css', wasm: 'application/wasm', txt: 'text/plain' };
const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const server = createServer(({ url }, response) => {
    const file = normalize(url === '/' ? '/index.html' : url!.replace(/\?.*/, ''));
    try {
        response.setHeader('content-type', TYPES[file.split('.').at(-1)!] ?? 'application/octet-stream');
        response.end(readFileSync(join(dist, file)));
    } catch {
        response.writeHead(404).end();
    }
}).listen(0, '127.0.0.1');
await new Promise((resolve) => server.once('listening', resolve));

const profile = mkdtempSync(join(tmpdir(), 'hindsight-'));
const chrome = spawn(process.env['CHROME'] ?? 'google-chrome', ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', 'about:blank']);
const ended = new Promise((resolve) => chrome.once('close', resolve));
after(async () => {
    server.close();
    chrome.kill();
    await ended;
    rmSync(profile, { recursive: true, force: true });
});
const address = await new Promise<string>((resolve, reject) => {
    let said = '';
    chrome.once('error', reject);
    chrome.stderr.on('data', (some) => {
        const found = /ws:\/\/([^/\s]+)\S+/.exec((said += some));
        if (found) resolve(found[1]!);
    });
});

// Chrome's own protocol: a request with a number, and an answer with the same one
interface Target {
    type: string;
    webSocketDebuggerUrl: string;
}
let first: Target | undefined;
while (!first) first = ((await (await fetch(`http://${address}/json`)).json()) as Target[]).find((t) => t.type === 'page');
const socket = new WebSocket(first.webSocketDebuggerUrl);
await new Promise((resolve) => socket.addEventListener('open', resolve));
const waiting = new Map<number, (answer: any) => void>();
socket.addEventListener('message', ({ data }) => {
    const { id, result, error } = JSON.parse(data);
    waiting.get(id)?.(result ?? { exceptionDetails: error });
    waiting.delete(id);
});
let last = 0;
const call = (method: string, params = {}): Promise<any> =>
    new Promise((resolve) => (waiting.set(++last, resolve), socket.send(JSON.stringify({ id: last, method, params }))));
async function evaluate<T>(expression: string): Promise<T> {
    const { result, exceptionDetails } = await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    assert.equal(exceptionDetails, undefined, `${expression}: ${JSON.stringify(exceptionDetails)}`);
    return result.value;
}
const wait = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));
async function until(condition: string, seconds = 240): Promise<void> {
    for (const began = Date.now(); !(await evaluate<boolean>(condition)); await wait(100))
        assert.ok(Date.now() - began < seconds * 1000, `after ${seconds} s still not: ${condition}`);
}

const text = (id: string): Promise<string> => evaluate(`document.getElementById('${id}').textContent`);
const press = (selector: string, n = 0): Promise<void> => evaluate(`void document.querySelectorAll('${selector}')[${n}].click()`);
const width = (pixels: number): Promise<void> => call('Emulation.setDeviceMetricsOverride', { width: pixels, height: 800, deviceScaleFactor: 1, mobile: pixels < 500 });
const LOADED = `document.getElementById('wait').hidden && !document.getElementById('moment').hidden`;
const IDLE = `document.getElementById('stop').hidden && !document.getElementById('took').textContent.includes('working')`;
/** The answer to a question, as rows of texts. */
async function ask(sql: string): Promise<string[][]> {
    await evaluate(`void (document.getElementById('sql').value = ${JSON.stringify(sql)})`);
    await press('#run');
    await until(IDLE);
    return evaluate(`[...document.querySelectorAll('#answer tbody tr')].map((r) => [...r.cells].map((c) => c.textContent))`);
}
async function fits(): Promise<void> {
    await until(LOADED);
    for (const pixels of [390, 360, 320]) {
        await width(pixels);
        assert.ok(await evaluate('document.documentElement.scrollWidth <= document.documentElement.clientWidth'), `at ${pixels} pixels one has to scroll sideways`);
    }
    await width(1300);
}

test('the page', async (t) => {
    await width(1300);
    await call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] });
    await call('Page.navigate', { url: `http://127.0.0.1:${(server.address() as AddressInfo).port}/` });
    await until(`document.querySelectorAll('#questions button').length > 0`);

    await t.test('one cannot ask before there is a database', async () => {
        const possible = `[...document.querySelectorAll('#questions button, #run')].filter((b) => !b.disabled).length`;
        assert.equal(await evaluate(possible), 0);
        await until(LOADED);
        assert.equal(await evaluate(possible), 11);
    });

    await t.test('the first crash fits on a phone', fits);

    await t.test('the legend counts what the check counts', async () => {
        const [steps] = await ask(`select checked from checked where what = 'steps'`);
        const [red] = await ask(`select count(*) - 1 from effects((select min(t) from outside), (select max(t) from step), decisions => false)`);
        const legend = await text('legend');
        assert.ok(legend.startsWith(`${steps![0]} instructions, `) && legend.includes(` ${red![0]} in all.`), `${legend} (${steps}, ${red})`);
    });

    // The moment whose value was read most often
    const [most] = await ask(`select source as t, count(distinct (t, via)) as readers from flow where via <> 'path' and source > 0 group by 1 order by 2 desc limit 1`);

    await t.test('without motion, the way from an answer to its moment is a jump', async () => {
        const [soon, later] = await evaluate<number[]>(`(async () => {
            const button = document.querySelector('#answer td button');
            button.scrollIntoView({ behavior: 'instant', block: 'center' });
            button.click();
            const soon = scrollY;
            await new Promise((next) => setTimeout(next, 1000));
            return [soon, scrollY];
        })()`);
        assert.equal(soon, later);
        await until(`document.getElementById('moment-title').textContent.startsWith('Instruction ${most![0]},')`);
    });

    await t.test('a value with many readers says how many', async () => {
        const readers = Number(most![1]!.replaceAll(',', ''));
        assert.ok(readers > 6 && (await text('to')).endsWith(`and ${(readers - 6).toLocaleString('en')} more`), `${readers} readers, ${await text('to')}`);
    });

    await t.test('the button to stop is there as long as PostgreSQL works', async () => {
        await press('#questions button', 0);
        await press('#questions button', 6);
        for (;;) {
            const [works, stops] = await evaluate<boolean[]>(`[document.getElementById('took').textContent.includes('working'), !document.getElementById('stop').hidden]`);
            if (!works && !stops) break;
            assert.ok(stops, 'it works, and cannot be stopped');
            await wait(50);
        }
        assert.match(await text('answer'), /for nothing/);
    });

    for (const n of [2, 1])
        await t.test(`crash ${n + 1} fits on a phone`, async () => {
            await press('#crashes button', n);
            await fits();
        });

    await t.test('the notice of PostgreSQL is there', async () => {
        const texts = await evaluate<string[]>(`Promise.all([...document.querySelectorAll('footer a[href^="./"]')].map(async (a) => (await fetch(a.href)).text()))`);
        assert.match(texts[0]!, /Apache License/);
        assert.match(texts[1]!, /PostgreSQL Global Development Group[^]*IN NO EVENT SHALL THE UNIVERSITY OF CALIFORNIA/);
    });

    await t.test('back leads to the crash before', async () => {
        const state = `[location.hash, document.getElementById('why-title').textContent, [...document.querySelectorAll('#crashes button')].findIndex((b) => b.ariaPressed === 'true')]`;
        assert.deepEqual(await evaluate(state), ['#crash2', 'Why it crashed: a pointer that points elsewhere', 1]);
        await evaluate('history.back()');
        await until(`location.hash === '#crash3'`);
        await wait(300);
        assert.deepEqual(await evaluate(state), ['#crash3', 'Why it crashed: a stack that moved by 64 bytes', 2]);
    });
});
