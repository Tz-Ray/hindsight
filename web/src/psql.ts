/** The answer to one statement. */
export interface Answer {
    fields: string[];
    rows: unknown[][];
}

export type Variables = Record<string, string>;

/**
 * Runs what is in questions/*.sql, which is written for psql. Of psql's own language it knows `:name` and `\gset prefix_`.
 * Gives the answers to all statements that have one.
 */
export async function run(ask: (sql: string) => Promise<Answer[]>, text: string, given: Variables = {}): Promise<Answer[]> {
    const variables = { ...given };
    const answers: Answer[] = [];
    let rest = text;
    while (rest.trim()) {
        // Other backslashes may be part of a string.
        const command = /^[ \t]*\\(?!gset)(\w+).*$|\\gset[ \t]*(\w*)[ \t]*$/m.exec(rest);
        if (command?.[1]) throw new Error(`This page is not psql, and does not know \\${command[1]}.`);
        const sql = command ? rest.slice(0, command.index) : rest;
        rest = command ? rest.slice(command.index + command[0].length) : '';
        const got = (await ask(fill(sql, variables))).filter((a) => a.fields.length > 0);
        if (!command) answers.push(...got);
        else {
            const last = got.at(-1);
            if (last?.rows.length !== 1) throw new Error(`\\gset needs an answer of one row, and there are ${last?.rows.length ?? 0}.`);
            last.fields.forEach((name, i) => (variables[command[2] + name] = String(last.rows[0]![i])));
        }
    }
    return answers;
}

/** Puts in the variables, but leaves `::type` and unknown names alone. */
export const fill = (sql: string, variables: Variables): string =>
    sql.replace(/(?<![:\w]):([a-z_]\w*)/g, (all, name: string) => variables[name] ?? all);
