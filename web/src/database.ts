import type { Answer, Variables } from './psql.ts';
import type { Reply, Request } from './worker.ts';

interface Waiting {
    resolve: (answers: Answer[]) => void;
    reject: (error: Error) => void;
    say: (what: string) => void;
}

/** Thrown into everything that waits when the database is stopped. */
export class Stopped extends Error {}

/** PostgreSQL with one recording, in a thread of its own. */
export class Database {
    readonly #worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module' });
    readonly #waiting = new Map<number, Waiting>();
    #last = 0;

    constructor() {
        this.#worker.addEventListener('message', ({ data }: MessageEvent<Reply>) => {
            const one = this.#waiting.get(data.id);
            if (!one) return;
            if ('say' in data) return one.say(data.say);
            this.#waiting.delete(data.id);
            if ('error' in data) one.reject(new Error(data.error));
            else one.resolve(data.answers);
        });
        this.#worker.addEventListener('error', (event) => this.#end(new Error(event.message || 'The database did not start.')));
    }

    open(crash: string, say: (what: string) => void): Promise<Answer[]> {
        return this.#send({ open: crash }, say);
    }

    ask(sql: string, variables: Variables = {}): Promise<Answer[]> {
        return this.#send({ ask: sql, variables });
    }

    /** The rows of a single query. */
    async rows(sql: string, variables: Variables = {}): Promise<unknown[][]> {
        return (await this.ask(sql, variables)).at(-1)?.rows ?? [];
    }

    stop(): void {
        this.#worker.terminate();
        this.#end(new Stopped());
    }

    #send(what: { open: string } | { ask: string; variables: Variables }, say = (_: string): void => {}): Promise<Answer[]> {
        return new Promise((resolve, reject) => {
            const id = ++this.#last;
            this.#waiting.set(id, { resolve, reject, say });
            this.#worker.postMessage({ id, ...what } satisfies Request);
        });
    }

    #end(why: Error): void {
        for (const one of this.#waiting.values()) one.reject(why);
        this.#waiting.clear();
    }
}
