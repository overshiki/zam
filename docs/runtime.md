# Deep Dive into the Caml Light Runtime System: Engineering a Production-Quality Functional Language VM

## Abstract

This article provides an in-depth technical analysis of the Caml Light runtime system—the execution engine that powered OCaml's predecessor. We examine the memory management architecture, the generational garbage collector, the abstract machine interpreter with its dual-stack design, and the intricate techniques used to achieve efficient execution of ML programs on 1990s hardware. Drawing from the actual source code of the ZINC Abstract Machine runtime (~10,000 lines of C), we reveal the engineering trade-offs and optimizations that made efficient functional language implementation practical.

---

## 1. Introduction: The Runtime as a Systems Engineering Challenge

The Caml Light runtime, developed by Xavier Leroy at INRIA in 1990, represents a pivotal achievement in programming language implementation. At approximately 200KB of compiled code, it delivered:

- **Generational garbage collection** with incremental major collection
- **Efficient closure representation** supporting currying and partial application
- **Exception handling** with constant-time raise
- **C interoperability** with automatic memory management
- **Portability** across Unix, DOS, Macintosh, and 16-bit embedded systems

This article examines the runtime's architecture, focusing on implementation details that textbooks often omit: the write barriers, the page table for heap addressing, the incremental GC pacing, and the register allocation strategies for the abstract machine.

---

## 2. Value Representation: The Art of Bit Packing

### 2.1 The Tagged Pointer Scheme

Caml Light uses a classic tagged representation where integers are immediate and heap objects are aligned pointers:

```c
/* From mlvalues.h */
#define Is_long(x)   (((x) & 1) == 1)    /* LSB set = immediate integer */
#define Is_block(x)  (((x) & 1) == 0)    /* LSB clear = heap pointer */

#define Val_long(x)  (((long)(x) << 1) + 1)
#define Long_val(x)  ((x) >> 1)
```

This gives 31-bit (or 63-bit on 64-bit systems) integers with a single tag bit. The trade-off is acceptable because:
1. ML integers overflow to arbitrary-precision seamlessly
2. Heap pointers are naturally aligned (multiples of 4 or 8)
3. Arithmetic on immediate integers requires no memory allocation

### 2.2 Block Headers: Packing Metadata Efficiently

Every heap object has a header word encoding size, color (for GC), and tag:

```
32-bit header layout:
+----------------------------------+--------+--------+
|          wosize (22 bits)        | color  |  tag   |
|          (word size)             | (2bits)| (8bits)|
+----------------------------------+--------+--------+
bits 31                           10 9      8 7      0
```

```c
/* From gc.h and mlvalues.h */
#define Make_header(wosize, tag, color) \
    (((header_t) (wosize) << 10) + (color) + (tag_t) (tag))

#define Tag_hd(hd)      ((tag_t) ((hd) & 0xFF))
#define Wosize_hd(hd)   ((mlsize_t) ((hd) >> 10))
#define Color_hd(hd)    ((color_t) ((hd) & Black))  /* Black = 0x300 */
```

**Key insight**: The 8-bit tag supports 256 different block types. Tags below `No_scan_tag` (252) indicate blocks containing values that must be scanned by the GC. Higher tags are for raw data (strings, doubles, abstract pointers).

### 2.3 Closure Representation

Closures are two-word blocks with a special tag:

```c
#define Closure_wosize 2
#define Closure_tag (No_scan_tag - 1)  /* 251 */

#define Code_val(val) (((code_t *) (val)) [0])  /* Pointer to code */
#define Env_val(val)  (Field(val, 1))            /* Environment */
```

This compact representation means:
- **Partial application**: The `GRAB` instruction can create a closure in O(1) time
- **Environment sharing**: Multiple closures can share the same environment structure
- **Cache efficiency**: Code pointer and environment travel together through the cache

---

## 3. Memory Architecture: A Generational Nursery

### 3.1 The Two-Generation Model

The Caml Light heap is divided into:

1. **Minor heap** (young generation): A small, contiguous area for new allocations
2. **Major heap** (old generation): A growable area of memory chunks for long-lived objects

```c
/* From minor_gc.c */
asize_t minor_heap_size;        /* Configurable, default 32KB */
char *young_start, *young_end;  /* Bounds of minor heap */
char *young_ptr;                /* Next allocation position (bump pointer) */
```

**Allocation on the minor heap** is simply pointer bumping:

```c
/* From memory.h - the Alloc_small macro */
#define Alloc_small(result, wosize, tag) { \
    char *_res_ = young_ptr; \
    young_ptr += Bhsize_wosize (wosize); \
    if (young_ptr > young_end){ \
      Setup_for_gc; \
      minor_collection (); \
      Restore_after_gc; \
      /* retry allocation */ \
    } \
    Hd_hp (_res_) = Make_header ((wosize), (tag), Black); \
    (result) = Val_hp (_res_); \
}
```

The check `young_ptr > young_end` triggers a **minor collection** when the nursery fills up.

### 3.2 The Page Table: Address Space Mapping

A critical data structure is the **page table** that maps addresses to heap regions:

```c
/* From major_gc.c */
char *page_table;           /* Byte per page: In_heap, Not_in_heap, etc. */
asize_t page_table_size;

#define Page(p) ((asize_t)(p) >> Page_log)  /* Page_log = 12 (4KB pages) */
#define Is_in_heap(p) (page_table[Page(p)] == In_heap)
#define Is_young(p)   ((char *)(p) >= young_start && (char *)(p) < young_ptr)
```

**Why this matters**: The GC needs to determine in O(1) time whether any pointer refers to the heap (and thus needs tracing) or is an immediate integer or external pointer. The page table enables this without tagging pointers (which would steal more bits).

### 3.3 Heap Growth and Fragmentation Management

The major heap grows by allocating chunks from `malloc`:

```c
/* From memory.c */
static char *expand_heap(mlsize_t request)
{
    asize_t malloc_request = round_heap_chunk_size(Bhsize_wosize(request));
    char *mem = aligned_malloc(malloc_request + sizeof(heap_chunk_head),
                               sizeof(heap_chunk_head));
    /* ... insert into sorted chunk list, update page table ... */
}
```

**Tricky technique**: Chunks are kept in a sorted linked list to support:
1. **Coalescing**: Adjacent free blocks can be merged
2. **Address-ordered allocation**: Improves locality and enables efficient merging
3. **Dynamic page table expansion**: As heap grows, the page table is reallocated

---

## 4. Garbage Collection: Incremental and Pauseless

### 4.1 The Four-Color Mark-and-Sweep

Caml Light uses a classic tri-color marking scheme with a fourth color for free blocks:

```c
/* From gc.h */
#define White (0 << 8)  /* Unvisited, potentially garbage */
#define Gray  (1 << 8)  /* Visited, children not yet scanned */
#define Blue  (2 << 8)  /* Free block (on free list) */
#define Black (3 << 8)  /* Visited, children scanned */
```

### 4.2 Minor Collection: Copying Live Data

When the minor heap fills, live objects are promoted to the major heap:

```c
/* From minor_gc.c - simplified */
static void oldify(value *p, value v)
{
    if (Is_block(v) && Is_young(v)) {
        if (Is_blue_val(v)) {
            /* Already forwarded - use forwarding pointer */
            *p = Field(v, 0);
        } else {
            /* Allocate in major heap and copy */
            result = alloc_shr(Wosize_val(v), Tag_val(v));
            *p = result;
            /* Set up forwarding pointer */
            Hd_val(v) = Bluehd_hd(Hd_val(v));
            Field(v, 0) = result;
            /* Recursively process children */
            oldify_children(result, v);
        }
    }
}
```

**Forwarding pointers**: The evacuated object is overwritten with a "blue" header pointing to the new location. This handles sharing correctly—subsequent references to the same object follow the forwarding pointer.

### 4.3 The Reference Table: Tracking Old→Young Pointers

A crucial invariant: **the minor GC must find ALL references to young objects**. Since old objects can point to young ones (via mutation), Caml Light maintains a **reference table** (remembered set):

```c
/* From minor_gc.c */
value **ref_table, **ref_table_ptr, **ref_table_limit;

void modify(value *fp, value val)  /* From memory.h */
{
    value _old_ = *(fp);
    *(fp) = (val);
    if (Is_in_heap(fp)) {
        if (Is_block(val) && Is_young(val) && !(Is_block(_old_) && Is_young(_old_))) {
            /* Old object now points to young object - record it */
            *ref_table_ptr++ = (fp);
            if (ref_table_ptr >= ref_table_limit) realloc_ref_table();
        }
    }
}
```

**The write barrier**: Every heap mutation goes through `Modify()`, which checks if we're creating an old→young pointer. If so, the field address is added to the reference table. During minor GC, these locations are scanned as additional roots.

### 4.4 Incremental Major Collection

To avoid long pauses, the major GC works in **slices**:

```c
/* From major_gc.c */
void major_collection_slice()
{
    if (gc_phase == Phase_mark) {
        /* Do proportional work based on allocation rate */
        mark_slice(work_to_do);
    } else {
        sweep_slice(work_to_do);
    }
}
```

**Work-based pacing**: The amount of work done per slice is proportional to the allocation since the last slice. This maintains the invariant that the GC makes progress faster than mutator allocation, preventing heap explosion.

The mark phase uses a **gray stack** (actually a growable array):

```c
static value *gray_vals;
value *gray_vals_cur, *gray_vals_end;

void darken(value v)
{
    if (Is_block(v) && Is_in_heap(v) && Is_white_val(v)) {
        Hd_val(v) = Grayhd_hd(Hd_val(v));
        *gray_vals_cur++ = v;
        if (gray_vals_cur >= gray_vals_end) realloc_gray_vals();
    }
}
```

**Tricky optimization**: When the gray stack fills, instead of failing, Caml Light sets a flag `heap_is_pure = 0` and continues. The marking code then rescans the heap linearly to find gray objects it missed. This trades some performance for robustness.

### 4.5 The Free List: Address-Ordered with Coalescing

Sweeping builds the free list while merging adjacent blocks:

```c
/* From freelist.c */
char *fl_merge_block(char *bp)
{
    /* Try to merge with next block */
    adj = bp + Bosize_hd(hd);
    if (adj == (char *) Hp_bp(cur)) {
        /* Merge with next free block */
        Hd_bp(bp) = Make_header(Wosize_hd(hd) + Whsize_bp(cur), 0, Blue);
    }
    /* Try to merge with previous block */
    if (prev + Bosize_bp(prev) == (char *) Hp_bp(bp)) {
        /* Merge with previous */
        Hd_bp(prev) = Make_header(..., Blue);
    } else {
        /* Insert into free list */
        Hd_bp(bp) = Bluehd_hd(hd);
        Next(bp) = cur;
        Next(prev) = bp;
    }
}
```

**Address-ordered allocation**: The free list is kept sorted by address, enabling O(1) coalescing during sweep. Allocation uses a "rover" pointer (`fl_prev`) to cycle through the list, improving distribution.

---

## 5. The Abstract Machine: Dual-Stack Architecture

### 5.1 Register Set

The ZAM uses a carefully chosen set of registers:

```c
/* From interp.c */
register code_t pc;      /* Program counter - MUST be in a register */
register value accu;     /* Accumulator - result of last computation */
register value *asp;     /* Argument stack pointer */
register value *rsp;     /* Return stack pointer */
value env;               /* Current environment (heap-allocated) */
int cache_size;          /* Size of volatile environment cache on return stack */
```

**Architecture-specific optimizations**: For GCC on various architectures, Caml Light uses `asm` register assignments:

```c
#if defined(__GNUC__) && defined(__mips__)
  register code_t pc asm("$16");
  register value accu asm("$17");
  /* ... */
#elif defined(__GNUC__) && defined(i386)
  register code_t pc asm("%esi");
  /* ... */
#endif
```

### 5.2 The Dual Stack Design

The ZAM uses two separate stacks:

```
ARGUMENT STACK (asp)          RETURN STACK (rsp)
+-------------+ High         +------------------+ High
|   MARK      |              |   trap_frame     | <-- tp (exception handler)
|   value     |              |   return_frame   |
|   value     |              |   cached value   |
|    ...      |              |   cached value   |
+-------------+ Low          +------------------+ Low
```

**Why two stacks?**
1. **Environment caching**: The return stack stores local variables alongside return addresses
2. **Partial application**: The MARK sentinel on the argument stack enables `GRAB` to detect argument exhaustion
3. **Exception handling**: Trap frames on the return stack preserve stack state for unwinding

### 5.3 The Environment Cache: Mixed Representation

A key innovation is the **mixed environment**:

```c
/* Access macro from interp.c */
#define access(n) (cache_size > n ? rsp[n] : Field(env, n - cache_size))
```

Local variables are stored on the **return stack** (fast, no allocation). When a closure is created, `heapify_env()` moves them to the heap:

```c
#define heapify_env() \
    /* Allocate new environment block on major heap */ \
    /* Copy cache_size values from return stack */ \
    /* Update env pointer and reset cache_size */
```

**Performance impact**: For the common case of a function that doesn't create closures, **zero heap allocation** occurs during execution.

### 5.4 Instruction Dispatch: Threaded Code

For GCC, Caml Light uses **direct threading** for optimal dispatch:

```c
/* From interp.c */
#ifdef DIRECT_JUMP
  static void *jumptable[] = {
#   include "jumptbl.h"  /* &&lbl_CONSTBYTE, &&lbl_CONSTSHORT, ... */
  };

# define Instruct(name) lbl_##name
# define Next cur_instr = *pc++; goto *jumptable[cur_instr]
#else
# define Instruct(name) case name
# define Next break
#endif
```

The `jumptbl.h` file contains GCC "label as value" extensions—pointers to code locations. This eliminates the switch statement overhead, achieving near-native performance for dispatch.

### 5.5 Key Instructions: GRAB and APPLY

**GRAB**: The heart of the push-enter model

```c
Instruct(GRAB):
    if (*asp != MARK) {
        /* Have argument: pop to environment cache */
        *--rsp = *asp++;
        cache_size++;
    } else {
        /* No more arguments: create closure for partial application */
        if (cache_size) heapify_env();
        Alloc_small(accu, Closure_wosize, Closure_tag);
        Code_val(accu) = pc;      /* Current code position */
        Env_val(accu) = env;      /* Current environment */
        /* Return to caller */
        pc = retsp->pc;
        env = retsp->env;
        cache_size = retsp->cache_size;
        pop_ret_frame();
    }
    Next;
```

**APPLY**: Function application

```c
Instruct(APPLY):
    push_ret_frame();
    retsp->pc = pc;
    retsp->env = env;
    retsp->cache_size = cache_size;
    *--rsp = *asp++;        /* Move function from arg stack to return stack */
    cache_size = 1;
    pc = Code_val(accu);    /* Jump to function code */
    env = Env_val(accu);
    goto check_stacks;      /* Check for stack overflow */
```

---

## 6. Exception Handling: Constant-Time Unwinding

### 6.1 Trap Frames on the Return Stack

Exception handlers are stored in **trap frames** interleaved with return frames:

```c
/* From stacks.h */
struct trap_frame {
    code_t pc;                  /* Handler code address */
    value env;                  /* Saved environment */
    int cache_size;             /* Saved cache size */
    value *asp;                 /* Saved argument stack position */
    struct trap_frame *tp;      /* Link to previous trap frame */
};

extern struct trap_frame *tp;   /* Current trap frame pointer */
```

### 6.2 Raising Exceptions

```c
Instruct(RAISE):
    if ((value *) tp >= trap_barrier) debugger(TRAP_BARRIER);
    
    /* Restore entire machine state from trap frame */
    rsp = (value *) tp;
    pc = trapsp->pc;
    env = trapsp->env;
    cache_size = trapsp->cache_size;
    asp = trapsp->asp;
    tp = trapsp->tp;
    pop_trap_frame();
    
    *--rsp = accu;        /* Push exception value as "result" */
    cache_size++;
    Next;                 /* Continue at handler */
```

**Constant time**: Raising an exception is O(1)—no stack unwinding or destructor calls. This is crucial for functional programming where exceptions are used for control flow (e.g., `Not_found`).

### 6.3 C Stack Safety

When calling C primitives, the runtime saves/restores all registers:

```c
#define Setup_for_c_call \
    push_ret_frame(); \
    retsp->env = env; \
    retsp->cache_size = cache_size; \
    extern_asp = asp; \
    extern_rsp = rsp;

#define Restore_after_c_call \
    asp = extern_asp; \
    rsp = extern_rsp; \
    env = retsp->env; \
    pop_ret_frame();
```

This allows C code to trigger GC (which may move the stacks) safely.

---

## 7. C Interoperability: The Primitive Interface

### 7.1 The Primitive Table

Caml Light exports C functions through a unified table:

```c
/* From prims.c */
c_primitive cprim[] = {
    compare, equal, notequal,          /* Comparisons */
    format_float, float_of_string,     /* Float operations */
    gc_stat, gc_minor, gc_major,       /* GC control */
    open_descriptor, input_char,       /* I/O */
    sys_exit, sys_time, sys_getenv,    /* System */
    /* ... 80+ primitives ... */
    0
};

char *names_of_cprim[] = { "compare", "equal", ... };
```

### 7.2 The C_CALL Instructions

The bytecode has specialized instructions for calling C primitives by arity:

```c
Instruct(C_CALL1):
    Setup_for_c_call;
    accu = (cprim[u16pc])(accu);
    Restore_after_c_call;
    pc += SHORT;
    Next;

Instruct(C_CALLN):
    int n = *pc++;
    *--asp = accu;
    Setup_for_c_call;
    accu = (cprim[u16pc])(asp, n);  /* Pass arg array and count */
    Restore_after_c_call;
    asp += n;
    Next;
```

**Arity specialization**: C_CALL1 through C_CALL5 avoid array allocation for common cases.

---

## 8. Startup and Runtime Parameters

### 8.1 Program Loading

The bytecode file format (from `exec.h`):

```c
struct exec_trailer {
    unsigned long code_size;     /* Bytecode section */
    unsigned long data_size;     /* Pre-initialized global data */
    unsigned long symbol_size;   /* Symbol table (for debugging) */
    unsigned long debug_size;    /* Debug information */
    unsigned long magic;         /* EXEC_MAGIC = 0x434C3037 "CL07" */
};
```

The runtime supports three execution modes:
1. `camlrun bytecode.byt` — explicit runtime
2. `#!/usr/bin/camlrun` — shebang scripts
3. Concatenated runtime+bytecode — standalone executables

### 8.2 Runtime Configuration

Environment variable `CAMLRUNPARAM` controls GC behavior:

```c
/* From main.c */
char *opt = getenv("CAMLRUNPARAM");
while (*opt != '\0') {
    switch (*opt++) {
    case 's': sscanf(opt, "=%ld", &minor_heap_init); break;  /* Minor heap size */
    case 'i': sscanf(opt, "=%ld", &heap_chunk_init); break;  /* Major heap increment */
    case 'o': sscanf(opt, "=%d", &percent_free_init); break; /* Overhead target */
    case 'v': sscanf(opt, "=%d", &verbose_init); break;      /* Verbosity */
    }
}
```

---

## 9. Key Engineering Insights

### 9.1 Why Two Stacks Instead of One?

Modern VMs (JVM, .NET) use a unified operand stack. Caml Light's dual-stack design enables:

1. **Environment caching**: Local variables stay in CPU cache-friendly linear memory
2. **Fast exception unwinding**: Trap frames are naturally nested with return frames
3. **Efficient partial application**: The MARK sentinel enables O(1) arity checking

### 9.2 The Page Table Trade-off

Using a byte-per-page table (4KB pages → 0.024% overhead) enables:
- O(1) heap membership tests for write barriers
- No pointer tagging (preserves 31 bits for integers)
- Easy heap expansion without relocating existing data

### 9.3 Incremental GC Pacing

The work-based scheduling formula (from `major_gc.c`):

```c
mark_slice(2 * (100 - percent_free) 
           * (allocated_words * 3 / percent_free / 2 + extra_heap_memory));
```

This ensures the GC makes progress proportional to mutator allocation, preventing heap explosion while minimizing pause times.

### 9.4 Portability Techniques

The code uses extensive abstraction for portability:

```c
/* From misc.h */
#ifdef __STDC__
#define P(x) x          /* ANSI prototypes */
#else
#define P(x) ()         /* K&R style */
#endif

#ifdef SIXTEEN
typedef char huge * addr;  /* 8086 far pointers */
#else
typedef char * addr;
#endif
```

---

## 10. Conclusion: Lessons for Modern Runtime Design

The Caml Light runtime demonstrates several principles still relevant today:

1. **Generational GC with write barriers** remains the gold standard for functional languages
2. **Tagged integers** provide fast arithmetic with seamless overflow handling
3. **Dual-stack abstract machines** offer elegant solutions to currying and exception handling
4. **Incremental collection** enables soft real-time applications
5. **Careful register allocation** (even with C constraints) significantly improves interpreter performance

The ~200KB runtime footprint (with 2MB self-hosting memory) proved that functional languages could run efficiently on modest 1990s hardware. Modern OCaml has evolved significantly (adding a native code compiler, modernizing the runtime), but the fundamental architecture—generational GC, abstract machine with environment caching, efficient exception handling—remains directly traceable to these foundations.

---

## References

1. Xavier Leroy, "The ZINC experiment: An economical implementation of the ML language," INRIA Technical Report 117, 1990.
2. Caml Light 0.75 source code, INRIA Rocquencourt.
3. Xavier Leroy, "From Krivine's machine to the Caml implementations," 2000.
