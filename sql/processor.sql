-- What a RISC-V processor does, as expressions. PostgreSQL puts such functions into the query that calls them, so they cost no
-- call for each row. Values are 0 to 2^32 - 1, and only become signed where the instruction says so.

create schema if not exists riscv;

create or replace function riscv.u32(x bigint) returns bigint immutable parallel safe language sql
    return x & 4294967295;

create or replace function riscv.signed(x bigint) returns bigint immutable parallel safe language sql
    return (x # 2147483648) - 2147483648;

create or replace function riscv.hex(x bigint) returns text immutable parallel safe language sql
    return '0x' || lpad(to_hex(x), 8, '0');

-- What goes into rd. Null for instructions that have no result.
create or replace function riscv.result(op text, pc bigint, length smallint, imm bigint, a bigint, b bigint, loaded bigint, stored bigint)
returns bigint immutable parallel safe language sql return
case op
    when 'addi'  then (a + imm) & 4294967295
    when 'lw'    then loaded
    when 'add'   then (a + b) & 4294967295
    when 'lui'   then imm & 4294967295
    when 'auipc' then (pc + imm) & 4294967295
    when 'jal'   then pc + length
    when 'jalr'  then pc + length
    when 'lbu'   then loaded
    when 'lhu'   then loaded
    when 'lb'    then ((loaded # 128) - 128) & 4294967295
    when 'lh'    then ((loaded # 32768) - 32768) & 4294967295
    when 'slti'  then (riscv.signed(a) < imm)::int
    when 'sltiu' then (a < imm & 4294967295)::int
    when 'xori'  then a # (imm & 4294967295)
    when 'ori'   then a | (imm & 4294967295)
    when 'andi'  then a & (imm & 4294967295)
    when 'slli'  then (a << imm::int) & 4294967295
    when 'srli'  then a >> imm::int
    when 'srai'  then (riscv.signed(a) >> imm::int) & 4294967295
    when 'sub'   then (a - b) & 4294967295
    when 'sll'   then (a << (b & 31)::int) & 4294967295
    when 'srl'   then a >> (b & 31)::int
    when 'sra'   then (riscv.signed(a) >> (b & 31)::int) & 4294967295
    when 'slt'   then (riscv.signed(a) < riscv.signed(b))::int
    when 'sltu'  then (a < b)::int
    when 'xor'   then a # b
    when 'or'    then a | b
    when 'and'   then a & b
    when 'mul'   then (riscv.signed(a) * riscv.signed(b)) & 4294967295
    when 'mulh'  then (riscv.signed(a) * riscv.signed(b)) >> 32 & 4294967295
    when 'mulhsu' then (riscv.signed(a) * b) >> 32 & 4294967295
    when 'mulhu' then div(a::numeric * b, 4294967296)::bigint
    when 'div'   then case b when 0 then 4294967295 else riscv.signed(a) / riscv.signed(b) & 4294967295 end
    when 'divu'  then case b when 0 then 4294967295 else a / b end
    when 'rem'   then case b when 0 then a else riscv.signed(a) % riscv.signed(b) & 4294967295 end
    when 'remu'  then case b when 0 then a else a % b end
    when 'scw'   then (stored is null)::int
    else case when op like 'amo%' or op like 'csr%' or op = 'lrw' then loaded end
end;

-- What goes to memory or into a control register
create or replace function riscv.stored(op text, word bigint, a bigint, b bigint, loaded bigint)
returns bigint immutable parallel safe language sql return
case op
    when 'sw'      then b
    when 'sb'      then b & 255
    when 'sh'      then b & 65535
    when 'scw'     then b
    when 'amoswap' then b
    when 'amoadd'  then (loaded + b) & 4294967295
    when 'amoxor'  then loaded # b
    when 'amoand'  then loaded & b
    when 'amoor'   then loaded | b
    when 'amomin'  then case when riscv.signed(loaded) < riscv.signed(b) then loaded else b end
    when 'amomax'  then case when riscv.signed(loaded) > riscv.signed(b) then loaded else b end
    when 'amominu' then least(loaded, b)
    when 'amomaxu' then greatest(loaded, b)
    when 'csrrw'   then a
    when 'csrrs'   then loaded | a
    when 'csrrc'   then loaded & ~a
    -- The immediate is where other instructions have the number of rs1.
    when 'csrrwi'  then word >> 15 & 31
    when 'csrrsi'  then loaded | (word >> 15 & 31)
    when 'csrrci'  then loaded & ~(word >> 15 & 31)
end;

create or replace function riscv.address(op text, imm bigint, a bigint) returns bigint immutable parallel safe language sql return
case when op in ('lw', 'sw', 'lbu', 'sb', 'lb', 'lh', 'lhu', 'sh') then (a + imm) & 4294967295
     when op like 'amo%' or op in ('lrw', 'scw') then a end;

create or replace function riscv.bytes(op text) returns int immutable parallel safe language sql return
case when op in ('lbu', 'lb', 'sb') then 1 when op in ('lh', 'lhu', 'sh') then 2
     when op in ('lw', 'sw', 'lrw', 'scw') or op like 'amo%' then 4 end;

-- Where the next instruction is, if there is no trap
create or replace function riscv.next(op text, pc bigint, length smallint, imm bigint, a bigint, b bigint, loaded bigint)
returns bigint immutable parallel safe language sql return
case when case op
        when 'jal'  then true
        when 'beq'  then a = b
        when 'bne'  then a <> b
        when 'blt'  then riscv.signed(a) < riscv.signed(b)
        when 'bge'  then riscv.signed(a) >= riscv.signed(b)
        when 'bltu' then a < b
        when 'bgeu' then a >= b
        else false end then (pc + imm) & 4294967295
     when op = 'jalr' then (a + imm) & 4294967294
     when op = 'mret' then loaded
     else pc + length end;

-- Control registers, and which of their bits a program can write in any way it likes
create table if not exists riscv.control_name (number smallint primary key, name text not null, writable bigint not null);
insert into riscv.control_name values
    (768, 'mstatus', 0), (772, 'mie', 2184), (773, 'mtvec', 4294967292), (774, 'mcounteren', 7), (262, 'scounteren', 7),
    (832, 'mscratch', 4294967295), (833, 'mepc', 4294967294), (834, 'mcause', 4294967295), (835, 'mtval', 4294967295),
    (770, 'medeleg', 0), (771, 'mideleg', 0), (384, 'satp', 0),
    (3072, 'cycle', 0), (3073, 'time', 0), (3074, 'instret', 0), (3200, 'cycleh', 0), (3201, 'timeh', 0), (3202, 'instreth', 0),
    (3857, 'mvendorid', 0), (3858, 'marchid', 0), (3859, 'mimpid', 0), (3860, 'mhartid', 0), (769, 'misa', 0), (836, 'mip', 0)
on conflict do nothing;
insert into riscv.control_name select 928 + n, 'pmpcfg' || n, 0 from generate_series(0, 3) n on conflict do nothing;
insert into riscv.control_name select 944 + n, 'pmpaddr' || n, 0 from generate_series(0, 15) n on conflict do nothing;

create table if not exists riscv.cause_name (cause bigint primary key, name text not null);
insert into riscv.cause_name values
    (0, 'instruction address misaligned'), (1, 'instruction access fault'), (2, 'illegal instruction'), (3, 'breakpoint'),
    (4, 'load address misaligned'), (5, 'load access fault'), (6, 'store address misaligned'), (7, 'store access fault'),
    (8, 'call from user mode'), (11, 'call from machine mode'),
    (2147483651, 'software interrupt'), (2147483655, 'timer interrupt'), (2147483659, 'external interrupt')
on conflict do nothing;
