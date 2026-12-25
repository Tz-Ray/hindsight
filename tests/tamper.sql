-- Can the check fail? Changes one number in the recording at a time and counts who notices.
-- Run it in the schema of a recording. Everything is rolled back.
--
-- `random()` is seeded, so a failure can be repeated.

create or replace function pg_temp.tamper(tries int) returns table (what text, tried bigint, unnoticed bigint) language plpgsql as $$
declare
    how record;
    victim bigint;
    chosen bigint[];
    noticed boolean;
begin
    perform setseed(0.25);
    for how in
        select * from (values
            ('result',  'step', 'result = result # (1::bigint << (random() * 31)::int)', 'result is not null'),
            ('a',       'step', 'a = a # (1::bigint << (random() * 31)::int)', 'a is not null and pc in (select pc from instruction where rs1 > 0)'),
            ('b',       'step', 'b = b # (1::bigint << (random() * 31)::int)', 'b is not null and pc in (select pc from instruction where rs2 > 0)'),
            ('address', 'step', 'address = address # (1::bigint << (random() * 31)::int)', 'address is not null'),
            ('loaded',  'step', 'loaded = loaded # (1::bigint << (random() * 7)::int)', 'loaded is not null and address >= 2147483648'),
            -- Only what was in memory before can tell that this is not right.
            ('loaded and result', 'step', 'loaded = loaded # 1, result = result # 1', 'loaded is not null and result is not null and address >= 2147483648'),
            ('stored',  'step', 'stored = stored # (1::bigint << (random() * 7)::int)', 'stored is not null and address >= 2147483648'),
            ('pc',      'step', 'pc = (select pc from instruction where pc <> step.pc order by random() limit 1)', 'true'),
            ('cause',   'trap', 'cause = cause # (1::bigint << (random() * 3)::int)', 'true'),
            ('value',   'trap', 'value = value # (1::bigint << (random() * 31)::int)', 'true')
        ) as v(name, place, change, victims)
    loop
        what := how.name; tried := 0; unnoticed := 0;
        execute format('select array(select t from %I where %s order by random() limit $1)', how.place, how.victims) into chosen using tries;
        foreach victim in array chosen loop
            execute format('update %I set %s where t = $1', how.place, how.change) using victim;
            perform pg_temp.read_again(victim);
            -- Only what is near the change can be wrong, and looking there is quick. The order needs all moments, so it comes last.
            select exists (select from wrong_step where t = victim)
                or exists (select from wrong_value where t = victim)
                or exists (select from wrong_trap where t = victim)
                or exists (select from wrong_order where t between victim - 1 and victim) into noticed;
            tried := tried + 1;
            if not noticed then
                unnoticed := unnoticed + 1;
                raise notice 'nobody noticed another % at t = %', how.name, victim;
            end if;
            -- Back to what it was
            delete from step where t = victim;
            insert into step select * from pg_temp.steps where t = victim;
            delete from trap where t = victim;
            insert into trap select * from pg_temp.traps where t = victim;
            perform pg_temp.read_again(victim);
        end loop;
        return next;
    end loop;
end $$;

-- As if flow.sql had seen this step: what it read is in `flow` too.
create or replace function pg_temp.read_again(victim bigint) returns void language sql as $$
    update flow f set value = case f.via when 'a' then s.a when 'b' then s.b when 'memory' then s.loaded >> 8 * (f.place - s.address)::int & 255 else s.loaded end
    from step s where s.t = victim and f.t = victim and f.via <> 'path' and (f.via <> 'memory' or f.place - s.address between 0 and 3);
$$;

begin;
create temp table steps as select * from step;
create temp table traps as select * from trap;
create index on steps (t);
analyze steps;
select * from pg_temp.tamper(:tries);
rollback;
