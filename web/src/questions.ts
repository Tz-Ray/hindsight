import crash from '../../questions/crash.sql?raw';
import depth from '../../questions/depth.sql?raw';
import flip from '../../questions/flip.sql?raw';
import shared from '../../questions/shared.sql?raw';
import time from '../../questions/time.sql?raw';
import waste from '../../questions/waste.sql?raw';
import { CHANGED, MEMORY, RIGHT, TABLES } from './more.ts';

export const WHY = crash;

export const QUESTIONS: readonly { name: string; sql: string }[] = [
    { name: 'Why did it crash?', sql: crash },
    { name: 'What did the flip change?', sql: flip },
    { name: 'What is in memory now?', sql: MEMORY },
    { name: 'Who used the processor?', sql: time },
    { name: 'What do the tasks share?', sql: shared },
    { name: 'How deep are the stacks?', sql: depth },
    { name: 'What was work for nothing?', sql: waste },
    { name: 'Is the recording right?', sql: RIGHT },
    { name: 'And if somebody changes it?', sql: CHANGED },
    { name: 'Which tables are there?', sql: TABLES },
];
