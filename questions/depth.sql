-- How much of its stack does each task need? The deepest point, and where the program was then.
select distinct on (w.stack) w.stack, y.size, y.address + y.size - p.value as used, place_name(s.pc) as deepest_in
from written p join turn w on p.t + 1 between w.since and w.until join symbol y on y.name = w.stack join step s on s.t = p.t
where p.place = 2
order by w.stack, p.value;
