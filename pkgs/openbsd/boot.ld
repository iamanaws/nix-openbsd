/* biosboot loads the whole ELF file, including its headers, at LOADADDR. */
SECTIONS {
  .bootpad (_boot_base + SIZEOF_HEADERS) : { BYTE(0) }
}
INSERT BEFORE .text;
