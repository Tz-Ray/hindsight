import type { PGlite } from '@electric-sql/pglite';

/** What `record` writes, one file for each table. */
export const TABLES = ['symbol', 'instruction', 'start_register', 'start_control', 'start_memory', 'step', 'trap', 'control', 'outside'] as const;

/** The files in sql/, without their ending. */
export const FILES = ['processor', 'decode', 'tables', 'keys', 'flow', 'check', 'questions', 'computer'] as const;

export type Recording = Record<(typeof TABLES)[number], string>;
export type Sql = Record<(typeof FILES)[number], string>;

/** The same as sql/load.sh. */
export async function load(db: PGlite, schema: string, sql: Sql, recording: Recording, say: (what: string) => void): Promise<void> {
    const instructions = recording.step.split('\n').length - 1;
    await db.exec(`set client_min_messages = warning; set work_mem = '64MB'; drop schema if exists ${schema} cascade; create schema ${schema};`);
    await db.exec(sql.processor);
    await db.exec(`set search_path = ${schema}, riscv;`);
    await db.exec(sql.decode + sql.tables);
    say(`Copying ${instructions.toLocaleString('en')} instructions into it`);
    for (const table of TABLES) await db.query(`copy ${table} from '/dev/blob'`, [], { blob: new Blob([recording[table]]) });
    await db.exec(sql.keys);
    say('Finding out where every value came from');
    await db.exec(sql.flow);
    say('Getting ready for questions');
    await db.exec(sql.check + sql.questions + sql.computer);
    await db.exec('analyze');
}
