#!/usr/bin/env python3
"""
Create bytecode for deep recursion testing.
"""

import struct

# Instruction opcodes (from instruct.h enum)
CONSTBYTE = 0
CONSTSHORT = 1
GETGLOBAL = 2
SETGLOBAL = 3
CUR = 4       # CLOSURE
BRANCH = 6
BRANCHIF = 7
BRANCHIFNOT = 8
ACCESS = 30
ACC0 = 31
ACC1 = 32
PUSH = 73
POP = 74
PUSHMARK = 75
APPLY = 60
RETURN = 61
APPTERM = 62
GRAB = 63
LET = 64
ENDLET = 68
ENDLET1 = 69
STOP = 58

# Primitives
ADDINT = 82
SUBINT = 83
EQ = 93

# Helper to encode short (2 bytes, little endian)
def short(n):
    return struct.pack('<h', n)

# Helper to encode unsigned short
def ushort(n):
    return struct.pack('<H', n)

def add_trailer(code, data=bytes(24)):
    """
    Add Caml Light trailer for the C runtime.
    Includes a data section (24 bytes minimum for compatibility).
    """
    code_size = len(code)
    data_size = len(data)
    trailer = struct.pack('>IIIII', code_size, data_size, 0, 0, 0x434c3037)
    return code + data + trailer

def create_simple_add():
    """
    Create a simple test: let x = 3 in x + 5
    
    Equivalent to:
    CONSTBYTE 3
    LET          ; x = 3
    ACC0         ; load x
    PUSH
    CONSTBYTE 5  ; push 5
    ADDINT       ; x + 5
    ENDLET1      ; clean up environment
    STOP
    """
    code = bytearray()
    
    # CONSTBYTE 3
    code.append(CONSTBYTE)
    code.append(3)
    
    # LET
    code.append(LET)
    
    # ACC0 (load x)
    code.append(ACC0)
    
    # PUSH
    code.append(PUSH)
    
    # CONSTBYTE 5
    code.append(CONSTBYTE)
    code.append(5)
    
    # ADDINT
    code.append(ADDINT)
    
    # ENDLET1
    code.append(ENDLET1)
    
    # STOP
    code.append(STOP)
    
    return add_trailer(bytes(code))

def create_let_test():
    """
    Create: let x = 1 in let y = 2 in x + y
    """
    code = bytearray()
    
    # let x = 1
    code.append(CONSTBYTE)
    code.append(1)
    code.append(LET)
    
    # let y = 2
    code.append(CONSTBYTE)
    code.append(2)
    code.append(LET)
    
    # x + y
    code.append(ACC1)  # x is at index 1 (y is at 0)
    code.append(PUSH)
    code.append(ACC0)  # y is at index 0
    code.append(ADDINT)
    
    # cleanup
    code.append(ENDLET)  # endlet 2
    code.append(2)
    
    # STOP
    code.append(STOP)
    
    return add_trailer(bytes(code))

def create_recursive_sum(n):
    """
    Create a recursive sum from n down to 0.
    
    let rec sum n = 
        if n = 0 then 0
        else n + sum (n - 1)
    in sum <n>
    """
    code = bytearray()
    
    # Create closure for sum
    code.append(CUR)
    sum_offset = len(code)
    code.extend(short(0))  # placeholder
    
    # Store in global[0]
    code.append(SETGLOBAL)
    code.extend(ushort(0))
    
    # Call sum with argument n
    code.append(PUSHMARK)
    code.append(CONSTSHORT)
    code.extend(short(n))
    
    code.append(GETGLOBAL)
    code.extend(ushort(0))
    
    code.append(APPLY)
    
    code.append(STOP)
    
    # Sum function starts here
    sum_pos = len(code)
    
    # GRAB (handle partial application)
    code.append(GRAB)
    
    # if n = 0
    code.append(ACC0)  # get n
    code.append(PUSH)
    code.append(CONSTBYTE)
    code.append(0)
    code.append(EQ)
    
    # Branch if not zero
    code.append(BRANCHIFNOT)
    else_offset = len(code)
    code.extend(short(0))  # placeholder
    
    # Then: return 0
    code.append(CONSTBYTE)
    code.append(0)
    code.append(RETURN)
    
    # Else: n + sum(n-1)
    else_pos = len(code)
    
    # n
    code.append(ACC0)
    code.append(PUSH)
    
    # sum(n-1)
    code.append(PUSHMARK)
    code.append(ACC1)  # n (now at index 1 after push)
    code.append(PUSH)
    code.append(CONSTBYTE)
    code.append(1)
    code.append(SUBINT)  # n - 1
    
    code.append(PUSHMARK)
    code.append(GETGLOBAL)
    code.extend(ushort(0))
    code.append(APPLY)
    
    # n + result
    code.append(ADDINT)
    code.append(RETURN)
    
    # Patch offsets
    sum_rel = sum_pos - (sum_offset + 2)
    code[sum_offset:sum_offset+2] = short(sum_rel)
    
    else_rel = else_pos - (else_offset + 2)
    code[else_offset:else_offset+2] = short(else_rel)
    
    return add_trailer(bytes(code))

if __name__ == "__main__":
    import sys
    
    cmd = sys.argv[1] if len(sys.argv) > 1 else "simple"
    
    if cmd == "simple":
        bytecode = create_simple_add()
        with open("/tmp/simple.byt", "wb") as f:
            f.write(bytecode)
        print("Created /tmp/simple.byt (3 + 5 = 8)")
        
    elif cmd == "let":
        bytecode = create_let_test()
        with open("/tmp/let.byt", "wb") as f:
            f.write(bytecode)
        print("Created /tmp/let.byt (1 + 2 = 3)")
        
    elif cmd.startswith("sum"):
        n = int(cmd[3:]) if len(cmd) > 3 else 10
        bytecode = create_recursive_sum(n)
        with open("/tmp/sum.byt", "wb") as f:
            f.write(bytecode)
        print(f"Created /tmp/sum.byt (sum 0..{n} = {n*(n+1)//2})")
        
    else:
        print("Usage: python3 create-deep-recursion-byt.py [simple|let|sum[N]]")
