/*
 * Superpage sfence.vma test for
 *   qemu-system-riscv64 -M virt -m 3G -cpu rv64,h=true,svnapot=true -bios none
 *
 * Maps VA 0x40000000 with one page pointing at PA_A, loads from
 * VA+TOUCH_OFF (this caches a TLB entry), repoints the page at PA_B,
 * runs sfence.vma, then loads VA+TOUCH_OFF again. A correct TLB returns the
 * PA_B value. A stale entry returns the PA_A value.
 *
 * Knobs (pass as -DNAME or -DNAME=value when assembling):
 *   LEVEL      0 = 4 KiB page, 1 = 2 MiB megapage (default), 2 = 1 GiB gigapage
 *   NAPOT      with LEVEL=0: use a 64 KiB Svnapot page (16 identical PTEs)
 *   VIRT       run the test in VS-mode (H extension): the page is in the
 *              VS-stage table (vsatp), G-stage is Bare (hgatp = 0)
 *   TOUCH_OFF  offset inside the page that is loaded
 *              (default 0x1000, or 0 for a plain 4 KiB page)
 *   FENCE_OFF  offset inside the page passed in rs1 (default 0)
 *   FENCE_ALL  use "sfence.vma zero, zero" (full flush) instead
 *
 * Result goes to the virt test finisher, which becomes QEMU's exit code:
 *   0 = pass, 1 = stale TLB entry, 2 = unexpected trap (test bug)
 */

#ifndef LEVEL
#define LEVEL 1
#endif
#ifndef FENCE_OFF
#define FENCE_OFF 0
#endif

#define ROOT   0x80100000          /* root page table (level 2) */
#define L1     0x80101000          /* level-1 table, used when LEVEL <= 1 */
#define L0     0x80102000          /* level-0 table, used when LEVEL == 0 */
#define VA     0x40000000          /* VA of the page under test */
#define FINISH 0x100000            /* virt test finisher MMIO */

/* Leaf PTE for physical address pa: V R W X A D set (0xcf) */
#define PTE(pa)  ((((pa) >> 12) << 10) | 0xcf)
/* Non-leaf PTE pointing to the next-level table: only V set */
#define PTR(pa)  ((((pa) >> 12) << 10) | 1)
/* Svnapot 64 KiB leaf: N bit (63) set, PPN low 4 bits = 0b1000 */
#define NAPOT_PTE(pa) (0x8000000000000000 | (((((pa) >> 12) | 0x8)) << 10) | 0xcf)

#if defined(NAPOT) && LEVEL != 0
#error "NAPOT needs LEVEL=0"
#endif

#if LEVEL == 0
#define PA_A      0x80200000
#define PA_B      0x80400000
#define LEAF_SLOT L0               /* L0[0] holds the leaf */
#ifdef NAPOT
#define PAGE_SIZE 0x10000
#define NLEAF     16
#define LEAF_PTE(pa) NAPOT_PTE(pa)
#else
#define PAGE_SIZE 0x1000
#define NLEAF     1
#define LEAF_PTE(pa) PTE(pa)
#endif
#elif LEVEL == 1
#define PAGE_SIZE 0x200000
#define PA_A      0x80200000
#define PA_B      0x80400000
#define LEAF_SLOT L1               /* L1[0] holds the leaf */
#define NLEAF     1
#define LEAF_PTE(pa) PTE(pa)
#elif LEVEL == 2
#define PAGE_SIZE 0x40000000
#define PA_A      0xC0000000       /* needs -m 3G */
#define PA_B      0x100000000
#define LEAF_SLOT (ROOT + 8)       /* root[1] holds the leaf */
#define NLEAF     1
#define LEAF_PTE(pa) PTE(pa)
#else
#error "LEVEL must be 0, 1 or 2"
#endif

#ifndef TOUCH_OFF
#if PAGE_SIZE > 0x1000
#define TOUCH_OFF 0x1000
#else
#define TOUCH_OFF 0
#endif
#endif

#if TOUCH_OFF >= PAGE_SIZE || FENCE_OFF >= PAGE_SIZE
#error "TOUCH_OFF and FENCE_OFF must be inside the page"
#endif

/* Write the leaf PTE(s) mapping VA to physical address pa (clobbers t0-t2) */
.macro set_leaf pa
    li    t0, LEAF_SLOT
    li    t1, LEAF_PTE(\pa)
    li    t2, NLEAF
1:  sd    t1, 0(t0)
    addi  t0, t0, 8
    addi  t2, t2, -1
    bnez  t2, 1b
.endm

    .section .text
    .globl _start
_start:
    /* ---- M-mode setup (no address translation here) ---- */
    la    t0, trap                 /* any trap goes to "trap" */
    csrw  mtvec, t0
    li    t0, -1                   /* PMP: let S-mode access all memory */
    csrw  pmpaddr0, t0
    li    t0, 0x1f
    csrw  pmpcfg0, t0

    li    t0, PA_A + TOUCH_OFF     /* old data */
    li    t1, 0xAAAA
    sd    t1, 0(t0)
    li    t0, PA_B + TOUCH_OFF     /* new data */
    li    t1, 0xBBBB
    sd    t1, 0(t0)

    /* Page tables: identity-map MMIO (root[0]) and code (root[2]) */
    li    t0, ROOT
    li    t1, PTE(0)
    sd    t1, 0(t0)
    li    t1, PTE(0x80000000)
    sd    t1, 16(t0)
#if LEVEL <= 1
    li    t1, PTR(L1)              /* root[1] -> L1 table */
    sd    t1, 8(t0)
#endif
#if LEVEL == 0
    li    t0, L1                   /* L1[0] -> L0 table */
    li    t1, PTR(L0)
    sd    t1, 0(t0)
#endif
    set_leaf PA_A                  /* page under test -> PA_A */

    li    t0, (8 << 60) | (ROOT >> 12)   /* Sv39, root table */
#ifdef VIRT
    csrw  0x280, t0                /* vsatp: VS-stage uses our tables */
    csrw  0x680, zero              /* hgatp = Bare: guest PA == host PA */
    li    t0, 1 << 39              /* mstatus.MPV = 1: mret enters VS-mode */
    csrs  mstatus, t0
#else
    csrw  satp, t0
#endif
    sfence.vma

    li    t0, 3 << 11              /* mstatus.MPP = S, then "return" to S/VS */
    csrc  mstatus, t0
    li    t0, 1 << 11
    csrs  mstatus, t0
    la    t0, test
    csrw  mepc, t0
    mret

    /* ---- S-mode (or VS-mode) test, translation on ---- */
test:
    li    s0, VA + TOUCH_OFF
    ld    t0, 0(s0)                /* cache TLB entry; reads 0xAAAA */
    set_leaf PA_B                  /* repoint the page at PA_B */
#ifdef FENCE_ALL
    sfence.vma
#else
    li    a0, VA + FENCE_OFF
    sfence.vma a0, zero
#endif
    ld    t0, 0(s0)                /* must read 0xBBBB */
    li    t1, 0xBBBB
    li    t2, FINISH
    bne   t0, t1, fail
    li    t0, 0x5555               /* pass -> exit 0 */
    sw    t0, 0(t2)
    j     hang                     /* shutdown is async; don't fall into fail */
fail:
    li    t0, 0x13333              /* fail -> exit 1 */
    sw    t0, 0(t2)
hang:
    j     hang

trap:
    li    t2, FINISH
    li    t0, 0x23333              /* trap -> exit 2 */
    sw    t0, 0(t2)
    j     trap
