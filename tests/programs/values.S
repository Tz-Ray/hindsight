# Which value goes where: control registers, atomic instructions, and memory that nobody has written
.globl _start
_start:
    # Writes to a control register that do not read it. The second one changes nothing, and is the one to be read.
    li t0, 5
    csrw mscratch, t0
second:
    csrw mscratch, t0
    csrr t1, mscratch

    # Two values change places, in a control register and in memory. Neither depends on the other.
    li a0, 6
swap:
    csrrw a0, mscratch, a0
after_swap:
    mv a1, a0
    la t0, word
    li a2, 7
exchange:
    amoswap.w a3, a2, (t0)
after_exchange:
    mv a4, a3
    lw a5, 0(t0)

    # The sum depends on both, but what was there before only on itself.
    li a2, 8
add:
    amoadd.w a3, a2, (t0)
after_add:
    mv a4, a3
    lw a5, 0(t0)

    # Somebody has the lock already. Without lr.w, sc.w fails and stores nothing, though its value is what is there.
    la t0, lock
    li t1, 1
take:
    sw t1, 0(t0)
again:
    sc.w t3, t1, (t0)
    beqz t3, 1f
look:
    lw t4, 0(t0)
1:
    la t0, nobody
unset:
    lw t5, 0(t0)

    # The page at 0x87000000 keeps what is written, too.
    li t0, 0x87000000
    sw t1, 16(t0)
    lw t2, 16(t0)

    # The address to come back to does not depend on the pointer.
    la t0, routine
call:
    jalr s0, 0(t0)
back:
    mv s1, s0

    li t1, 0x100000
    li t2, 0x5555
    sw t2, 0(t1)
1:  j 1b

routine:
    jr s0

.data
.type word, @object
.size word, 4
word: .word 9
.bss
.type lock, @object
.size lock, 4
lock: .space 4
.type nobody, @object
.size nobody, 4
nobody: .space 4
