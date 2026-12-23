-- Is the recording what a RISC-V processor does? PostgreSQL works everything out again and compares.
--
-- All of these views should be empty. Together they are a proof by induction: the state at the start is known, every
-- instruction is the one that was in memory (wrong_instruction), every step read what was last written (wrong_value), did with
-- it what the manual says (wrong_step), and was followed by the right one (wrong_order). What is not checked: whether an interrupt or a fault should have come where none did, or the other way round,
-- and what devices answer.

-- The program does not change its own code, so memory at the start is enough.
create view wrong_instruction as
select i.*, to_jsonb(d) as right_one, m.word as in_memory
from instruction i cross join lateral decode(i.word) d
     left join lateral (select sum(value::bigint << 8 * (address - i.pc)::int) as word from start_memory
                        where address >= i.pc and address < i.pc + i.length) m on true
where m.word is distinct from i.word
   or (i.length, i.op) is distinct from (d.length, d.op)
   or (i.rd, i.rs1, i.rs2) is distinct from (d.rd, d.rs1, d.rs2)
   or i.imm is distinct from d.imm and d.imm is not null;

create view wrong_value as
select f.*, w.value as written
from flow f join written w on w.place = f.place and w.t = f.source
where f.value <> w.value;

create view wrong_step as
select s.*, i.op, i.imm, e.*
from step s join instruction i using (pc)
     cross join lateral (select
         result(i.op, s.pc, i.length, i.imm, s.a, s.b, s.loaded, s.stored) as right_result,
         stored(i.op, i.word, s.a, s.b, s.loaded) as right_stored,
         address(i.op, i.imm, s.a) as right_address,
         coalesce((select writable from riscv.control_name where number = i.imm and i.op like 'csr%'), 4294967295) as writable) e
where not exists (select from trap where trap.t = s.t)
  and (i.rd is not null and s.result is distinct from e.right_result
    or i.rd is null and s.result is not null
    or s.address is distinct from e.right_address
    or s.stored & e.writable <> e.right_stored & e.writable
    or (s.stored is null) <> (e.right_stored is null) and i.op <> 'scw' and not (i.op ~ '^csrr[sc]' and (i.word >> 15 & 31) = 0));

-- Everything that has a place in the program: instructions, and interrupts between two of them
create view event as
select s.t, s.pc, t.cause,
       case when t.t is null then next(i.op, s.pc, i.length, i.imm, s.a, s.b, s.loaded) end as next_pc
from step s join instruction i using (pc) left join trap t on t.t = s.t
union all
select t.t, t.pc, t.cause, null from trap t where not exists (select from step where step.t = t.t);

create view wrong_order as
select *
from (select e.t, e.pc, e.cause, lead(e.pc) over (order by e.t) as followed_by,
             case when e.cause is null then e.next_pc
                  else (v.value & 4294967292) + case when v.value & 1 = 1 and e.cause >> 31 = 1 then 4 * (e.cause & 255) else 0 end
             end as right_one
      from event e left join lateral (
          select value from written where place = 773 and written.t < e.t and e.cause is not null order by written.t desc limit 1) v on true) x
where followed_by <> right_one;

create view checked as
select 'instructions of the program' as what, (select count(*) from instruction) as checked, (select count(*) from wrong_instruction) as wrong
union all
select 'steps', (select count(*) from step), (select count(*) from wrong_step)
union all
select 'values read', (select count(*) from flow where source is not null and via <> 'path'), (select count(*) from wrong_value)
union all
select 'next instructions', (select count(*) - 1 from event), (select count(*) from wrong_order);
