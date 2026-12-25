-- What did the flipped bit change? Every variable that got a value computed from it, and when that happened first
select coalesce(y.name, 'the stack of ' || replace(r.stack, 'other', 'the kernel')) as variable, count(*) as bytes_written, min(c.t) as t
from changes((select min(t) from outside), (select max(t) from step), decisions => false) c
     left join symbol y on c.place >= y.address and c.place < y.address + y.size
     left join turn r on c.t between r.since and r.until
where c.place >= 2147483648
group by 1 order by t;
