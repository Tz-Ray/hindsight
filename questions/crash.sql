-- Why did it crash? From the first change from outside to the first fault after it.
select min(t) as t from outside \gset flip_
select min(t) as t from trap where cause in (1, 2, 5, 7) and t > :flip_t \gset crash_

select c.via, s.t, s.at, s.text, s.what
from chain(:flip_t, :crash_t) c
     -- "offset 0" makes PostgreSQL look up these few moments. Otherwise it puts everything that ever happened into words first.
     cross join lateral (select * from story where story.t = c.t offset 0) s
order by s.t;
