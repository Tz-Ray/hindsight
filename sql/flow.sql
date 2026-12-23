-- The whole state of the computer at every moment, and where every value came from.
--
-- A place is where a value can be: 1 to 31 are the registers, from 0x80000000 on it is a byte of memory, and what is between
-- them are the control registers. The numbers do not collide, so one table is enough for all.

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
select address + n, t, stored >> 8 * n & 255 from memory_step, generate_series(0, bytes - 1) n where stored is not null
union all
select address, t, after from outside;

alter table written add primary key (place, t);
analyze written;

-- Every value that a step read: from which place, and which step had written it there.
create table flow (
    t           bigint not null,
    via         text not null,          -- a, b: the two registers of the instruction; memory; control;
                                        -- path: no value, but the decision that led here
    place       bigint not null,
    source      bigint,                 -- 0 if it was there from the start; null for devices, which nobody recorded
    value       bigint
);

-- One pass over all writes and reads, sorted by place and time, finds the last write before each read. At the same t, reading
-- comes first.
insert into flow
with access as (
    select t, 'a' as via, rs1::bigint as place, a as value from step join instruction using (pc) where a is not null and rs1 > 0
    union all
    select t, 'b', rs2, b from step join instruction using (pc) where b is not null and rs2 > 0
    union all
    select t, 'memory', address + n, loaded >> 8 * n & 255 from memory_step, generate_series(0, bytes - 1) n where loaded is not null
    union all
    select t, 'control', case op when 'mret' then 833 else imm end, loaded
    from step join instruction using (pc) where loaded is not null and address is null
    union all
    select t, null, place, null from written
)
select t, via, place, source, value
from (select *, max(t) filter (where via is null) over (partition by place order by t, via is null) as source from access) numbered
where via is not null;

insert into flow select t, 'path', 0, because, null from step where because is not null;

alter table flow add primary key (t, via, place);
create index on flow (source, t);
analyze flow;
