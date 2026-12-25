-- Is the recording what a RISC-V processor does? PostgreSQL works everything out again and compares.
--
-- All of these views should be empty. Together they are a proof by induction: the state at the start is known, every
-- instruction is the one that was in memory (wrong_instruction), every step read what was last written (wrong_value), did with
-- it what the manual says (wrong_step), and was followed by the right one (wrong_order). Where a step failed or an interrupt came,
-- the handler was told why (wrong_trap).
--
-- What is not checked: whether an interrupt or a refused access should have come where none did, or the other way round, what
-- devices answer, what goes into mstatus and the registers of memory protection, the clock, and which decision led to a step.

-- The program does not change its own code, so memory at the start is enough. Where there is none, a program can only go to fail.
create view wrong_instruction as
select i.*, to_jsonb(d) as right_one, m.word as in_memory
from instruction i cross join lateral decode(i.word) d
     left join lateral (select sum(value::bigint << 8 * (address - i.pc)::int) as word from start_memory
                        where address >= i.pc and address < i.pc + i.length) m on true
where coalesce(m.word, 0) <> i.word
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

-- An exception is at the step that failed, and has to be one that this instruction can raise. An interrupt is between two steps.
create view wrong_trap as
select t.*, s.pc as step_pc, i.op, s.address, epc.value as mepc, why.value as mcause, about.value as mtval
from trap t
     left join step s using (t) left join instruction i on i.pc = s.pc
     left join control epc on epc.number = 833 and epc.t = t.t
     left join control why on why.number = 834 and why.t = t.t
     left join control about on about.number = 835 and about.t = t.t
     left join control status on status.number = 768 and status.t = t.t
where ((epc.value, why.value, about.value) = (t.pc, t.cause, t.value)
       and (status.value & 6144 = 6144) = (t.from_kernel = 1)
       and case when t.cause >= 2147483648 then s.t is null and t.cause in (2147483651, 2147483655, 2147483659) and t.value = 0
                else s.pc = t.pc and case
                    when t.cause = 1 then t.value in (t.pc, t.pc + 2)
                    when t.cause = 2 then (i.op in ('illegal', 'mret', 'wfi', 'sfencevma') or i.op like 'csr%') and t.value = i.word
                    when t.cause = 3 then i.op = 'ebreak' and t.value = t.pc
                    when t.cause = 8 then i.op = 'ecall' and t.from_kernel = 0 and t.value = 0
                    when t.cause = 11 then i.op = 'ecall' and t.from_kernel = 1 and t.value = 0
                    else s.address = address(i.op, i.imm, s.a) and t.value between s.address and s.address + bytes(i.op) - 1 and case t.cause
                        when 4 then i.op = 'lrw'
                        when 5 then i.op ~ '^l[bhwr]'
                        when 6 then i.op ~ '^(scw|amo)'
                        when 7 then i.op ~ '^(s[bhwc]|amo)' end
                end end) is not true;

create view checked as
select 'instructions of the program' as what, (select count(*) from instruction) as checked, (select count(*) from wrong_instruction) as wrong
union all
select 'steps', (select count(*) from step), (select count(*) from wrong_step)
union all
select 'values read', (select count(*) from flow where source is not null and via <> 'path'), (select count(*) from wrong_value)
union all
select 'next instructions', (select count(*) - 1 from event), (select count(*) from wrong_order)
union all
select 'traps', (select count(*) from trap), (select count(*) from wrong_trap);
