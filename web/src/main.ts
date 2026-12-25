import './style.css';
import { type Crash, CRASHES } from './crashes.ts';
import { Database, Stopped } from './database.ts';
import type { Answer } from './psql.ts';
import { QUESTIONS, WHY } from './questions.ts';

type Child = Node | string;

const $ = <T extends Element = HTMLElement>(id: string): T => document.getElementById(id) as unknown as T;

function h<K extends keyof HTMLElementTagNameMap>(tag: K, props: Partial<HTMLElementTagNameMap[K]> = {}, ...children: Child[]): HTMLElementTagNameMap[K] {
    const element = Object.assign(document.createElement(tag), props);
    element.append(...children);
    return element;
}

function s(tag: string, attributes: Record<string, string | number>, ...children: Child[]): SVGElement {
    const element = document.createElementNS('http://www.w3.org/2000/svg', tag);
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, String(value));
    element.append(...children);
    return element;
}

const arrow = (what: unknown): string => String(what).replaceAll('->', '→');
const count = (n: number): string => n.toLocaleString('en');
/** The kernel's stack has no name in the program. */
const task = (stack: string): string => (stack === 'other' ? 'kernel' : stack);
const LANES = ['kernel', 'world', 'supervisor', 'attitude', 'estimator', 'guidance'];
const LANE = 21;
const TOP = 40;
const LEFT = 86;

interface Link {
    via: string | null;
    t: number;
    at: string;
    text: string;
    what: string;
}

/** Everything about the crash that is open. */
interface Case {
    crash: Crash;
    db: Database;
    /** How many instructions there are. Interrupts and changes from outside are moments too, so `last` is more. */
    steps: number;
    last: number;
    clock: number[]; // by t, in nanoseconds
    turns: { since: number; until: number; stack: string }[];
    chain: Link[];
    /** The moments that computed something from the flipped bit. */
    hit: Set<number>;
}

let open: Case | undefined;
/** The one that is open or on its way. */
let shown: Crash | undefined;
let now = 1;

// ------------------------------------------------------------------------------------------------------------ the strip

const across = (t: number, width: number): number => LEFT + ((t - 1) / Math.max(1, open!.last - 1)) * (width - LEFT - 14);
const down = (stack: string): number => TOP + LANES.indexOf(stack) * LANE + LANE / 2;
const stackAt = (t: number): string => task(open!.turns.find((r) => r.since <= t && t <= r.until)?.stack ?? 'other');
const milliseconds = (t: number): number => ((open!.clock[t] ?? open!.clock[t - 1]!) - open!.clock[flip()]!) / 1e6;
const flip = (): number => open!.chain[0]!.t;
const crashed = (): number => open!.chain.at(-1)!.t;

function drawStrip(): void {
    const svg = $<SVGSVGElement>('lanes');
    if (!open) return;
    const width = svg.clientWidth || 900;
    const height = TOP + LANES.length * LANE + 22;
    svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
    svg.style.height = `${height}px`;
    const parts: SVGElement[] = [];
    LANES.forEach((name, i) => {
        const y = TOP + i * LANE;
        parts.push(s('text', { x: LEFT - 10, y: y + LANE / 2 + 4, class: 'lane' }, name), s('line', { x1: LEFT, x2: width - 14, y1: y + LANE / 2, y2: y + LANE / 2, class: 'rail' }));
    });
    for (const { since, until, stack } of open.turns) {
        const x = across(since, width);
        parts.push(s('rect', { x, y: down(task(stack)) - 7, width: Math.max(1, across(until, width) - x), height: 14, class: 'turn' }));
    }
    // Moments next to each other share a mark, which is as many as one can see.
    const marks = new Set([...open.hit].map((t) => `${Math.round(across(t, width))} ${down(stackAt(t))}`));
    for (const mark of marks) {
        const [x, y] = mark.split(' ').map(Number);
        parts.push(s('rect', { x: x!, y: y! - 7, width: 1, height: 14, class: 'touched' }));
    }
    const points = open.chain.map((c, i) => [across(c.t, width), i === 0 ? TOP - 8 : down(stackAt(c.t))] as const);
    // The wrong value stays where it is until somebody takes it from there.
    parts.push(s('path', { d: `M${points[0]!.join(' ')}${points.slice(1).map(([x, y]) => `H${x}V${y}`).join('')}`, class: 'path' }));
    points.forEach(([cx, cy], i) => {
        if (i > 0 && i < points.length - 1) parts.push(s('circle', { cx, cy, r: 3, class: 'link' }));
    });
    const [first, last] = [points[0]!, points.at(-1)!];
    parts.push(s('circle', { cx: first[0], cy: first[1], r: 5, class: 'end' }), s('text', { x: first[0] - 5, y: first[1] - 11, class: 'note' }, last[0] - first[0] > 280 ? 'the bit flips, and stays in memory' : 'the bit flips'));
    parts.push(s('path', { d: `M${last[0] - 6} ${last[1] - 6}l12 12m0 -12l-12 12`, class: 'cross' }));
    const right = last[0] > width - 120;
    parts.push(s('text', { x: last[0] + (right ? -10 : 0), y: TOP - 19, class: `note ${right ? 'before' : 'middle'}` }, 'crash'));
    const x = across(now, width);
    parts.push(s('line', { x1: x, x2: x, y1: TOP - 14, y2: height - 20, class: 'cursor' }), s('text', { x: Math.min(Math.max(x, LEFT + 40), width - 60), y: height - 5, class: 'reading' }, count(now)));
    svg.replaceChildren(...parts);
    svg.setAttribute('aria-valuemax', String(open.last));
    svg.setAttribute('aria-valuenow', String(now));
    svg.setAttribute('aria-valuetext', `instruction ${count(now)}, ${stackAt(now)}`);
}

// ------------------------------------------------------------------------------------------------------------ the chain

const via = (link: Link): string => (link.via === null ? '' : link.via === 'decided by that' ? 'and this decided what came next' : `through ${link.via}`);

function drawChain(): void {
    const rows: HTMLElement[] = [];
    const { chain } = open!;
    for (let i = 0; i < chain.length; i++) {
        const link = chain[i]!;
        // A loop that comes round again and again is told once.
        let more = 0;
        while (chain[i + more + 1]?.at === link.at && chain[i + more + 1]?.via === chain[i + 1]?.via && chain[i + 1]?.via === 'decided by that') more++;
        const button = h('button', { onclick: () => go(link.t) }, h('b', {}, link.at), h('code', {}, i === 0 ? 'a bit flips' : link.text), h('span', {}, link.what.replace('goes on', 'goes on, no jump')));
        button.dataset['from'] = String(link.t);
        button.dataset['to'] = String(chain[i + more]!.t);
        if (more > 0) button.append(h('i', {}, `and ${more} more times, until ${count(chain[i + more]!.t)}`));
        rows.push(h('li', { className: i === 0 ? 'first' : i + more === chain.length - 1 ? 'last' : '' }, h('small', {}, via(link)), h('time', {}, count(link.t)), button));
        i += more;
    }
    $('chain').replaceChildren(...rows);
}

function markChain(): void {
    for (const button of $('chain').querySelectorAll('button')) {
        const here = Number(button.dataset['from']) <= now && now <= Number(button.dataset['to']);
        if (here) button.setAttribute('aria-current', 'true');
        else button.removeAttribute('aria-current');
    }
}

// ----------------------------------------------------------------------------------------------------------- one moment

const MOMENT = `
select t, at, text, what from story where t between :t - 3 and :t + 3 order by t;
select f.via, min(f.place), place_name(min(f.place)), f.source,
       riscv.hex(case when f.via in ('memory', 'control') then (select loaded from step where t = :t) else min(f.value) end),
       (select l.at || '  ' || l.text from step s join listing l using (pc) where s.t = f.source),
       (select 'changed from outside' from outside o where o.t = f.source)
from flow f where f.t = :t group by f.via, f.source order by f.via = 'path', f.via;
select f.t, f.via, place_name(min(f.place)), (select l.at || '  ' || l.text from step s join listing l using (pc) where s.t = f.t), count(*) over ()
from flow f where f.source = :t and f.via <> 'path' group by f.t, f.via order by f.t limit 6;
select * from registers(:t);`;

const jump = (t: number, ...children: Child[]): HTMLElement => h('button', { onclick: () => go(t) }, h('time', {}, count(t)), ...children);
/** Whether what is in a place since then was computed from the flipped bit. */
const hit = (since: number): boolean => open!.hit.has(since);

let asked = 0;
async function showMoment(): Promise<void> {
    const mine = ++asked;
    const { db } = open!;
    const answers = await db.ask(MOMENT, { t: String(now) }).catch((error: unknown) => {
        if (error instanceof Stopped) return undefined;
        throw error;
    });
    if (!answers || mine !== asked) return;
    const [around, from, to, registers] = answers.map((a) => a.rows) as [unknown[][], unknown[][], unknown[][], unknown[][]];
    const ms = milliseconds(now);
    $('moment-title').textContent = `Instruction ${count(now)}, ${now === flip() ? 'when the bit flips' : `${ms.toFixed(3)} ms after the flip`}, ${stackAt(now)}`;
    $('around').replaceChildren(
        ...around.map(([t, at, text, what]) => {
            const row = h('tr', { onclick: () => go(Number(t)) }, h('td', {}, count(Number(t))), h('td', {}, String(at)), h('td', {}, h('code', {}, String(text))), h('td', {}, arrow(what)));
            if (Number(t) === now) row.setAttribute('aria-current', 'true');
            if (hit(Number(t))) row.classList.add('hit');
            return row;
        }),
    );
    const none = (text: string): HTMLElement => h('li', { className: 'soft' }, text);
    const sources = from.map(([kind, , place, source, value, text, outside]) => {
        const name = kind === 'path' ? 'It got here because of' : kind === 'memory' ? `memory ${place}` : String(place);
        const line = h('span', {}, name, kind === 'path' ? '' : h('b', {}, ` ${value}`));
        if (source === null) return h('li', {}, line, h('span', { className: 'soft' }, ' from a device'));
        if (Number(source) < 1) return h('li', {}, line, h('span', { className: 'soft' }, ' was there from the start'));
        return h('li', { className: kind !== 'path' && hit(Number(source)) ? 'hit' : '' }, line, jump(Number(source), h('code', {}, String(outside ?? text ?? ''))));
    });
    $('from').replaceChildren(...(sources.length ? sources : [none(now === flip() ? 'From outside. This is the radiation.' : 'It read nothing.')]));
    const uses: HTMLElement[] = to.map(([t, , place, text]) => h('li', { className: hit(Number(t)) ? 'hit' : '' }, h('span', {}, String(place)), jump(Number(t), h('code', {}, String(text)))));
    const more = Number(to[0]?.[4] ?? 0) - uses.length;
    if (more > 0) uses.push(none(`and ${count(more)} more`));
    $('to').replaceChildren(...(uses.length ? uses : [none('Nobody has read what it wrote.')]));
    const read = new Set(from.map((r) => (r[0] === 'a' || r[0] === 'b' ? r[2] : null)));
    $('registers').replaceChildren(
        ...registers.map(([name, value, since]) => {
            const t = Number(since);
            const button = h('button', { disabled: t < 1, onclick: () => go(t), title: t < 1 ? 'since the start of the recording' : `since instruction ${count(t)}` }, h('span', {}, String(name)), String(value).slice(2));
            if (hit(t)) button.classList.add('hit');
            if (read.has(name)) button.classList.add('read');
            return button;
        }),
    );
    $('moment').hidden = false;
}

function go(t: number): void {
    if (!open) return;
    now = Math.min(Math.max(1, t), open.last);
    drawStrip();
    markChain();
    showMoment().catch(fail);
}

function fail(error: unknown): void {
    console.error(error);
    $('took').textContent = error instanceof Error ? error.message : String(error);
}

// ----------------------------------------------------------------------------------------------------------- questions

const MOMENTS = new Set(['t', 'since', 'until', 'source']);
const SHOWN = 300;

function table({ fields, rows }: Answer): HTMLElement {
    const cell = (value: unknown, column: number): Child => {
        if (value === null) return '';
        if (MOMENTS.has(fields[column]!) && Number(value) >= 1 && Number(value) <= open!.last)
            return h('button', { onclick: () => (go(Number(value)), $('strip').scrollIntoView()) }, count(Number(value)));
        return typeof value === 'number' ? count(value) : String(value);
    };
    const numeric = fields.map((_, i) => rows.every((r) => r[i] === null || typeof r[i] === 'number' || /^-?[\d.]+$/.test(String(r[i]))));
    const kind = (i: number): string => (numeric[i] ? 'number' : '');
    const body = rows.slice(0, SHOWN).map((r) => h('tr', {}, ...r.map((v, i) => h('td', { className: kind(i) }, cell(v, i)))));
    const head = h('tr', {}, ...fields.map((f, i) => h('th', { className: kind(i), scope: 'col' }, f.replaceAll('_', ' '))));
    const note = rows.length > SHOWN ? [h('caption', {}, `The first ${SHOWN} of ${count(rows.length)} rows`)] : [];
    return h('table', {}, ...note, h('thead', {}, head), h('tbody', {}, ...body));
}

/** Without a database there is nobody to ask. */
function questionsPossible(yes: boolean): void {
    for (const button of [$<HTMLButtonElement>('run'), ...$('questions').querySelectorAll('button')]) button.disabled = !yes;
}

/** Questions that are not answered yet. They wait for each other. */
let running = 0;
async function ask(): Promise<void> {
    if (!open) return;
    const { db } = open;
    const began = performance.now();
    const seconds = (): string => `${((performance.now() - began) / 1000).toFixed(1)} s`;
    const took = $('took');
    const clock = setInterval(() => (took.textContent = `PostgreSQL is working on it, ${seconds()}`), 200);
    running++;
    $<HTMLButtonElement>('run').disabled = true;
    $('stop').hidden = false;
    try {
        const answers = await db.ask($<HTMLTextAreaElement>('sql').value, { t: String(now) });
        const rows = answers.reduce((sum, a) => sum + a.rows.length, 0);
        took.textContent = answers.length ? `${count(rows)} ${rows === 1 ? 'row' : 'rows'} in ${seconds()}` : `Done in ${seconds()}`;
        $('answer').replaceChildren(...answers.map(table));
    } catch (error) {
        if (error instanceof Stopped) return;
        took.textContent = '';
        $('answer').replaceChildren(h('p', { className: 'wrong' }, error instanceof Error ? error.message : String(error)));
    } finally {
        clearInterval(clock);
        if (open?.db === db && --running === 0) {
            $<HTMLButtonElement>('run').disabled = false;
            $('stop').hidden = true;
        }
    }
}

// ----------------------------------------------------------------------------------------------------------- the start

async function start(crash: Crash): Promise<void> {
    current?.stop();
    open = undefined;
    shown = crash;
    running = 0;
    asked++;
    for (const button of $('crashes').querySelectorAll('button')) button.setAttribute('aria-pressed', String(button.value === crash.schema));
    $('why-title').textContent = `Why it crashed: ${crash.title.toLowerCase()}`;
    $('told').textContent = crash.told;
    $('chain').replaceChildren(h('li', { className: 'soft' }, 'The chain of causes will be here as soon as the database has found it.'));
    $('moment').hidden = true;
    $('answer').replaceChildren();
    $('legend').textContent = '';
    $('took').textContent = '';
    $('stop').hidden = true;
    questionsPossible(false);
    $('lanes').replaceChildren();
    $('wait').hidden = false;
    const db = new Database();
    current = db;
    try {
        await db.open(crash.schema, (what) => ($('stage').textContent = what));
        $('stage').textContent = 'Asking why it crashed';
        const [turns, clock, why] = [await db.rows('select since, until, stack from turn order by since'), await db.rows('select t, ns from step order by t'), await db.rows(WHY)];
        const chain = why.map(([v, t, at, text, what]) => ({ via: v as string | null, t: Number(t), at: String(at), text: String(text), what: arrow(what) }));
        const last = Number(clock.at(-1)![0]);
        const times: number[] = [];
        for (const [t, ns] of clock) times[Number(t)] = Number(ns);
        const [[first]] = (await db.rows('select ns from outside order by t limit 1')) as [[number]];
        times[chain[0]!.t] = Number(first);
        const touched = await db.rows(`select t from effects(${chain[0]!.t}, ${last}, decisions => false)`);
        open = { crash, db, steps: clock.length, last, clock: times, chain, turns: turns.map(([since, until, stack]) => ({ since: Number(since), until: Number(until), stack: String(stack) })), hit: new Set(touched.map((r) => Number(r[0]))) };
    } catch (error) {
        if (error instanceof Stopped) return;
        shown = undefined;
        $('stage').textContent = `That did not work: ${error instanceof Error ? error.message : String(error)}`;
        return;
    }
    $('wait').hidden = true;
    questionsPossible(true);
    drawChain();
    $('legend').replaceChildren(
        `${count(open.steps)} instructions, and who ran them. `,
        h('span', { className: 'hit' }, 'Red'),
        ` is what was computed from the flipped bit, ${count(open.hit.size - 1)} in all. The line is the shortest way from the flip to the crash, ${milliseconds(crashed()).toFixed(1)} ms later. Press anywhere to go there.`,
    );
    go(crashed());
}

let current: Database | undefined;

/** The crash that the address names, unless it is there already. */
function show(): void {
    const crash = CRASHES.find((c) => `#${c.schema}` === location.hash) ?? CRASHES[0]!;
    if (crash !== shown) void start(crash);
}

$('crashes').replaceChildren(...CRASHES.map((crash) => h('button', { value: crash.schema, onclick: () => ((location.hash = crash.schema), show()) }, crash.title)));
$('questions').replaceChildren(
    ...QUESTIONS.map(({ name, sql }) => h('button', { onclick: () => (($<HTMLTextAreaElement>('sql').value = sql.trim()), void ask()) }, name)),
);
$<HTMLTextAreaElement>('sql').value = QUESTIONS[0]!.sql.trim();
$('run').onclick = () => void ask();
$('stop').onclick = () => {
    // PostgreSQL has no second thread here that could be asked to interrupt, so it starts again.
    if (open) void start(open.crash);
};
$('sql').addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) void ask();
});
$('back').onclick = () => go(now - 1);
$('on').onclick = () => go(now + 1);

const lanes = $<SVGSVGElement>('lanes');
const point = (event: PointerEvent): void => {
    if (!open) return;
    const box = lanes.getBoundingClientRect();
    go(Math.round(1 + ((event.clientX - box.left - LEFT) / (box.width - LEFT - 14)) * (open.last - 1)));
};
lanes.addEventListener('pointerdown', (event) => {
    lanes.setPointerCapture(event.pointerId);
    point(event);
});
lanes.addEventListener('pointermove', (event) => {
    if (event.buttons & 1) point(event);
});
lanes.addEventListener('keydown', (event) => {
    if (!open) return;
    const moments = open.chain.map((c) => c.t);
    const to = { ArrowLeft: now - 1, ArrowRight: now + 1, PageDown: moments.find((t) => t > now), PageUp: moments.findLast((t) => t < now), Home: 1, End: open.last }[event.key];
    if (to === undefined) return;
    event.preventDefault();
    go(to);
});
new ResizeObserver(drawStrip).observe($('strip'));

addEventListener('hashchange', show);
show();
