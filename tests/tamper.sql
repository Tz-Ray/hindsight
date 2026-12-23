-- Can the check fail? Changes one number in the recording at a time and counts who notices.
-- Run it in the schema of a recording. Everything is rolled back.
--
-- `random()` is seeded, so a failure can be repeated.

create or replace function pg_temp.tamper(tries int) returns table (what text, tried bigint, unnoticed bigint) language plpgsql as $$
declare
    how record;
    victim bigint;
    chosen bigint[];
    seen bigint;
begin
    perform setseed(0.25);
    for how in
        select * from (values
            ('result',  'update step set result = result # (1::bigint << (random() * 31)::int) where t = $1', 'result is not null'),
            ('a',       'update step set a = a # (1::bigint << (random() * 31)::int) where t = $1', 'a is not null and pc in (select pc from instruction where rs1 > 0)'),
            ('b',       'update step set b = b # (1::bigint << (random() * 31)::int) where t = $1', 'b is not null and pc in (select pc from instruction where rs2 > 0)'),
            ('address', 'update step set address = address # (1::bigint << (random() * 31)::int) where t = $1', 'address is not null'),
            ('loaded',  'update step set loaded = loaded # (1::bigint << (random() * 7)::int) where t = $1', 'loaded is not null and address >= 2147483648'),
            ('stored',  'update step set stored = stored # (1::bigint << (random() * 7)::int) where t = $1', 'stored is not null and address >= 2147483648'),
            ('pc',      'update step set pc = (select pc from instruction where pc <> step.pc order by random() limit 1) where t = $1', 'true')
        ) as v(name, change, victims)
    loop
        what := how.name; tried := 0; unnoticed := 0;
        execute 'select array(select t from step where t not in (select t from trap) and ' || how.victims || ' order by random() limit $1)'
            into chosen using tries;
        foreach victim in array chosen loop
            execute how.change using victim;
            -- Only what is near the change can be wrong, and looking there is quick. flow keeps what was read before.
            select count(*) into seen from (
                select from wrong_step where t = victim
                union all
                select from step s join pg_temp.original was using (t) join flow f on f.t = s.t join written w on w.place = f.place and w.t = f.source
                where s.t = victim and (f.via = 'a' and s.a <> w.value or f.via = 'b' and s.b <> w.value
                                        or f.via = 'memory' and s.loaded >> 8 * (f.place - was.address)::int & 255 <> w.value)
                union all
                select from step s join instruction i using (pc) join step after on after.t = s.t + 1
                where s.t = victim and after.pc <> next(i.op, s.pc, i.length, i.imm, s.a, s.b, s.loaded)
                union all
                select from step s join instruction i using (pc)
                where s.t = victim - 1 and next(i.op, s.pc, i.length, i.imm, s.a, s.b, s.loaded) <> (select pc from step where t = victim)
            ) noticed;
            tried := tried + 1;
            if seen = 0 then
                unnoticed := unnoticed + 1;
                raise notice 'nobody noticed another % at t = %', how.name, victim;
            end if;
            -- Back to what it was
            execute 'delete from step where t = $1' using victim;
            insert into step select * from pg_temp.original where t = victim;
        end loop;
        return next;
    end loop;
end $$;

begin;
create temp table original as select * from step;
create index on original (t);
analyze original;
select * from pg_temp.tamper(:tries);
rollback;
