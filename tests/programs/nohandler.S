# Fails, and nobody has said where the handler is. So the processor goes to address 0, where nothing is, and that fails as well,
# and again leads to address 0.
.globl _start
_start:
    li a0, 1
    .word 0
