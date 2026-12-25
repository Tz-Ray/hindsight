-- Why did it crash? From the first change from outside to the first fault after it. If nothing came from outside, from where the
-- value that did it was first computed.
select coalesce(min(t), 0) as t from outside \gset flip_
select coalesce(min(t), 0) as t from trap where cause in (1, 2, 5, 7) and t > :flip_t \gset crash_

select c.via, s.t, s.at, s.text, s.what
from chain(case :flip_t when 0 then (select min(t) from causes(:crash_t, decisions => false)) else :flip_t end, :crash_t, decisions => :flip_t > 0) c
     -- "offset 0" makes PostgreSQL look up these few moments. Otherwise it puts everything that ever happened into words first.
     cross join lateral (select * from story where story.t = c.t offset 0) s
order by s.t;
