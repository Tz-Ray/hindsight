export interface Crash {
    schema: string;
    title: string;
    told: string;
}

/** What the three recordings show, in words. The chain of causes under it comes from the database. */
export const CRASHES: readonly Crash[] = [
    {
        schema: 'crash1',
        title: 'A loop that does not stop',
        told: 'The bit was in a saved register of the supervisor, a task that slept. The register held 7, the number of tasks, and now it is 15. The supervisor wakes up and goes through the list of tasks, does not stop at 7, and at 10 it reads memory that it may not touch. The address of that last read is right for round 10. Only there should have been no round 10.',
    },
    {
        schema: 'crash2',
        title: 'A pointer that points elsewhere',
        told: 'The bit was in a saved register of the guidance, which is a pointer to its data. Now it points 512 bytes too low. The guidance is interrupted again and again, so the kernel loads and saves the wrong pointer several times before anybody uses it. Then the guidance reads through it, and the memory there is not its own.',
    },
    {
        schema: 'crash3',
        title: 'A stack that moved by 64 bytes',
        told: 'The bit was in the saved stack pointer of the estimator. All that the estimator puts on its stack is now 64 bytes too high. It asks a routine to write an answer there, and part of that answer would land in the stack of the guidance. Memory protection stops it.',
    },
];
