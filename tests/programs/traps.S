# One failure after the other. The handler prints mcause, mepc and mtval, and goes on behind the instruction.
# traps.txt is what QEMU 9.2.4 prints:
#   qemu-system-riscv32 -M virt -icount shift=6,sleep=off -bios none -kernel traps.elf -nographic

.macro try what:vararg
    la s1, 9f
    \what
9:
.endm

.globl _start
_start:
    la sp, stack_top
    la t0, handler
    csrw mtvec, t0
    li a1, 0x1234
    li a2, 0x90000000           # there is no memory

    # Pointers to nowhere
    li a0, 0
    try lw a1, 8(a0)
    try lbu a1, 0(a0)
    try sw a1, 120(a0)
    try lw a1, 0(a2)
    try sh a1, 6(a2)
    try lr.w a1, (a2)
    try amoadd.w a1, a2, (a2)
    try sc.w a6, a1, (a2)       # no exception: without lr.w before it, it does not even try
    addi a4, sp, 2
    try lr.w a1, (a4)           # an odd address
    try jr a0
    try jalr a3, 4(a2)

    # Words that are no instruction, first the one that compilers put where nobody should come
    try .half 0
    try .word 0x00002063        # a branch, but not one that exists
    try .word 0xffffffff
    try ebreak
    try ecall

    # No load has changed a1, and sc.w has put 1 into a6. Otherwise the status is 1.
    li t0, 0x1235
    add a1, a1, a6
    sub a1, a1, t0
    snez a1, a1
    slli a1, a1, 16
    li t0, 0x3333
    or t0, t0, a1
    li t1, 0x100000
    sw t0, 0(t1)
1:  j 1b

.balign 4
handler:
    li a5, ' '
    csrr a0, mcause
    call print
    csrr a0, mepc
    call print
    li a5, '\n'
    csrr a0, mtval
    call print
    li a0, 0
    csrw mepc, s1
    mret

# a0 as eight digits, and then the character in a5
print:
    li t0, 0x10000000
    li t2, 28
1:  srl t1, a0, t2
    andi t1, t1, 15
    addi t1, t1, 48
    li t3, 58
    blt t1, t3, 2f
    addi t1, t1, 39
2:  sb t1, 0(t0)
    addi t2, t2, -4
    bgez t2, 1b
    sb a5, 0(t0)
    ret

.bss
.balign 16
stack: .space 512
stack_top:
