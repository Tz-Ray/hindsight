/** Questions that only make sense on the page, where `:t` is the moment that it shows. */
export const MEMORY = `-- The start of what the kernel knows about its tasks, at the moment that the page shows. That is :t.
select place_name(word) as address, riscv.hex(word_at(word, :t)) as value
from symbol, generate_series(address, address + 60, 4) word
where name = 'esc_context';`;

export const RIGHT = `-- PostgreSQL knows what each instruction of a RISC-V processor does, and works everything out again.
select * from checked;`;

export const CHANGED = `-- Flip a bit in the result of one instruction, check everything again, and undo it.
begin;
update step set result = result # 16 where t = (select min(t) from step where t >= :t and result is not null);
select * from checked;
rollback;`;

export const TABLES = `select c.relname as name, case c.relkind when 'r' then 'table' else 'view' end as kind,
       string_agg(a.attname, ', ' order by a.attnum) as columns
from pg_class c join pg_attribute a on a.attrelid = c.oid
where c.relnamespace = current_schema()::regnamespace and c.relkind in ('r', 'v') and a.attnum > 0
group by 1, 2 order by 2, 1;`;
