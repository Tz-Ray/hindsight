# Three jumps to where no instruction is. The handler goes on with the next one.
.globl _start
_start:
    la sp, stack_top
    la t0, handler
    csrw mtvec, t0

    # A pointer to a routine, and somebody has put 0 there
    la s1, second
    la s0, callback
    call reset
    lw a1, 0(s0)
    jalr a1

    # A routine that writes over the address at which it has to go on
second:
    la s1, third
    call careless

    # A word that is there to fail, for a number that is too great
third:
    la s1, fourth
    li a0, 3
    call below_two

fourth:
    li t1, 0x100000
    li t2, 0x5555
    sw t2, 0(t1)
1:  j 1b

reset:
    la t0, callback
    sw zero, 0(t0)
    ret

careless:
    addi sp, sp, -16
    sw ra, 12(sp)
    li t2, 0x90000000
    mv t0, sp
    li t1, 4                    # there is room for three
1:  sw t2, 0(t0)
    addi t0, t0, 4
    addi t1, t1, -1
    bnez t1, 1b
    lw ra, 12(sp)
    addi sp, sp, 16
    ret

below_two:
    li t0, 2
    bltu a0, t0, 1f
    jal failed
1:  ret
failed:
    .half 0

.balign 4
handler:
    csrw mepc, s1
    mret

.data
.type callback, @object
.size callback, 4
callback: .word reset
.bss
.balign 16
stack: .space 512
stack_top:
