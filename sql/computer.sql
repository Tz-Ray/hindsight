-- A computer in one query. It runs the program of a recording from the start, on its own: it only takes the memory and the
-- registers as they were before the first instruction. What it does can then be compared with the recording.
--
-- A row is the whole computer: registers, memory, control registers, clock. The recursive part turns it into the next one.
-- Enough of a computer for a real-time kernel: user mode, memory protection, a clock with an alarm, and interrupts. Its devices are
-- that clock, the software interrupt, the switch, and a UART that can always send and never receives. There is no interrupt
-- controller, and a program that asks one gets 0.

-- Every place where an instruction could begin
create table code (pc bigint primary key, word bigint not null, length smallint not null, rd smallint, rs1 smallint, rs2 smallint, imm bigint, op text not null);

create function read_code() returns void language sql begin atomic
    insert into code
    select m.address, case d.length when 2 then w.word & 65535 else w.word end, d.*
    from start_memory m
         join lateral (select sum(value::bigint << 8 * (address - m.address)::int)::bigint as word from start_memory
                       where address >= m.address and address < m.address + 4) w on true
         cross join lateral decode(w.word) d
         cross join (select min(pc) as first, max(pc) as last from instruction where pc in (select address from start_memory)) program
    where m.address % 2 = 0 and m.address between program.first and program.last;
end;
select read_code();
analyze code;

-- What programs in user mode may read (1), write (2) or execute (4), as a set of addresses. The entry with the lowest number
-- decides, so each one is only about what those before it have left.
create or replace function riscv.allowed(config bigint[], address bigint[], what int) returns int8multirange immutable language sql begin atomic
    select coalesce(range_agg(own - before) filter (where bits & what <> 0), '{}')
    from (
        select bits, int8multirange(area) as own, coalesce(range_agg(area) over (order by n rows between unbounded preceding and 1 preceding), '{}') as before
        from generate_series(0, 15) n
             cross join lateral (select config[n / 4 + 1] >> 8 * (n % 4) & 255 as bits, address[n + 1] as here, coalesce(address[n], 0) as last) e
             cross join lateral (select here # (here + 1) as ones) o
             cross join lateral (select case bits >> 3 & 3
                 when 1 then case when last < here then int8range(last * 4, here * 4) else 'empty' end
                 when 2 then int8range(here * 4, here * 4 + 4)
                 when 3 then int8range((here & ~ones) * 4, (here | ones) * 4 + 4)
                 else 'empty' end as area) a
    ) entry;
end;

-- A number as bytes, the lowest first
create or replace function riscv.little(value bigint, bytes int) returns bytea immutable parallel safe language sql return
case bytes
    when 1 then set_byte('\x00', 0, (value & 255)::int)
    when 2 then set_byte(set_byte('\x0000', 0, (value & 255)::int), 1, (value >> 8 & 255)::int)
    else set_byte(set_byte(set_byte(set_byte('\x00000000', 0, (value & 255)::int), 1, (value >> 8 & 255)::int),
                           2, (value >> 16 & 255)::int), 3, (value >> 24 & 255)::int) end;

-- And back. In PostgreSQL | and << have the same precedence, unlike in most languages.
create or replace function riscv.number(memory bytea, at int, bytes int) returns bigint immutable parallel safe language sql return
case bytes
    when 1 then get_byte(memory, at)
    when 2 then get_byte(memory, at) | (get_byte(memory, at + 1) << 8)
    else get_byte(memory, at) | (get_byte(memory, at + 1) << 8) | (get_byte(memory, at + 2) << 16) | (get_byte(memory, at + 3)::bigint << 24) end;

create function computer(moments bigint)
returns table (t bigint, ns bigint, pc bigint, a bigint, b bigint, result bigint, address bigint, loaded bigint, stored bigint, cause bigint)
stable language sql begin atomic
with recursive computer as (
    select 0::bigint as t, s.ns, s.pc,
           array[0] || (select array_agg(value order by number) from start_register) as x,
           (select string_agg(set_byte('\x00', 0, value), '' order by address) from start_memory
            where address < 2147483648 + (select count(*) from start_memory where address < 2264924160)) as memory,
           true as kernel,
           (select value from start_control where number = 768) as status,
           0::bigint as enabled, 0::bigint as vector, 0::bigint as scratch, 0::bigint as epc, 0::bigint as why, 0::bigint as about,
           array_fill(0::bigint, array[4]) as config, array_fill(0::bigint, array[16]) as area,
           '{}'::int8multirange as may_read, '{}'::int8multirange as may_write, '{}'::int8multirange as may_run,
           false as software, false as rings, 0::bigint as compare, null::bigint as alarm,
           null::bigint as held, null::bigint as held_value,
           -- what it did to get here
           null::bigint as was_ns, null::bigint as was_pc, null::bigint as a, null::bigint as b, null::bigint as result, null::bigint as address,
           null::bigint as loaded, null::bigint as stored, null::bigint as cause
    from step s where s.t = 1 and s.ns < 1000 -- only for recordings that begin with the start

    union all

    -- `offset 0` keeps PostgreSQL from putting each expression into all others that use it, which would grow without end.
    select m.t + 1,
           -- An instruction that fails takes no time, unless failing is what it is for.
           case when trap.cause is not null then case when i.op in ('ecall', 'ebreak', 'illegal') then now.after else m.ns end
                when i.op = 'wfi' and now.pending & m.enabled = 0 then greatest(m.alarm, now.after) else now.after end,
           case when trap.cause is not null then (m.vector & 4294967292) + case when m.vector & 1 = 1 and now.interrupt is not null then 4 * (now.interrupt & 255) else 0 end
                when i.op = 'mret' then m.epc else next(i.op, m.pc, i.length, i.imm, r.a, r.b, v.loaded) end,
           case when d.result is not null then m.x[:i.rd] || d.result || m.x[i.rd + 2:] else m.x end,
           case when d.stored is not null and at.address >= 2147483648
                then overlay(m.memory placing little(d.stored, at.bytes) from (at.address - 2147483647)::int) else m.memory end,
           case when trap.cause is not null then true when i.op = 'mret' then m.status & 6144 <> 0 else m.kernel end,
           case when trap.cause is not null
                then m.status & ~6280::bigint | case when m.kernel then 6144 else 0 end | case when m.status & 8 <> 0 then 128 else 0 end
                when i.op = 'mret' then m.status & ~6152::bigint | 128 | case when m.status & 128 <> 0 then 8 else 0 end
                when c.number = 768 then (m.status & ~8288682::bigint) | (d.stored & case when d.stored & 6144 = 6144 then 8288682 else 8282538 end)
                else m.status end,
           case when c.number = 772 then d.stored & 2184 else m.enabled end,
           case when c.number = 773 then d.stored & ~2::bigint else m.vector end,
           case when c.number = 832 then d.stored else m.scratch end,
           case when trap.cause is not null then m.pc when c.number = 833 then d.stored & ~1::bigint else m.epc end,
           case when trap.cause is not null then trap.cause when c.number = 834 then d.stored else m.why end,
           case when trap.cause is not null then trap.about when c.number = 835 then d.stored else m.about end,
           case when c.number between 928 and 931 then m.config[:c.number - 928] || (d.stored & 522133279) || m.config[c.number - 926:] else m.config end,
           case when c.number between 944 and 959 then m.area[:c.number - 944] || d.stored || m.area[c.number - 942:] else m.area end,
           -- Only matters in user mode, and only a return leads there.
           case when i.op = 'mret' then allowed(m.config, m.area, 1) else m.may_read end,
           case when i.op = 'mret' then allowed(m.config, m.area, 2) else m.may_write end,
           case when i.op = 'mret' then allowed(m.config, m.area, 4) else m.may_run end,
           case when at.address = 33554432 and d.stored is not null then d.stored & 1 = 1 else m.software end,
           -- From 2^63 on, the time of the alarm is negative here, and will never come.
           case when alarm.compare is not null then alarm.compare between 0 and now.after / 100 else now.rings end,
           coalesce(alarm.compare, m.compare),
           case when alarm.compare is not null then case when alarm.compare > now.after / 100 and alarm.compare < 1::bigint << 56
                                                         then now.after + (alarm.compare - now.after / 100) * 100 end
                when not now.rings then m.alarm end,
           case when trap.cause is null and i.op <> 'scw' then case i.op when 'lrw' then r.a else m.held end end,
           case i.op when 'lrw' then v.loaded else m.held_value end,
           m.ns, m.pc, r.a, r.b, d.result, at.address, v.loaded, d.stored, trap.cause
    from computer m
         cross join lateral (
             select m.ns + 64 as after, m.rings or coalesce(m.ns >= m.alarm, false) as rings offset 0) clock
         cross join lateral (
             select clock.after, clock.rings, pending,
                    case when pending & m.enabled <> 0 and (not m.kernel or m.status & 8 <> 0)
                         then 2147483648 + case when pending & m.enabled & 8 <> 0 then 3 else 7 end end as interrupt
             from (select case when m.software then 8 else 0 end::bigint | case when clock.rings then 128 else 0 end as pending) p offset 0) now
         -- What may not be fetched is no instruction.
         left join code i on i.pc = m.pc and now.interrupt is null and (m.kernel or m.may_run @> int8range(m.pc, m.pc + i.length))
         cross join lateral (select m.x[i.rs1 + 1] as a, m.x[i.rs2 + 1] as b offset 0) r
         cross join lateral (select riscv.address(i.op, i.imm, r.a) as address, bytes(i.op) as bytes, i.op ~ '^(l[bhw]|lr|amo)' as loads, i.op ~ '^(s[bhw]$|sc|amo)' as stores offset 0) at
         cross join lateral (
             select m.pc between 2147483648 and 2147483648 + length(m.memory) - 2 or m.pc between 2264924160 and 2264928254 as code,
                    at.address between 2147483648 and 2147483648 + length(m.memory) - at.bytes or at.address between 2264924160 and 2264928256 - at.bytes
                    or at.address in (1048576, 33554432, 33570816, 33570820, 33603576, 33603580)
                    or at.address between 201326592 and 203423748 or at.address between 268435456 and 268435463 as data offset 0) there
         cross join lateral (
             select cause, case cause when 1 then m.pc when 2 then i.word when 3 then m.pc when 5 then at.address when 7 then at.address else 0 end as about
             from (select case
                 when now.interrupt is not null then now.interrupt
                 when i.op is null and not (there.code and (m.kernel or m.may_run @> int8range(m.pc, m.pc + 4))) then 1
                 when i.op = 'illegal' or not m.kernel and (i.op in ('mret', 'wfi', 'sfencevma') or i.op like 'csr%') then 2
                 when i.op = 'ebreak' then 3
                 when i.op = 'ecall' then case when m.kernel then 11 else 8 end
                 when at.loads and not at.stores and (not there.data or not m.kernel and not m.may_read @> int8range(at.address, at.address + at.bytes)) then 5
                 when at.stores and (not there.data or not m.kernel and not m.may_write @> int8range(at.address, at.address + at.bytes)) then 7
                 end::bigint as cause) x offset 0) trap
         cross join lateral (
             select case
                 when trap.cause is not null then null
                 when at.loads and at.address >= 2264924160 then (select sum(value::bigint << 8 * (n.address - at.address)::int)::bigint from start_memory n
                                                                  where n.address >= at.address and n.address < at.address + at.bytes)
                 when at.loads and at.address >= 2147483648 then riscv.number(m.memory, (at.address - 2147483648)::int, at.bytes)
                 when at.loads then case at.address
                     when 33554432 then m.software::int when 33570816 then m.compare & 4294967295 when 33570820 then m.compare >> 32 & 4294967295
                     when 33603576 then now.after / 100 & 4294967295 when 33603580 then now.after / 100 >> 32
                     when 268435461 then 96 else 0 end
                 when i.op = 'mret' then m.epc
                 when i.op like 'csr%' then case i.imm
                     when 768 then m.status when 769 then 1075056901 when 772 then m.enabled when 773 then m.vector when 832 then m.scratch
                     when 833 then m.epc when 834 then m.why when 835 then m.about when 836 then now.pending
                     else case when i.imm between 928 and 931 then m.config[i.imm - 927] when i.imm between 944 and 959 then m.area[i.imm - 943] else 0 end end
                 end as loaded offset 0) v
         cross join lateral (
             select case when trap.cause is null and (i.op <> 'scw' or m.held = r.a and m.held_value = riscv.number(m.memory, (r.a - 2147483648)::int, 4))
                          and not (i.op ~ '^csrr[sc]' and (i.word >> 15 & 31) = 0)
                         then riscv.stored(i.op, i.word, r.a, r.b, v.loaded) end as stored offset 0) w
         cross join lateral (
             select w.stored, case when trap.cause is null and i.rd is not null then riscv.result(i.op, m.pc, i.length, i.imm, r.a, r.b, v.loaded, w.stored) end as result offset 0) d
         cross join lateral (select case when i.op like 'csr%' and d.stored is not null then i.imm::int end as number offset 0) c
         cross join lateral (
             select case when d.stored is not null then case at.address
                 when 33570816 then (m.compare >> 32 << 32) | d.stored
                 when 33570820 then (m.compare & 4294967295) | (d.stored << 32) end end as compare offset 0) alarm
    where m.t < moments and (i.op is not null or trap.cause is not null)
)
select t, was_ns, was_pc, a, b, result, address, loaded, stored, cause from computer where t > 0;
end;
