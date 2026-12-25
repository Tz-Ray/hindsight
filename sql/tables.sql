-- The tables of one recording, in the first schema of the search path. All numbers from the processor are unsigned, so they
-- are bigint here: 32 bits do not fit into an integer.

create table symbol (
    address     bigint not null,
    size        bigint not null,
    name        text not null
);

-- The program: every instruction that was executed at least once.
create table instruction (
    pc          bigint not null,
    length      smallint not null,      -- in bytes
    word        bigint not null,
    rd          smallint,               -- the register it writes
    rs1         smallint,               -- the registers it reads
    rs2         smallint,
    imm         bigint not null,        -- with its sign; for csr instructions the number of the control register
    op          text not null           -- compressed instructions have the name of the one they stand for
);

create table start_register (number smallint not null, value bigint not null);
create table start_control  (number smallint not null, value bigint);
create table start_memory   (address bigint not null, value smallint not null);

-- One row for each instruction that was executed. t counts everything that happens, in this table and the next ones.
create table step (
    t           bigint not null,
    ns          bigint not null,        -- the clock before it
    pc          bigint not null,
    a           bigint,                 -- what was in rs1
    b           bigint,                 -- what was in rs2
    result      bigint,                 -- what went into rd
    address     bigint,                 -- where it loads from or stores to
    loaded      bigint,                 -- from memory, or from the control register
    stored      bigint,                 -- likewise
    because     bigint                  -- the last branch, call, trap or jump without which it would not have been executed
);

-- Interrupts have a moment t of their own. Exceptions have that of their instruction.
create table trap (
    t           bigint not null,
    ns          bigint not null,
    cause       bigint not null,        -- as in mcause: the top bit is set for interrupts
    pc          bigint not null,
    value       bigint not null,        -- as in mtval
    from_kernel smallint not null
);

-- Control registers, whenever one was written: by an instruction, a trap, or the return from one. Also if it stayed the same.
create table control (t bigint not null, number smallint not null, value bigint);

-- Bytes that somebody changed from outside
create table outside (
    t           bigint not null,
    ns          bigint not null,
    address     bigint not null,
    before      smallint not null,
    after       smallint not null
);
