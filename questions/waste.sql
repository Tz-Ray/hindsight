-- Work for nothing: results that nobody ever read before they were written over.
with written_to as (
    select w.t, exists (select from flow f where f.source = w.t and f.place = w.place) as used,
           lead(w.t) over (partition by w.place order by w.t) is not null as replaced
    from written w where w.t > 0 and (w.place < 32 or w.place >= 2147483648)
), result as (
    -- One of the bytes that it wrote is enough.
    select t, not bool_or(used) and bool_and(replaced) as for_nothing from written_to group by t
)
select l.at, l.text, count(*) as times, count(*) filter (where r.for_nothing) as for_nothing
from result r join step s using (t) join listing l using (pc)
group by l.at, l.text, l.pc having count(*) filter (where r.for_nothing) > 0
order by for_nothing desc limit 20;
