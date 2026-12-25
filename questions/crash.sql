-- Why did it crash? From the first change from outside to the first fault after it. If nothing came from outside, it begins where the
-- value that did it was computed: an address, or what the last jump or branch went by if it led to where no instruction is.
select coalesce(min(t), 0) as t from outside \gset flip_
select coalesce(min(t), 0) as t from trap where cause in (1, 2, 4, 5, 6, 7) and t > :flip_t \gset crash_

select c.via, s.t, s.at, s.text, s.what
from (select * from chain(:flip_t, :crash_t) where :flip_t > 0
      union all
      select * from origin(:crash_t) where :flip_t = 0) c
     -- "offset 0" makes PostgreSQL look up these few moments. Otherwise it puts everything that ever happened into words first.
     cross join lateral (select * from story where story.t = c.t offset 0) s
order by s.t;
