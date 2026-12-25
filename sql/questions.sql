-- What one asks a debugger.

-- ------------------------------------------------------------------------------------------------------------------ names

create function place_name(place bigint) returns text stable parallel safe language sql begin atomic
    select case
        when place < 32 then ('{zero,ra,sp,gp,tp,t0,t1,t2,s0,s1,a0,a1,a2,a3,a4,a5,a6,a7,s2,s3,s4,s5,s6,s7,s8,s9,s10,s11,t3,t4,t5,t6}'::text[])[place + 1]
        when place < 4096 then coalesce((select name from riscv.control_name where number = place), 'csr' || place)
        else coalesce((select name || case when place > address then '+' || place - address else '' end
                       from symbol where address <= place and place < address + greatest(size, 1) order by address desc, size limit 1), riscv.hex(place))
    end;
end;

-- The same for addresses. There is nothing below 4096, but a program may go there by mistake, and those numbers are registers here.
create function address_name(address bigint) returns text stable parallel safe language sql
    return case when address < 4096 then riscv.hex(address) else place_name(address) end;

-- The program, as an assembler would show it
create view listing as
select i.pc, address_name(i.pc) as at, i.op, case
        when i.op in ('lw', 'lh', 'lb', 'lhu', 'lbu') then format('%s %s, %s(%s)', i.op, rd.n, i.imm, rs1.n)
        when i.op in ('sw', 'sh', 'sb') then format('%s %s, %s(%s)', i.op, rs2.n, i.imm, rs1.n)
        when i.op in ('beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu') then format('%s %s, %s, %s', i.op, rs1.n, rs2.n, address_name(i.pc + i.imm))
        when i.op = 'jal' then format('jal %s, %s', rd.n, address_name(i.pc + i.imm))
        when i.op = 'jalr' then format('jalr %s, %s(%s)', rd.n, i.imm, rs1.n)
        when i.op in ('lui', 'auipc') then format('%s %s, %s', i.op, rd.n, to_hex(i.imm >> 12 & 1048575))
        when i.op like 'csrr_' then format('%s %s, %s, %s', i.op, rd.n, place_name(i.imm), rs1.n)
        when i.op like 'csrr_i' then format('%s %s, %s, %s', i.op, rd.n, place_name(i.imm), i.word >> 15 & 31)
        when i.op like 'amo%' or i.op = 'scw' then format('%s %s, %s, (%s)', i.op, rd.n, rs2.n, rs1.n)
        when i.op = 'lrw' then format('lrw %s, (%s)', rd.n, rs1.n)
        when i.rs2 is not null then format('%s %s, %s, %s', i.op, rd.n, rs1.n, rs2.n)
        when i.rs1 is not null then format('%s %s, %s, %s', i.op, rd.n, rs1.n, i.imm)
        else i.op end as text
from instruction i
     cross join lateral (select place_name(coalesce(i.rd, 0)) as n) rd
     cross join lateral (select place_name(coalesce(i.rs1, 0)) as n) rs1
     cross join lateral (select place_name(coalesce(i.rs2, 0)) as n) rs2;

-- Everything that happened, in words
create view story as
select s.t, s.ns, l.at, l.text,
       concat_ws(', ',
           case when i.rs1 > 0 and s.a is not null then place_name(i.rs1) || ' = ' || riscv.hex(s.a) end,
           case when i.rs2 > 0 and s.b is not null then place_name(i.rs2) || ' = ' || riscv.hex(s.b) end)
       || case when t.t is not null then ' -> ' || coalesce(c.name, 'cause ' || t.cause)
                    || case when t.cause = 2 then ', word ' || riscv.hex(t.value) when t.cause < 8 then ' at ' || address_name(t.value) else '' end
               when s.stored is not null then ' -> ' || place_name(coalesce(s.address, i.imm)) || ' = ' || riscv.hex(s.stored)
               when s.result is not null then ' -> ' || place_name(i.rd) || ' = ' || riscv.hex(s.result)
                    || case when s.address is not null and s.loaded is not null then ' from ' || place_name(s.address) else '' end
               when i.op like 'b%' and i.op <> 'ebreak' then case when next(i.op, s.pc, i.length, i.imm, s.a, s.b, s.loaded) = s.pc + i.length
                                                     then ' -> goes on' else ' -> jumps' end
               else '' end as what
from step s join instruction i using (pc) join listing l using (pc) left join trap t on t.t = s.t left join riscv.cause_name c using (cause)
union all
select t.t, t.ns, address_name(t.pc), '(' || coalesce(c.name, 'cause ' || t.cause) || ')', ''
from trap t left join riscv.cause_name c using (cause) where not exists (select from step where step.t = t.t)
union all
select t, ns, place_name(address), '(from outside)', format('%s -> %s', before::int::bit(8), after::int::bit(8)) from outside;

-- Whose turn is it? Every task has a stack of its own, so the stack pointer tells. A row for each stretch of time, both ends
-- included, in which the stack pointer was in the same variable of the program.
create table turn (since bigint primary key, until bigint not null, stack text not null);
insert into turn
with pointer as (
    select t, value, lead(t, 1, (select max(t) from step)) over (order by t) as until from written where place = 2
), named as (
    select p.t, p.until, coalesce((select name from symbol where p.value > address and p.value <= address + size and size >= 256
                                   order by address desc limit 1), 'other') as stack from pointer p
), counted as (
    select *, count(*) filter (where changed) over (order by t) as number
    from (select *, stack is distinct from lag(stack) over (order by t) as changed from named) x
)
select min(t) + 1, max(until), min(stack) from counted group by number having min(t) < max(until);
analyze turn;

-- ------------------------------------------------------------------------------------------------------------------ state

-- Everything in the computer just before moment `at`, and since when it is so
create function state(at bigint) returns table (place bigint, value bigint, since bigint) stable parallel safe language sql begin atomic
    select p.place, w.value, w.t
    from written p cross join lateral (
        select value, t from written w where w.place = p.place and w.t < $1 order by w.t desc limit 1) w
    where p.t = 0;
end;

create function registers(at bigint) returns table (register text, value text, since bigint) stable language sql begin atomic
    select place_name(n), riscv.hex(w.value), w.t
    from generate_series(1, 31) n cross join lateral (
        select value, t from written w where w.place = n and w.t < $1 order by w.t desc limit 1) w
    order by n;
end;

create function word_at(address bigint, at bigint) returns bigint stable parallel safe language sql begin atomic
    select sum(w.value << 8 * n)::bigint
    from generate_series(0, 3) n cross join lateral (
        select value from written w where w.place = $1 + n and w.t < $2 order by w.t desc limit 1) w;
end;

-- ------------------------------------------------------------------------------------------------------------------ causes

-- A step can write to two places, such as a register and memory, and only depend on a value for one of them. So these follow
-- places and not only moments.

-- Everything on which moment `at` depends, back to moment `since`. Values only, or also the decisions that led there.
create function causes(at bigint, since bigint default 1, decisions boolean default true) returns table (t bigint) stable language sql begin atomic
    with recursive cause(t, place) as (                 -- For all of memory one number is enough: no step writes it in two places.
        select $1, null::bigint
        union
        select f.source, least(f.place, 2147483648) from cause c join flow f using (t)
        where f.source >= $2 and ($3 or f.via <> 'path') and f.goes_to is distinct from 'empty' and coalesce(f.goes_to @> c.place, true)
    )
    select distinct t from cause;
end;

-- What depends on moment `at`, up to moment `until`: other moments, and for which of the places that each of them writes. As in `flow`,
-- null stands for all of them, and 0 for where the program goes on.
create function reached_from(at bigint, until bigint, decisions boolean default true) returns table (t bigint, goes_to int8range)
stable language sql begin atomic
    with recursive effect(t, goes_to) as (
        select $1, null::int8range
        union
        select f.t, f.goes_to from effect e join flow f on f.source = e.t
        where f.t <= $2 and ($3 or f.via <> 'path') and f.goes_to is distinct from 'empty' and coalesce(e.goes_to @> f.place, true)
    )
    select t, goes_to from effect;
end;

-- Every moment that depends on moment `at`
create function effects(at bigint, until bigint, decisions boolean default true) returns table (t bigint) stable language sql begin atomic
    select distinct t from reached_from($1, $2, $3);
end;

-- Every value that depends on moment `at`, and where it was written. The same moments can write others that do not, and those are not here.
create function changes(at bigint, until bigint, decisions boolean default true) returns table (t bigint, place bigint, value bigint)
stable language sql begin atomic
    select distinct w.t, w.place, w.value from reached_from($1, $2, $3) r join written w on w.t = r.t and coalesce(r.goes_to @> w.place, true);
end;

-- How did `cause` lead to `effect`? The shortest chain from one to the other, in the order in which it happened. A step in it
-- says by what it depends on the one before: a register, a place in memory, or a decision.
create function chain(cause bigint, effect bigint, decisions boolean default true)
returns table (t bigint, via text) language plpgsql set search_path from current as $$
declare
    steps int := 0;     -- from here to the effect
    link record;
begin
    -- `place` is what counts of all that moment t wrote, as in causes(), or -1 for everything. The next moment has read it at `place_read`.
    create temp table if not exists reached (t bigint, place bigint, distance int not null, next bigint, next_place bigint,
                                             via text, place_read bigint, primary key (t, place)) on commit drop;
    truncate reached;
    insert into reached values (effect, -1, 0);
    while not exists (select from reached r where r.t = cause) loop
        insert into reached
        select distinct on (f.source, 2) f.source, least(f.place, 2147483648), steps + 1, r.t, r.place, f.via, f.place
        from reached r join flow f on f.t = r.t
        where r.distance = steps and f.source >= cause and (decisions or f.via <> 'path')
          and f.goes_to is distinct from 'empty' and (r.place = -1 or coalesce(f.goes_to @> r.place, true))
        -- A value explains more than a decision. Of the bytes of a word, the first one stands for all.
        order by f.source, 2, f.via = 'path', f.t desc, f.place, f.via, r.place
        on conflict do nothing;
        exit when not found;
        steps := steps + 1;
    end loop;
    select r.* into link from reached r where r.t = cause order by r.via = 'path', r.next desc, r.place_read, r.via limit 1;
    while link.t is not null loop
        t := link.t;
        return next;
        via := case link.via when 'path' then 'decided by that' else place_name(link.place_read) end;
        select r.* into link from reached r where r.t = link.next and r.place = link.next_place;
    end loop;
end $$;

-- Where did the value come from with which moment `effect` failed? Goes back from there, one step at a time, for as long as there is
-- something that the recording has seen. A wrong address was computed from other values. If the instruction itself is what failed, it
-- was wrong to come there, so this is about what the last jump or branch went by.
create function origin(effect bigint) returns table (t bigint, via text) stable language sql begin atomic
    with recursive back(t, place, how) as (
        select $1, case when (select cause not between 4 and 7 from trap where trap.t = $1) then 0 end::bigint, null::text
        union all
        select f.source, f.place, case f.via when 'path' then 'decided by that' else place_name(f.place) end
        from back b cross join lateral (
            select f.via, f.place, f.source from flow f
            where f.t = b.t and f.goes_to is distinct from 'empty' and coalesce(f.goes_to @> b.place, true)
              and (f.via <> 'path' or b.place = 0)
              -- What was loaded or stored is what matters, and not where.
              and (f.via <> 'a' or not exists (select from memory_step m where m.t = f.t))
            -- Constants often are put into a register just before they are used. So of two registers, the older one says more. Of the
            -- bytes of a word it is the one that was written last.
            order by f.via = 'path', f.source = 0, case f.via when 'memory' then -f.source else f.source end, f.place limit 1) f
        where f.source > 0
    )
    select t, lag(how) over (order by t) from back order by t;
end;
