-- Why did it crash? From the first change from outside to the first fault after it.
select min(t) as t from outside \gset flip_
select min(t) as t from trap where cause in (1, 2, 5, 7) and t > :flip_t \gset crash_

select c.via, s.t, s.at, s.text, s.what
from chain(:flip_t, :crash_t) c join story s using (t)
order by s.t;
