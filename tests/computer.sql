-- Does the computer in SQL do what was recorded? Run it in the schema of a recording that begins at the start of the program.
-- Prints the first differences, and how far they went the same way.
\set ON_ERROR_STOP 1
create temp table ran as select * from computer(least(:moments, (select max(t) from step)));

create temp view recorded as
select t, ns, pc, a, b, result, address, loaded, stored, cause from step left join (select t, cause from trap) x using (t)
union all
select t, ns, pc, null, null, null, null, null, null, cause from trap where not exists (select from step where step.t = trap.t);

create temp table difference as
select ran.t, to_jsonb(ran) as computed, to_jsonb(r) as recorded
from ran full join (select * from recorded where t <= least(:moments, (select max(t) from step))) r using (t)
where (ran.ns, ran.pc, ran.result, ran.address, ran.stored, ran.cause) is distinct from (r.ns, r.pc, r.result, r.address, r.stored, r.cause)
   or ran.a is distinct from r.a or ran.b is distinct from r.b
   -- Control registers that nobody looks at are only recorded.
   or ran.loaded is distinct from r.loaded and (r.result is not null or r.address is not null);

select t, side, place_name((x ->> 'pc')::bigint) as at, x from difference cross join lateral (values ('computed', computed), ('recorded', recorded)) v(side, x)
order by t, side limit 8;
select count(*) as moments, count(distinct pc) as places, count(cause) as traps, (select count(*) from difference) as different from ran;
