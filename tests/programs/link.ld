/* Code and data in segments of their own, as `record` has to know what is code. */
ENTRY(_start)
PHDRS { code PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); }
SECTIONS {
    . = 0x80000000;
    .text : { *(.text) } :code
    . = ALIGN(4096);
    .data : { *(.data) } :data
    .bss : { *(.bss) } :data
    /DISCARD/ : { *(.riscv.attributes) }
}
