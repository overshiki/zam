/* Tracing support for differential testing with Haskell model */

#ifndef _TRACE_H
#define _TRACE_H

#include <stdio.h>
#include <stdarg.h>
#include "mlvalues.h"

/* Trace file - set to NULL to disable tracing */
extern FILE *trace_file;

/* Initialize tracing */
extern void trace_init(const char *filename);

/* Close tracing */
extern void trace_close(void);

/* Trace event functions */
extern void trace_push(value v);
extern void trace_pushmark(void);
extern void trace_pop(void);
extern void trace_apply(code_t addr);
extern void trace_appterm(code_t addr);
extern void trace_return(code_t addr);
extern void trace_let(value v);
extern void trace_endlet(int n);
extern void trace_grab(void);
extern void trace_access(int n, value v);
extern void trace_closure(code_t addr);
extern void trace_branch(int offset);
extern void trace_branchif(int taken);
extern void trace_branchif_cmp(const char *op, value accu, value cmp);
extern void trace_getglobal(int slot);
extern void trace_setglobal(int slot);
extern void trace_prim(const char *name);
extern void trace_pc(code_t pc);
extern void trace_stack_resize(const char *which, int old_size, int new_size);
extern void trace_state(const char *where, code_t pc, value accu, int cache_size);

/* Macros for easy tracing */
#define TRACE_PUSH(v) if (trace_file) trace_push(v)
#define TRACE_PUSHMARK() if (trace_file) trace_pushmark()
#define TRACE_POP() if (trace_file) trace_pop()
#define TRACE_APPLY(addr) if (trace_file) trace_apply(addr)
#define TRACE_APPTERM(addr) if (trace_file) trace_appterm(addr)
#define TRACE_RETURN(addr) if (trace_file) trace_return(addr)
#define TRACE_LET(v) if (trace_file) trace_let(v)
#define TRACE_ENDLET(n) if (trace_file) trace_endlet(n)
#define TRACE_GRAB() if (trace_file) trace_grab()
#define TRACE_ACCESS(n, v) if (trace_file) trace_access(n, v)
#define TRACE_CLOSURE(addr) if (trace_file) trace_closure(addr)
#define TRACE_BRANCH(off) if (trace_file) trace_branch(off)
#define TRACE_BRANCHIF(t) if (trace_file) trace_branchif(t)
#define TRACE_BRANCHIF_CMP(op, accu, cmp) if (trace_file) trace_branchif_cmp(op, accu, cmp)
#define TRACE_GETGLOBAL(s) if (trace_file) trace_getglobal(s)
#define TRACE_SETGLOBAL(s) if (trace_file) trace_setglobal(s)
#define TRACE_PRIM(name) if (trace_file) trace_prim(name)
#define TRACE_PC(pc) if (trace_file) trace_pc(pc)
#define TRACE_STACK_RESIZE(w, old, new) if (trace_file) trace_stack_resize(w, old, new)
#define TRACE_STATE(where, pc, accu, cs) if (trace_file) trace_state(where, pc, accu, cs)

#endif /* _TRACE_H */
