/* Tracing implementation for differential testing */

#include "trace.h"
#include "stacks.h"

FILE *trace_file = NULL;

void trace_init(const char *filename) {
    if (filename != NULL) {
        trace_file = fopen(filename, "w");
        if (trace_file != NULL) {
            fprintf(trace_file, "# ZAM Execution Trace\n");
            fprintf(trace_file, "# Format: EVENT_TYPE [args...]\n\n");
        }
    }
}

void trace_close(void) {
    if (trace_file != NULL) {
        fclose(trace_file);
        trace_file = NULL;
    }
}

/* Helper: convert value to readable format */
static void print_value(FILE *f, value v) {
    if (Is_long(v)) {
        fprintf(f, "I#%ld", Long_val(v));
    } else {
        fprintf(f, "B#%p", (void*)v);
    }
}

/* Helper: flush trace output */
static void trace_flush(void) {
    if (trace_file) fflush(trace_file);
}

void trace_push(value v) {
    fprintf(trace_file, "PUSH ");
    print_value(trace_file, v);
    fprintf(trace_file, "\n");
    trace_flush();
}

void trace_pushmark(void) {
    fprintf(trace_file, "PUSHMARK\n");
}

void trace_pop(void) {
    fprintf(trace_file, "POP\n");
}

void trace_apply(code_t addr) {
    fprintf(trace_file, "APPLY %p\n", (void*)addr);
}

void trace_appterm(code_t addr) {
    fprintf(trace_file, "APPTERM %p\n", (void*)addr);
}

void trace_return(code_t addr) {
    fprintf(trace_file, "RETURN %p\n", (void*)addr);
}

void trace_let(value v) {
    fprintf(trace_file, "LET ");
    print_value(trace_file, v);
    fprintf(trace_file, "\n");
    trace_flush();
}

void trace_endlet(int n) {
    fprintf(trace_file, "ENDLET %d\n", n);
}

void trace_grab(void) {
    fprintf(trace_file, "GRAB\n");
}

void trace_access(int n, value v) {
    fprintf(trace_file, "ACCESS %d ", n);
    print_value(trace_file, v);
    fprintf(trace_file, "\n");
}

void trace_closure(code_t addr) {
    fprintf(trace_file, "CLOSURE %p\n", (void*)addr);
}

void trace_branch(int offset) {
    fprintf(trace_file, "BRANCH %d\n", offset);
}

void trace_branchif(int taken) {
    fprintf(trace_file, "BRANCHIF %s\n", taken ? "true" : "false");
}

void trace_branchif_cmp(const char *op, value accu, value cmp) {
    fprintf(trace_file, "BRANCHIF%s accu=", op);
    print_value(trace_file, accu);
    fprintf(trace_file, " cmp=");
    print_value(trace_file, cmp);
    fprintf(trace_file, "\n");
}

void trace_getglobal(int slot) {
    fprintf(trace_file, "GETGLOBAL %d\n", slot);
}

void trace_setglobal(int slot) {
    fprintf(trace_file, "SETGLOBAL %d\n", slot);
}

void trace_prim(const char *name) {
    fprintf(trace_file, "PRIM %s\n", name);
}

void trace_pc(code_t pc) {
    fprintf(trace_file, "PC %p\n", (void*)pc);
}

void trace_stack_resize(const char *which, int old_size, int new_size) {
    fprintf(trace_file, "STACK_RESIZE %s %d %d\n", which, old_size, new_size);
}

void trace_state(const char *where, code_t pc, value accu, int cache_size) {
    fprintf(trace_file, "# STATE %s: pc=%p accu=", where, (void*)pc);
    print_value(trace_file, accu);
    fprintf(trace_file, " cache_size=%d\n", cache_size);
}
