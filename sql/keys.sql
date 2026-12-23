-- After loading, because it is quicker so.

-- Assembly code often does not say how long a routine is. Then it goes on up to the next name.
update symbol set size = coalesce((select min(address) from symbol after where after.address > symbol.address) - address, 0) where size = 0;

alter table symbol add primary key (address, name);
alter table instruction add primary key (pc);
alter table start_register add primary key (number);
alter table start_control add primary key (number);
alter table start_memory add primary key (address);
alter table step add primary key (t);
alter table trap add primary key (t);
alter table control add primary key (number, t);
alter table outside add primary key (t);
create index on step (pc, t);
analyze symbol, instruction, start_register, start_control, start_memory, step, trap, control, outside;
