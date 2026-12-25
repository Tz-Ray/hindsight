-- Two decoders, one in Rust and one in SQL, on the same words. Reads what `decode` prints from standard input.
-- Prints instructions about which they do not agree, so nothing if all is well.
\set ON_ERROR_STOP 1
create temp table rust (word bigint, length smallint, op text, rd smallint, rs1 smallint, rs2 smallint, imm bigint);
\copy rust from pstdin

-- Rust's decoder always fills in all the fields. Those that the instruction does not have do not matter. An illegal word has none.
create temp table compared as
select r.word, r.op as rust_op, d.op as sql_op, r.length = d.length and r.op = d.op and case when r.op = 'illegal'
       then coalesce(d.rd, d.rs1, d.rs2, d.imm) is null
       else (r.rd = coalesce(d.rd, 0) or d.rd is null and d.op in ('beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu', 'sb', 'sh', 'sw', 'fence', 'ecall', 'ebreak', 'mret', 'wfi', 'sfencevma'))
       and r.rs1 = coalesce(d.rs1, r.rs1) and r.rs2 = coalesce(d.rs2, r.rs2) and r.imm = coalesce(d.imm, r.imm) end as same
from rust r cross join lateral riscv.decode(r.word) d;

select rust_op, sql_op, count(*) as different, string_agg(riscv.hex(word), ' ' order by word) filter (where n <= 4) as such_as
from (select *, row_number() over (partition by rust_op, sql_op order by word) as n from compared where same is not true) x
group by 1, 2 order by 3 desc;
select count(*) as words, count(distinct rust_op) as operations, count(*) filter (where rust_op = 'illegal') as illegal,
       count(*) filter (where same is not true) as different from compared;
