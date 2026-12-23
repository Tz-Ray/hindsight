-- What does the processor spend its time on, and for whom? The kernel has a stack of its own.
select w.stack as runs_on, regexp_replace(place_name(s.pc), '\+.*', '') as routine, count(*) as instructions,
       round(100.0 * count(*) / sum(count(*)) over (), 1) as percent
from (select pc, t from step) s join turn w on s.t between w.since and w.until
group by 1, 2 order by 3 desc limit 25;
