# Atomic instructions that cannot do what they want. Some say so in a register, and some with an exception.
.globl _start
_start:
    la t0, handler
    csrw mtvec, t0
    la a0, word
    li a1, 7
    li a2, 8                    # where nothing is

    # sc.w only stores where the last lr.w was, and only once. Otherwise it does not even look whether it could.
    sc.w a3, a1, (a0)
    add s2, s2, a3
    sc.w a3, a1, (a2)
    add s2, s2, a3
    lr.w a4, (a0)
    sc.w a3, a1, (a2)
    add s2, s2, a3
    sc.w a3, a1, (a0)
    add s2, s2, a3
    lr.w a4, (a0)
    sc.w a3, a1, (a0)
    add s2, s2, a3              # adds 0

    # At an odd address, all of them are exceptions. (QEMU 9.2.4 says something else about the last two, see `like_qemu` in
    # crates/machine.)
    la s1, 1f
    addi a5, a0, 2
    lr.w a4, (a5)
1:  la s1, 1f
    sc.w a4, a1, (a5)
1:  la s1, 1f
    amoadd.w a4, a1, (a5)
1:
    # In user mode, `closed` can only be read. What is behind it may not be touched at all.
    la t0, closed
    srli t0, t0, 2
    csrw pmpaddr0, t0
    addi t0, t0, 1
    csrw pmpaddr1, t0
    li t0, 0x090f
    csrw pmpcfg0, t0
    la t0, user
    csrw mepc, t0
    mret
user:
    la a0, closed
    sc.w a3, a1, (a0)
    add s2, s2, a3
    addi a5, a0, 4
    sc.w a3, a1, (a5)
    add s2, s2, a3
    la s1, 1f
    lr.w a4, (a0)
    sc.w a4, a1, (a0)
1:  la s1, 1f
    amoswap.w a4, a1, (a0)
1:
    # Six times 1, and the causes 4, 6, 6, 7 and 7
    addi s2, s2, -36
    li t1, 0x100000
    slli s2, s2, 16
    li t0, 0x3333
    or t0, t0, s2
    sw t0, 0(t1)
1:  j 1b

.balign 4
handler:
    csrr t0, mcause
    add s2, s2, t0
    csrr t1, mtval
    csrw mepc, s1
    mret

.data
word: .word 9
closed: .word 5
