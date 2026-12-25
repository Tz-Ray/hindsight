-- From instruction words to what they mean, for RV32IMAC with control registers. Written from the manual, without a look at
-- the decoder in crates/machine, so that one checks the other.

-- The functions that return a table are merged into the query that calls them. Others would be planned again at every call.

-- Bits high..low of a word, moved to position `at`
create or replace function riscv.bits(word bigint, high int, low int, at int default 0) returns bigint immutable parallel safe language sql
    return (word >> low & (1::bigint << high - low + 1) - 1) << at;

-- A number of n bits with a sign
create or replace function riscv.extend(value bigint, n int) returns bigint immutable parallel safe language sql
    return (value # (1::bigint << n - 1)) - (1::bigint << n - 1);

create or replace function riscv.decode_full(word bigint)
returns table (length smallint, rd smallint, rs1 smallint, rs2 smallint, imm bigint, op text)
immutable parallel safe language sql begin atomic
    select 4::smallint,
        nullif(case when f.kind in ('branch', 'store', 'system', 'illegal') then 0 else bits(word, 11, 7) end, 0)::smallint,
        case when f.kind in ('upper', 'jal', 'system', 'illegal') or f.op like 'csrr_i' then null else bits(word, 19, 15) end::smallint,
        case when f.kind in ('register', 'branch', 'store') or f.kind = 'atomic' and f.op <> 'lrw' then bits(word, 24, 20) end::smallint,
        case f.kind
            when 'upper'  then extend(word & 4294963200, 32)
            when 'jal'    then extend(bits(word, 31, 31, 20) | bits(word, 19, 12, 12) | bits(word, 20, 20, 11) | bits(word, 30, 21, 1), 21)
            when 'branch' then extend(bits(word, 31, 31, 12) | bits(word, 7, 7, 11) | bits(word, 30, 25, 5) | bits(word, 11, 8, 1), 13)
            when 'store'  then extend(bits(word, 31, 25, 5) | bits(word, 11, 7), 12)
            when 'shift'  then bits(word, 24, 20)
            when 'immediate' then extend(bits(word, 31, 20), 12)
            when 'control' then bits(word, 31, 20)
        end,
        f.op
    from (select bits(word, 14, 12)::int + 1 as three, bits(word, 31, 25) as seven, bits(word, 31, 27) as five) p
    cross join lateral (
        select case when op is null then 'illegal' else kind end as kind, coalesce(op, 'illegal') as op from (values
            (55, 'upper', 'lui'),
            (23, 'upper', 'auipc'),
            (111, 'jal', 'jal'),
            (103, 'immediate', case three when 1 then 'jalr' end),
            (99, 'branch', ('{beq,bne,NULL,NULL,blt,bge,bltu,bgeu}'::text[])[three]),
            (3, 'immediate', ('{lb,lh,lw,NULL,lbu,lhu,NULL,NULL}'::text[])[three]),
            (35, 'store', ('{sb,sh,sw}'::text[])[three]),
            (19, case when three in (2, 6) then 'shift' else 'immediate' end,
                case when three = 2 and seven = 0 then 'slli' when three = 6 and seven = 0 then 'srli' when three = 6 and seven = 32 then 'srai'
                     else ('{addi,NULL,slti,sltiu,xori,NULL,ori,andi}'::text[])[three] end),
            (51, 'register', case seven when 0 then ('{add,sll,slt,sltu,xor,srl,or,and}'::text[])[three]
                                        when 1 then ('{mul,mulh,mulhsu,mulhu,div,divu,rem,remu}'::text[])[three]
                                        when 32 then case three when 1 then 'sub' when 6 then 'sra' end end),
            (15, 'system', case when three in (1, 2) then 'fence' end),
            (47, 'atomic', case when three = 3 then case five when 0 then 'amoadd' when 1 then 'amoswap' when 2 then case when bits(word, 24, 20) = 0 then 'lrw' end when 3 then 'scw'
                when 4 then 'amoxor' when 8 then 'amoor' when 12 then 'amoand' when 16 then 'amomin' when 20 then 'amomax'
                when 24 then 'amominu' when 28 then 'amomaxu' end end),
            (115, case when three = 1 then 'system' else 'control' end,
                case when three > 1 then ('{NULL,csrrw,csrrs,csrrc,NULL,csrrwi,csrrsi,csrrci}'::text[])[three]
                     when word = 115 then 'ecall' when word = 1048691 then 'ebreak' when word = 807403635 then 'mret'
                     when word = 273678451 then 'wfi' when seven = 9 and bits(word, 11, 7) = 0 then 'sfencevma' end)
        ) as form(opcode, kind, op) where opcode = word & 127
        union all
        select 'illegal', 'illegal'
        limit 1) f;
end;

create or replace function riscv.decode_short(word bigint)
returns table (length smallint, rd smallint, rs1 smallint, rs2 smallint, imm bigint, op text)
immutable parallel safe language sql begin atomic
    select 2::smallint, case when f.op is not null then nullif(f.rd, 0) end::smallint, case when f.op is not null then f.rs1 end::smallint,
           case when f.op is not null then f.rs2 end::smallint, case when f.op is not null then f.imm end, coalesce(f.op, 'illegal')
    from (select bits(word, 11, 7) as r, 8 + bits(word, 9, 7) as r1, 8 + bits(word, 4, 2) as r2, bits(word, 6, 2) as r3,
                 extend(bits(word, 12, 12, 5) | bits(word, 6, 2), 6) as small,
                 extend(bits(word, 12, 12, 11) | bits(word, 11, 11, 4) | bits(word, 10, 9, 8) | bits(word, 8, 8, 10) | bits(word, 7, 7, 6)
                      | bits(word, 6, 6, 7) | bits(word, 5, 3, 1) | bits(word, 2, 2, 5), 12) as jump,
                 extend(bits(word, 12, 12, 8) | bits(word, 11, 10, 3) | bits(word, 6, 5, 6) | bits(word, 4, 3, 1) | bits(word, 2, 2, 5), 9) as branch,
                 bits(word, 12, 10, 3) | bits(word, 6, 6, 2) | bits(word, 5, 5, 6) as offset_,
                 bits(word, 12, 12) = 1 as twelve) p
    cross join lateral (
        -- What is reserved has no name here, and is illegal.
        select * from (values
            -- quadrant and bits 15..13
            (0, 0, r2, 2, null::bigint, bits(word, 12, 11, 4) | bits(word, 10, 7, 6) | bits(word, 6, 6, 2) | bits(word, 5, 5, 3),
                case when bits(word, 12, 5) <> 0 then 'addi' end),
            (0, 2, r2, r1, null, offset_, 'lw'),
            (0, 6, null, r1, r2, offset_, 'sw'),
            (1, 0, r, r, null, small, 'addi'),
            (1, 1, 1, null, null, jump, 'jal'),
            (1, 2, r, 0, null, small, 'addi'),
            (1, 3, r, case r when 2 then 2 end, null,
                case r when 2 then extend(bits(word, 12, 12, 9) | bits(word, 6, 6, 4) | bits(word, 5, 5, 6) | bits(word, 4, 3, 7) | bits(word, 2, 2, 5), 10)
                       else small << 12 end, case when small = 0 then null when r = 2 then 'addi' else 'lui' end),
            (1, 4, r1, r1, case bits(word, 11, 10) when 3 then r2 end,
                case bits(word, 11, 10) when 3 then null when 2 then small else r3 end,
                case when bits(word, 11, 10) = 2 then 'andi' when twelve then null
                     when bits(word, 11, 10) = 0 then 'srli' when bits(word, 11, 10) = 1 then 'srai'
                     else ('{sub,xor,or,and}'::text[])[bits(word, 6, 5)::int + 1] end),
            (1, 5, null, null, null, jump, 'jal'),
            (1, 6, null, r1, 0, branch, 'beq'),
            (1, 7, null, r1, 0, branch, 'bne'),
            (2, 0, r, r, null, r3, case when not twelve then 'slli' end),
            (2, 2, r, 2, null, bits(word, 12, 12, 5) | bits(word, 6, 4, 2) | bits(word, 3, 2, 6), case when r <> 0 then 'lw' end),
            (2, 4, case when r3 <> 0 then r when twelve and r <> 0 then 1 end,
                case when r3 = 0 then nullif(r, 0) when twelve then r else 0 end,
                nullif(r3, 0),
                case when r3 = 0 and r <> 0 then 0 end,
                case when r3 <> 0 then 'add' when r <> 0 then 'jalr' when twelve then 'ebreak' end),
            (2, 6, null, 2, r3, bits(word, 12, 9, 2) | bits(word, 8, 7, 6), 'sw')
        ) as form(quadrant, three, rd, rs1, rs2, imm, op) where quadrant = word & 3 and three = bits(word, 15, 13)
        union all
        select null, null, null, null, null, null, 'illegal'
        limit 1) f;
end;

create or replace function riscv.decode(word bigint)
returns table (length smallint, rd smallint, rs1 smallint, rs2 smallint, imm bigint, op text)
immutable parallel safe language sql begin atomic
    select d.* from decode_full(word) d where word & 3 = 3
    union all
    select d.* from decode_short(word & 65535) d where word & 3 <> 3;
end;
