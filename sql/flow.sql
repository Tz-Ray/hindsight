-- The whole state of the computer at every moment, and where every value came from.
--
-- A place is where a value can be: 1 to 31 are the registers, then up to 4095 come the control registers, and from 0x80000000 on
-- it is a byte of memory. The numbers do not collide, so one table is enough for all. Between them are the devices. They are no
-- places, because what one reads there is not what was last written.

create view memory_step as
select s.t, s.pc, i.op, s.address, bytes(i.op) as bytes, s.loaded, s.stored
from step s join instruction i using (pc)
where s.address is not null and (s.loaded is not null or s.stored is not null);

create table written (
    place       bigint not null,
    t           bigint not null,        -- 0 for what was there when the recording began
    value       bigint not null
);

insert into written
select number, 0, value from start_register
union all
select number, 0, value from start_control where value is not null
union all
select address, 0, value from start_memory
union all
select i.rd, s.t, s.result from step s join instruction i using (pc) where s.result is not null
union all
select number, t, value from control where value is not null
union all
select address + n, t, stored >> 8 * n & 255 from memory_step, generate_series(0, bytes - 1) n
where stored is not null and address >= 2147483648
union all
select address, t, after from outside;

alter table written add primary key (place, t);
analyze written;

-- Every value that a step read: from which place, which step had written it there, and what the step did with it. Not here is
-- what an instruction does not name: that memory protection allows an access, that sc.w needs the lr.w before it, and that traps and
-- mret take something from mstatus and mtvec.
create table flow (
    t           bigint not null,
    via         text not null,          -- a, b: the two registers of the instruction; memory; control;
                                        -- path: no value, but the decision that led here
    place       bigint not null,
    source      bigint,                 -- 0 if it was there from the start; null for devices, which nobody recorded
    value       bigint,
    goes_to     int8range               -- the places for which it matters, with 0 for where the program goes on. Null: all
                                        -- that the step writes. Empty: none, because the instruction failed without it.
);

-- One pass over all writes and reads, sorted by place and time, finds the last write before each read. At the same t, reading
-- comes first.
insert into flow
with access as (
    select t, 'a' as via, rs1::bigint as place, a as value,
           case when cause between 4 and 7 then null       -- The address was wrong.
                when cause is not null then 'empty'
                when op = 'jalr' then int8range(0, 1)       -- What it writes is the address behind it.
                when op like 'csr%' then int8range(imm, imm + 1) end as goes_to
    from step join instruction using (pc) left join (select t, cause from trap) failed using (t) where a is not null and rs1 > 0
    union all
    select t, 'b', rs2, b,
           case when cause is not null or op = 'scw' and stored is null then 'empty'
                when op = 'scw' or op like 'amo%' then int8range(2147483648, null) end      -- What it writes to rd does not need it.
    from step join instruction using (pc) left join (select t, cause from trap) failed using (t) where b is not null and rs2 > 0
    union all
    select t, 'memory', address + n, loaded >> 8 * n & 255, case when op = 'amoswap' then int8range(1, 32) end
    from memory_step, generate_series(0, bytes - 1) n where loaded is not null
    union all
    select t, 'control', case op when 'mret' then 833 else imm end, loaded,
           case when op = 'mret' then int8range(0, 1) when op like 'csrrw%' then int8range(1, 32) end
    from step join instruction using (pc) where loaded is not null and address is null
    union all
    select t, null, place, null, null from written
)
select t, via, place, source, value, goes_to
from (select *, max(t) filter (where via is null) over (partition by place order by t, via is null) as source from access) numbered
where via is not null;

insert into flow select t, 'path', 0, because, null, null from step where because is not null;

alter table flow add primary key (t, via, place);
create index on flow (source, t);
analyze flow;
