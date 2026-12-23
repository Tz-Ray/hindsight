-- What do the tasks share? Memory that one of them writes and another one reads or writes, and which routines do it.
with access as (
    select w.stack, m.address + n as place, m.stored is not null as writes, m.pc
    from memory_step m join turn w on m.t between w.since and w.until, generate_series(0, m.bytes - 1) n
    where m.address >= 2147483648
)
select regexp_replace(place_name(place), '\+.*', '') as variable, count(distinct place) as bytes,
       string_agg(distinct stack, ', ') filter (where writes) as written_by,
       string_agg(distinct stack, ', ') filter (where not writes) as read_by
from access
where place in (select place from access group by place having count(distinct stack) > 1 and bool_or(writes))
group by 1 order by 2 desc;
