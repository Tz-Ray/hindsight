-- Who relied on memory that nobody had written? Such a value is 0 here, and anything on real hardware. Only makes sense for a
-- recording that begins with the start of the program.
select place_name(m.address) as address, l.at as reader, l.text, count(*) as times
from flow f join memory_step m using (t) join listing l using (pc)
where f.via = 'memory' and f.source = 0 and f.value = 0 and f.place = m.address
  -- What the program brought along is known.
  and f.place > (select max(address) from start_memory where value <> 0 and address < 2264924160)
  and f.place < 2264924160
group by 1, 2, 3 order by times desc, address limit 20;
