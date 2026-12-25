# The devices that `computer` knows: waits until the UART can send, prints, looks for input, and turns the alarm off in the usual
# way, with the greatest number there is.
.globl _start
_start:
    la t0, handler
    csrw mtvec, t0
    li s0, 0x10000000
    la a0, text
1:  lbu a1, 0(a0)
    beqz a1, read
2:  lbu t1, 5(s0)               # is there room?
    andi t1, t1, 0x20
    beqz t1, 2b
    sb a1, 0(s0)
    addi a0, a0, 1
    j 1b
read:
    lbu a2, 0(s0)               # nobody has typed anything
after_read:
    addi a2, a2, 1

    # An alarm that rings at once, and then never again
    li t0, 0x02004000
    sw zero, 4(t0)
    sw zero, 0(t0)
    li t1, 0x80
    csrw mie, t1
    csrsi mstatus, 8
    nop
    nop
    lw a3, 0(t0)
    lw a4, 4(t0)
    addi s1, s1, -1             # 0 if there was one interrupt

    li t1, 0x100000
    slli s1, s1, 16
    li t0, 0x3333
    or t0, t0, s1
    sw t0, 0(t1)
1:  j 1b

.balign 4
handler:
    addi s1, s1, 1
    li t2, -1
    li t3, 0x02004000
    sw t2, 4(t3)
    sw t2, 0(t3)
    mret

.data
text: .asciz "hi\n"
