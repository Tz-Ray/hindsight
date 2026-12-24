-- What did the flipped bit change? Every variable that got a value computed from it, and when that happened first
select coalesce(y.name, 'the stack of ' || replace(r.stack, 'other', 'the kernel')) as variable, count(*) as bytes_written, min(w.t) as t
from effects((select min(t) from outside), (select max(t) from step), decisions => false) e
     join written w using (t)
     left join symbol y on w.place >= y.address and w.place < y.address + y.size
     left join turn r on w.t between r.since and r.until
where w.place >= 2147483648
group by 1 order by t;
