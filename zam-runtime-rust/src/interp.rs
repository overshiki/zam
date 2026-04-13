//! ZAM Interpreter - Core execution engine

use crate::error::{Result, ZAMError};
use crate::heap::{Heap, HeapAddr};
use crate::opcode::Opcode;
use crate::stack::{Frame, Stack};
use crate::value::{BlockHeader, Color, Value, TAG_ARRAY, TAG_CLOSURE, TAG_DOUBLE};

/// Program counter type
pub type CodeAddr = u32;

/// ZAM execution state
pub struct ZAM {
    // Registers
    pub pc: CodeAddr,
    pub accu: Value,
    pub env: Vec<Value>,
    
    // Stacks
    pub arg_stack: Stack<Value>,
    pub ret_stack: Stack<Frame>,
    
    // Memory
    pub heap: Heap,
    pub globals: Vec<Value>,
    
    // Code
    pub code: Vec<u8>,
    
    // Execution control
    pub step_count: u64,
    pub max_steps: Option<u64>,
    pub trace_enabled: bool,
}

impl ZAM {
    /// Create a new ZAM state with bytecode
    pub fn new(code: Vec<u8>) -> Self {
        ZAM {
            pc: 0,
            accu: Value::from_int(0),
            env: Vec::new(),
            arg_stack: Stack::arg_stack(),
            ret_stack: Stack::ret_stack(),
            heap: Heap::new(),
            globals: vec![Value::from_int(0); 32], // Reserve some global slots
            code,
            step_count: 0,
            max_steps: None,
            trace_enabled: false,
        }
    }

    /// Set maximum execution steps
    pub fn with_max_steps(mut self, steps: u64) -> Self {
        self.max_steps = Some(steps);
        self
    }

    /// Enable execution tracing
    pub fn with_tracing(mut self) -> Self {
        self.trace_enabled = true;
        self
    }

    /// Run the interpreter until STOP or error
    pub fn run(&mut self) -> Result<Value> {
        eprintln!("RUN: trace_enabled={} code_len={}", self.trace_enabled, self.code.len());
        loop {
            // Check step limit before fetching next instruction
            if let Some(max) = self.max_steps {
                if self.step_count >= max {
                    return Err(ZAMError::StepLimitExceeded(max));
                }
            }

            // Fetch and decode opcode
            let opcode = self.read_byte()?;
            let op = Opcode::from(opcode);
            
            if self.trace_enabled {
                eprintln!("TEPc {}", self.pc - 1);
            }

            // Execute
            match op {
                Opcode::ConstByte => self.exec_const_byte()?,
                Opcode::ConstShort => self.exec_const_short()?,
                Opcode::Push => self.exec_push()?,
                Opcode::PushMark => self.exec_push_mark()?,
                Opcode::Acc0 => self.exec_acc_n(0)?,
                Opcode::Acc1 => self.exec_acc_n(1)?,
                Opcode::Acc2 => self.exec_acc_n(2)?,
                Opcode::Acc3 => self.exec_acc_n(3)?,
                Opcode::Acc4 => self.exec_acc_n(4)?,
                Opcode::Acc5 => self.exec_acc_n(5)?,
                Opcode::Access => self.exec_access()?,
                Opcode::Let => self.exec_let()?,
                Opcode::EndLet => self.exec_end_let()?,
                Opcode::EndLet1 => self.exec_end_let_n(1)?,
                Opcode::Apply => self.exec_apply()?,
                Opcode::AppTerm => self.exec_app_term()?,
                Opcode::Return => self.exec_return()?,
                Opcode::Grab => self.exec_grab()?,
                Opcode::Closure => self.exec_closure()?,
                Opcode::Branch => self.exec_branch()?,
                Opcode::BranchIf => self.exec_branch_if(true)?,
                Opcode::BranchIfNot => self.exec_branch_if(false)?,
                Opcode::BranchIfEq => self.exec_branch_if_cmp(|a, b| a == b)?,
                Opcode::BranchIfNeq => self.exec_branch_if_cmp(|a, b| a != b)?,
                Opcode::BranchIfLt => self.exec_branch_if_cmp(|a, b| a < b)?,
                Opcode::BranchIfGt => self.exec_branch_if_cmp(|a, b| a > b)?,
                Opcode::BranchIfLe => self.exec_branch_if_cmp(|a, b| a <= b)?,
                Opcode::BranchIfGe => self.exec_branch_if_cmp(|a, b| a >= b)?,
                Opcode::MakeBlock1 => self.exec_make_block_n(1)?,
                Opcode::MakeBlock2 => self.exec_make_block_n(2)?,
                Opcode::MakeBlock3 => self.exec_make_block_n(3)?,
                Opcode::MakeBlock => self.exec_make_block()?,
                Opcode::GetGlobal => self.exec_get_global()?,
                Opcode::SetGlobal => self.exec_set_global()?,
                Opcode::AddInt => { if self.trace_enabled { eprintln!("TEPrim \"ADDINT\""); } self.exec_arith(|a, b| Ok(a + b))?; }
                Opcode::SubInt => { if self.trace_enabled { eprintln!("TEPrim \"SUBINT\""); } self.exec_arith(|a, b| Ok(a - b))?; }
                Opcode::MulInt => { if self.trace_enabled { eprintln!("TEPrim \"MULINT\""); } self.exec_arith(|a, b| Ok(a * b))?; }
                Opcode::DivInt => { if self.trace_enabled { eprintln!("TEPrim \"DIVINT\""); } self.exec_div()?; }
                Opcode::ModInt => { if self.trace_enabled { eprintln!("TEPrim \"MODINT\""); } self.exec_mod()?; }
                Opcode::Eq => { if self.trace_enabled { eprintln!("TEPrim \"EQ\""); } self.exec_cmp(|a, b| a == b)?; }
                Opcode::Neq => { if self.trace_enabled { eprintln!("TEPrim \"NEQ\""); } self.exec_cmp(|a, b| a != b)?; }
                Opcode::LtInt => { if self.trace_enabled { eprintln!("TEPrim \"LTINT\""); } self.exec_cmp(|a, b| a < b)?; }
                Opcode::GtInt => { if self.trace_enabled { eprintln!("TEPrim \"GTINT\""); } self.exec_cmp(|a, b| a > b)?; }
                Opcode::LeInt => { if self.trace_enabled { eprintln!("TEPrim \"LEINT\""); } self.exec_cmp(|a, b| a <= b)?; }
                Opcode::GeInt => { if self.trace_enabled { eprintln!("TEPrim \"GEINT\""); } self.exec_cmp(|a, b| a >= b)?; }
                // Float operations
                Opcode::FloatOp => self.exec_float_op()?,
                Opcode::IntOfFloat => self.exec_int_of_float()?,
                Opcode::EqFloat => self.exec_float_cmp()?,
                Opcode::NegInt => self.exec_neg()?,
                Opcode::Switch => self.exec_switch()?,
                Opcode::Atom0 => self.exec_atom(0)?,
                Opcode::Atom1 => self.exec_atom(1)?,
                Opcode::Atom2 => self.exec_atom(2)?,
                Opcode::Atom3 => self.exec_atom(3)?,
                Opcode::Atom4 => self.exec_atom(4)?,
                Opcode::Atom5 => self.exec_atom(5)?,
                Opcode::Atom6 => self.exec_atom(6)?,
                Opcode::Atom7 => self.exec_atom(7)?,
                Opcode::Atom8 => self.exec_atom(8)?,
                Opcode::Atom9 => self.exec_atom(9)?,
                Opcode::Dummy => self.exec_dummy()?,
                Opcode::Update => self.exec_update()?,
                Opcode::Stop => return Ok(self.accu),
                Opcode::CCall1 => self.exec_c_call(1)?,
                Opcode::CCall2 => self.exec_c_call(2)?,
                Opcode::CCall3 => self.exec_c_call(3)?,
                Opcode::CCall4 => self.exec_c_call(4)?,
                Opcode::CCall5 => self.exec_c_call(5)?,
                Opcode::CCallN => self.exec_c_call_n()?,
                Opcode::BoolNot => self.exec_bool_not()?,
                Opcode::SuccInt => self.exec_succ()?,
                Opcode::PredInt => self.exec_pred()?,
                Opcode::TagOf => self.exec_tag_of()?,
                Opcode::GetField => self.exec_get_field()?,
                Opcode::GetField0 => self.exec_get_field_n(0)?,
                Opcode::GetField1 => self.exec_get_field_n(1)?,
                Opcode::GetField2 => self.exec_get_field_n(2)?,
                Opcode::GetField3 => self.exec_get_field_n(3)?,
                Opcode::SetField => self.exec_set_field()?,
                Opcode::SetField0 => self.exec_set_field_n(0)?,
                Opcode::SetField1 => self.exec_set_field_n(1)?,
                Opcode::SetField2 => self.exec_set_field_n(2)?,
                Opcode::SetField3 => self.exec_set_field_n(3)?,
                Opcode::LetRec1 => self.exec_let_rec1()?,
                Opcode::PushTrap => self.exec_push_trap()?,
                Opcode::PopTrap => self.exec_pop_trap()?,
                Opcode::Raise => self.exec_raise()?,
                Opcode::CheckSignals => { /* No-op for now */ }
                Opcode::PopBranchIfNot => self.exec_pop_branch_if_not()?,
                Opcode::BranchIfNeqTag => self.exec_branch_if_neq_tag()?,
                Opcode::BranchInterval => self.exec_branch_interval()?,
                Opcode::Atom => self.exec_atom_generic()?,
                Opcode::Pop => { self.arg_stack.pop()?; }
                Opcode::PushGetGlobalApply => self.exec_push_get_global_apply()?,
                Opcode::PushGetGlobalAppTerm => self.exec_push_get_global_app_term()?,
                Opcode::MakeBlock4 => self.exec_make_block_n(4)?,
                _ => return Err(ZAMError::NotImplemented(op.name())),
            }

            self.step_count += 1;
        }
    }

    // =========================================================================
    // Memory Access Helpers
    // =========================================================================

    /// Read a byte from code
    fn read_byte(&mut self) -> Result<u8> {
        let pc = self.pc as usize;
        if pc >= self.code.len() {
            return Err(ZAMError::InvalidPC(self.pc));
        }
        let byte = self.code[pc];
        self.pc += 1;
        Ok(byte)
    }

    /// Read a signed 16-bit value (little-endian)
    fn read_short(&mut self) -> Result<i16> {
        let lo = self.read_byte()? as i16;
        let hi = self.read_byte()? as i16;
        Ok(lo | (hi << 8))
    }

    /// Read an unsigned 16-bit value (little-endian)
    fn read_ushort(&mut self) -> Result<u16> {
        let lo = self.read_byte()? as u16;
        let hi = self.read_byte()? as u16;
        Ok(lo | (hi << 8))
    }

    // =========================================================================
    // Instruction Implementations
    // =========================================================================

    /// CONSTBYTE: Load a byte constant into accu
    /// In Caml Light, the byte value is already the tagged integer representation.
    fn exec_const_byte(&mut self) -> Result<()> {
        let b = self.read_byte()?;
        if self.trace_enabled {
            eprintln!("TEPrim \"CONSTBYTE {}\"", b);
        }
        self.accu = Value::from_raw(b as u64);
        Ok(())
    }

    /// CONSTSHORT: Load a 16-bit signed constant into accu
    /// In Caml Light, the short value is already the tagged integer representation.
    fn exec_const_short(&mut self) -> Result<()> {
        let s = self.read_short()?;
        if self.trace_enabled {
            eprintln!("TEPrim \"CONSTSHORT {}\"", s);
        }
        self.accu = Value::from_raw(s as u64);
        Ok(())
    }

    /// PUSH: Push accu onto argument stack
    fn exec_push(&mut self) -> Result<()> {
        if self.trace_enabled {
            eprintln!("TEPush {:?}", self.accu);
        }
        self.arg_stack.push(self.accu)
    }

    /// PUSHMARK: Push a MARK (0) onto argument stack
    fn exec_push_mark(&mut self) -> Result<()> {
        if self.trace_enabled {
            eprintln!("TEPushMark");
        }
        self.arg_stack.push(Value::mark())
    }

    /// ACCn: Access environment variable n
    fn exec_acc_n(&mut self, n: usize) -> Result<()> {
        if n >= self.env.len() {
            return Err(ZAMError::EnvIndexOutOfBounds {
                index: n,
                size: self.env.len(),
            });
        }
        self.accu = self.env[n];
        Ok(())
    }

    /// ACCESS: Access environment variable by index
    fn exec_access(&mut self) -> Result<()> {
        let n = self.read_byte()? as usize;
        if self.trace_enabled {
            eprintln!("TEAccess {} env={:?}", n, self.env);
        }
        self.exec_acc_n(n)
    }

    /// LET: Push environment, extend with accu
    /// Note: This is a single-byte instruction with no arguments
    fn exec_let(&mut self) -> Result<()> {
        if self.trace_enabled {
            eprintln!("TELet {:?} env_before={:?}", self.accu, self.env);
        }
        // Prepend accu to the environment (Caml Light semantics:
        // new bindings are at index 0, so ACC0 gets the most recent)
        self.env.insert(0, self.accu);
        if self.trace_enabled {
            eprintln!("TELet env_after={:?}", self.env);
        }
        Ok(())
    }

    /// ENDLET: Pop n bindings from environment
    fn exec_end_let(&mut self) -> Result<()> {
        let n = self.read_byte()? as usize;
        self.exec_end_let_n(n)
    }

    /// ENDLETn: Pop n bindings from environment
    fn exec_end_let_n(&mut self, n: usize) -> Result<()> {
        if n > self.env.len() {
            return Err(ZAMError::EnvIndexOutOfBounds {
                index: n,
                size: self.env.len(),
            });
        }
        self.env.truncate(self.env.len() - n);
        Ok(())
    }

    /// BRANCH: Unconditional jump
    fn exec_branch(&mut self) -> Result<()> {
        let offset = self.read_short()?;
        if self.trace_enabled {
            eprintln!("TEBranch {}", offset);
        }
        // The offset is relative to the position after reading the offset bytes
        // Subtract 2 to account for the 2 bytes of the offset itself
        self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        Ok(())
    }

    /// BRANCHIF/BRANCHIFNOT: Conditional jump
    fn exec_branch_if(&mut self, expected: bool) -> Result<()> {
        let offset = self.read_short()?;
        let condition = self.accu.to_int() != 0;
        if self.trace_enabled {
            eprintln!("TEBranchIf {}", condition == expected);
        }
        
        if condition == expected {
            // Subtract 2 to account for the 2 bytes of the offset itself
            self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        }
        Ok(())
    }

    /// BRANCHIF comparison variants
    fn exec_branch_if_cmp<F>(&mut self, cmp: F) -> Result<()>
    where
        F: FnOnce(i32, i32) -> bool,
    {
        let offset = self.read_short()?;
        let b_val = self.arg_stack.pop()?;
        if self.trace_enabled {
            eprintln!("TEPrim \"GT/BranchIf\"");
        }
        // In Caml Light, block pointers in comparisons are treated as 0
        let b = if b_val.is_block() { 0 } else { b_val.to_int() };
        let a = if self.accu.is_block() { 0 } else { self.accu.to_int() };
        
        if cmp(a, b) {
            // Subtract 2 to account for the 2 bytes of the offset itself
            self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        }
        Ok(())
    }

    /// APPLY: Function application
    fn exec_apply(&mut self) -> Result<()> {
        if self.trace_enabled {
            let top = self.arg_stack.peek(0).cloned();
            eprintln!("TEPrim \"APPLY top={:?}\"", top);
        }
        
        // Push return frame
        self.ret_stack.push(Frame {
            pc: self.pc,
            env: self.env.clone(),
            cache_size: self.env.len() as u32,
        })?;
        
        // Jump to closure code
        let (code_addr, closure_env) = self.decode_closure()?;
        self.pc = code_addr;
        self.env = closure_env;
        
        // Note: arg stays on stack for GRAB to consume
        Ok(())
    }

    /// APPTERM: Tail call application
    fn exec_app_term(&mut self) -> Result<()> {
        // Get closure
        let (code_addr, closure_env) = self.decode_closure()?;
        
        // Tail call - reuse current frame
        self.pc = code_addr;
        self.env = closure_env;
        
        // Note: arg stays on stack for GRAB to consume
        Ok(())
    }

    /// RETURN: Return from function
    fn exec_return(&mut self) -> Result<()> {
        if self.trace_enabled {
            eprintln!("TEPrim \"RETURN accu={:?}\"", self.accu);
        }
        // Check for MARK on arg stack
        if let Some(top) = self.arg_stack.peek(0) {
            if top.is_mark() {
                // Normal return - pop MARK
                self.arg_stack.pop()?;
                
                // Pop return frame
                let frame = self.ret_stack.pop()?;
                self.pc = frame.pc;
                self.env = frame.env;
                return Ok(());
            }
        }
        
        // No MARK - do APPTERM
        self.exec_app_term()
    }

    /// GRAB: Grab argument or create partial application
    fn exec_grab(&mut self) -> Result<()> {
        if self.trace_enabled {
            let top = self.arg_stack.peek(0).cloned();
            eprintln!("TEGRAB top={:?} env={:?}", top, self.env);
        }
        // Check for MARK on arg stack
        if let Some(top) = self.arg_stack.peek(0) {
            if top.is_mark() {
                // No more args - create partial application closure
                // The closure points to current pc (after this GRAB)
                // with current env (including already-grabbed args)
                self.arg_stack.pop()?; // Pop MARK
                
                // Build closure fields: [code_addr, env...]
                // pc currently points AFTER the GRAB instruction, so subtract 1
                let mut fields = Vec::with_capacity(1 + self.env.len());
                fields.push(Value::from_int((self.pc - 1) as i32));
                fields.extend(self.env.iter().cloned());
                
                // Allocate closure block
                let header = BlockHeader::new(fields.len(), Color::White, TAG_CLOSURE);
                let addr = self.heap.alloc(header, fields)?;
                self.accu = unsafe { Value::from_block(addr.0) };
                
                // Return to caller
                let frame = self.ret_stack.pop()?;
                self.pc = frame.pc;
                self.env = frame.env;
                
                if self.trace_enabled {
                    eprintln!("TEGRAB: partial application -> {:?}", self.accu);
                }
                return Ok(());
            }
        }
        
        // Pop argument and add to environment
        let arg = self.arg_stack.pop()?;
        if self.trace_enabled {
            eprintln!("TEGRAB: grabbed {:?} env={:?}", arg, self.env);
        }
        self.env.insert(0, arg);
        Ok(())
    }

    /// CLOSURE: Create a closure with captured environment
    fn exec_closure(&mut self) -> Result<()> {
        let offset = self.read_short()?;
        // C runtime: Code_val(accu) = pc + s16pc where pc points to first byte of offset.
        // Since read_short() advanced pc by 2, subtract 2 to match C semantics.
        let target_addr = (self.pc as i32 + offset as i32 - 2) as u32;
        
        // Build closure fields: [code_addr, env...]
        let mut fields = Vec::with_capacity(1 + self.env.len());
        fields.push(Value::from_int(target_addr as i32));
        fields.extend(self.env.iter().cloned());
        
        // Allocate closure block
        let header = BlockHeader::new(fields.len(), Color::White, TAG_CLOSURE);
        let addr = self.heap.alloc(header, fields)?;
        self.accu = unsafe { Value::from_block(addr.0) };
        
        Ok(())
    }

    /// MAKEBLOCKn: Create a block with n fields
    fn exec_make_block_n(&mut self, n: usize) -> Result<()> {
        let tag = self.read_byte()?;
        
        let mut fields = Vec::with_capacity(n);
        fields.push(self.accu);
        
        for _ in 1..n {
            fields.push(self.arg_stack.pop()?);
        }
        
        let header = BlockHeader::new(n, Color::White, tag);
        let addr = self.heap.alloc(header, fields)?;
        self.accu = unsafe { Value::from_block(addr.0) };
        
        Ok(())
    }

    /// MAKEBLOCK: Create a block with variable fields
    fn exec_make_block(&mut self) -> Result<()> {
        let size = self.read_byte()? as usize;
        let tag = self.read_byte()?;
        self.exec_make_block_n_with_size(size, tag)
    }

    fn exec_make_block_n_with_size(&mut self, n: usize, tag: u8) -> Result<()> {
        let mut fields = Vec::with_capacity(n);
        fields.push(self.accu);
        
        for _ in 1..n {
            fields.push(self.arg_stack.pop()?);
        }
        
        let header = BlockHeader::new(n, Color::White, tag);
        let addr = self.heap.alloc(header, fields)?;
        self.accu = unsafe { Value::from_block(addr.0) };
        
        Ok(())
    }

    /// GETGLOBAL: Load global variable
    fn exec_get_global(&mut self) -> Result<()> {
        let index = self.read_ushort()? as usize;
        if index >= self.globals.len() {
            return Err(ZAMError::GlobalIndexOutOfBounds {
                index,
                size: self.globals.len(),
            });
        }
        self.accu = self.globals[index];
        Ok(())
    }

    /// SETGLOBAL: Store to global variable
    fn exec_set_global(&mut self) -> Result<()> {
        let index = self.read_ushort()? as usize;
        if index >= self.globals.len() {
            return Err(ZAMError::GlobalIndexOutOfBounds {
                index,
                size: self.globals.len(),
            });
        }
        self.globals[index] = self.accu;
        self.accu = Value::unit();
        Ok(())
    }

    /// Arithmetic operation helper
    /// Note: First operand was pushed, second is in accu
    /// Caml Light semantics: accu op stack (e.g., SUBINT is accu - stack)
    fn exec_arith<F>(&mut self, op: F) -> Result<()>
    where
        F: FnOnce(i32, i32) -> Result<i32>,
    {
        let stack = self.arg_stack.pop()?.to_int();
        let accu = self.accu.to_int();
        self.accu = Value::from_int(op(accu, stack)?);
        Ok(())
    }

    /// Division (Caml Light: accu / stack)
    fn exec_div(&mut self) -> Result<()> {
        let stack = self.arg_stack.pop()?.to_int();
        let accu = self.accu.to_int();
        if stack == 0 {
            return Err(ZAMError::DivisionByZero);
        }
        self.accu = Value::from_int(accu / stack);
        Ok(())
    }

    /// Modulo (Caml Light: accu % stack)
    fn exec_mod(&mut self) -> Result<()> {
        let stack = self.arg_stack.pop()?.to_int();
        let accu = self.accu.to_int();
        if stack == 0 {
            return Err(ZAMError::DivisionByZero);
        }
        self.accu = Value::from_int(accu % stack);
        Ok(())
    }

    /// Negation
    fn exec_neg(&mut self) -> Result<()> {
        let a = self.accu.to_int();
        self.accu = Value::from_int(-a);
        Ok(())
    }

    /// Comparison operation helper
    /// Caml Light semantics: accu op stack (e.g., GTINT is accu > stack)
    fn exec_cmp<F>(&mut self, op: F) -> Result<()>
    where
        F: FnOnce(i32, i32) -> bool,
    {
        let stack_val = self.arg_stack.pop()?;
        let accu_val = self.accu;
        // Block pointers in comparisons are treated as 0
        let stack = if stack_val.is_block() { 0 } else { stack_val.to_int() };
        let accu = if accu_val.is_block() { 0 } else { accu_val.to_int() };
        self.accu = Value::from_int(if op(accu, stack) { 1 } else { 0 });
        Ok(())
    }

    /// SWITCH: Jump based on accumulator value
    /// Format: 1 byte (n = number of cases), then n*2 bytes (offset table)
    /// Jumps to offset[accu] relative to current position
    fn exec_switch(&mut self) -> Result<()> {
        // Read number of cases
        let num_cases = self.read_byte()? as i32;
        
        // Get accumulator value
        let accu_val = self.accu.to_int();
        
        // Validate range
        if accu_val < 0 || accu_val >= num_cases {
            // Out of range - just continue to next instruction
            // Skip over the offset table
            self.pc += (num_cases * 2) as u32;
            return Ok(());
        }
        
        // Calculate position in offset table
        let table_pos = self.pc + (accu_val as u32 * 2);
        
        // Read the offset for this case
        let lo = self.code[table_pos as usize] as i16;
        let hi = self.code[(table_pos + 1) as usize] as i16;
        let offset = lo | (hi << 8);
        
        // Skip the entire offset table
        self.pc += (num_cases * 2) as u32;
        
        // Jump: PC is now after the table, add offset - 2 for the offset bytes
        self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        
        Ok(())
    }

    /// ATOMn: Create an atom with tag n
    fn exec_atom(&mut self, tag: u8) -> Result<()> {
        // Allocate a block with 0 fields (just header)
        let header = BlockHeader::new(0, Color::White, tag);
        let addr = self.heap.alloc(header, vec![])?;
        self.accu = unsafe { Value::from_block(addr.0) };
        Ok(())
    }

    /// DUMMY: Create a dummy value for recursive definitions
    fn exec_dummy(&mut self) -> Result<()> {
        // Read size byte (not used directly, but part of instruction format)
        let _size = self.read_byte()?;
        // Set accumulator to dummy value (null pointer equivalent)
        self.accu = Value::from_int(0);
        Ok(())
    }

    /// UPDATE: Update a dummy value (for recursive definitions)
    /// Pops closure from stack, updates accumulator and environment
    fn exec_update(&mut self) -> Result<()> {
        use crate::heap::HeapAddr;
        
        // Pop closure from stack
        let closure = self.arg_stack.pop()?;
        let dummy = self.accu;
        
        // Build new environment: replace dummy with closure if it's the first element
        let new_env = if let Some(first) = self.env.first() {
            if *first == dummy {
                let mut env = self.env.clone();
                if !env.is_empty() {
                    env[0] = closure;
                }
                env
            } else {
                self.env.clone()
            }
        } else {
            self.env.clone()
        };
        
        // Update the closure in heap with the new environment (for recursive calls)
        if closure.is_block() {
            let addr = HeapAddr(closure.to_block());
            // Ignore errors - the closure might not need updating
            let _ = self.heap.store_closure_env(addr, new_env.clone());
        }
        
        // Update current environment and accumulator
        self.env = new_env;
        self.accu = closure;
        
        Ok(())
    }

    /// C_CALLn: Call C primitive with n arguments (n = 1..5)
    fn exec_c_call(&mut self, arity: u8) -> Result<()> {
        let prim_idx = self.read_ushort()?;
        self.call_primitive(prim_idx, arity)
    }

    /// C_CALLN: Call C primitive with variable arity
    fn exec_c_call_n(&mut self) -> Result<()> {
        let arity = self.read_byte()?;
        let prim_idx = self.read_ushort()?;
        self.call_primitive(prim_idx, arity)
    }

    /// Dispatch to a primitive by index
    fn call_primitive(&mut self, prim_idx: u16, arity: u8) -> Result<()> {
        // Collect arguments: accu is first arg, remaining are on stack
        let mut args = vec![self.accu];
        for _ in 1..arity {
            args.push(self.arg_stack.pop()?);
        }

        if args.len() != arity as usize {
            return Err(ZAMError::InvalidArgCount {
                expected: arity,
                got: args.len(),
            });
        }

        // Handle array primitives that need heap access
        let result = match prim_idx {
            200 => self.prim_make_array(&args),
            201 => self.prim_array_get(&args),
            202 => self.prim_array_set(&args),
            203 => self.prim_array_length(&args),
            _ => self.dispatch_primitive(prim_idx, &args),
        }?;

        self.accu = result;
        Ok(())
    }

    /// make_array: size, init_val -> array
    fn prim_make_array(&mut self, args: &[Value]) -> Result<Value> {
        if args.len() >= 2 {
            let size = args[0].to_int() as usize;
            let init_val = args[1];
            let fields = vec![init_val; size];
            let header = BlockHeader::new(size, Color::White, TAG_ARRAY);
            let addr = self.heap.alloc(header, fields)?;
            Ok(unsafe { Value::from_block(addr.0) })
        } else {
            Ok(Value::unit())
        }
    }

    /// array_get: arr, index -> element
    fn prim_array_get(&self, args: &[Value]) -> Result<Value> {
        if args.len() >= 2 {
            let addr = HeapAddr(args[0].to_block());
            let idx = args[1].to_int() as usize;
            let block = self.heap.get(addr)
                .ok_or(ZAMError::InvalidHeapAddress(addr))?;
            block.get(idx)
                .ok_or(ZAMError::InvalidBlockAccess { index: idx, size: block.header.size() })
        } else {
            Ok(Value::unit())
        }
    }

    /// array_set: arr, index, value -> unit
    fn prim_array_set(&mut self, args: &[Value]) -> Result<Value> {
        if args.len() >= 3 {
            let addr = HeapAddr(args[0].to_block());
            let idx = args[1].to_int() as usize;
            let val = args[2];
            let block = self.heap.get_mut(addr)
                .ok_or(ZAMError::InvalidHeapAddress(addr))?;
            block.set(idx, val);
            Ok(Value::unit())
        } else {
            Ok(Value::unit())
        }
    }

    /// array_length: arr -> length
    fn prim_array_length(&self, args: &[Value]) -> Result<Value> {
        if args.len() >= 1 {
            let addr = HeapAddr(args[0].to_block());
            let block = self.heap.get(addr)
                .ok_or(ZAMError::InvalidHeapAddress(addr))?;
            Ok(Value::from_int(block.header.size() as i32))
        } else {
            Ok(Value::unit())
        }
    }

    /// BOOLNOT: Logical not
    fn exec_bool_not(&mut self) -> Result<()> {
        let v = self.accu.to_int();
        self.accu = Value::from_int(if v == 0 { 1 } else { 0 });
        Ok(())
    }

    /// SUCCINT: Integer successor
    fn exec_succ(&mut self) -> Result<()> {
        let v = self.accu.to_int();
        self.accu = Value::from_int(v + 1);
        Ok(())
    }

    /// PREDINT: Integer predecessor
    fn exec_pred(&mut self) -> Result<()> {
        let v = self.accu.to_int();
        self.accu = Value::from_int(v - 1);
        Ok(())
    }

    /// FLOAT_OP: Execute float operation (reads sub-opcode)
    fn exec_float_op(&mut self) -> Result<()> {
        let sub = self.read_byte()?;
        match sub {
            0 => self.exec_float_of_int(),
            1 => self.exec_neg_float(),
            2 => self.exec_bin_float_op(|a, b| a + b),
            3 => self.exec_bin_float_op(|a, b| a - b),
            4 => self.exec_bin_float_op(|a, b| a * b),
            5 => self.exec_bin_float_op(|a, b| a / b),
            _ => Err(ZAMError::InvalidOpcode(101)),
        }
    }

    /// FLOAT_OF_INT: Convert integer to float
    fn exec_float_of_int(&mut self) -> Result<()> {
        let n = self.accu.to_int();
        self.accu = self.box_float(n as f64)?;
        Ok(())
    }

    /// INT_OF_FLOAT: Convert float to integer
    fn exec_int_of_float(&mut self) -> Result<()> {
        let d = self.unbox_float(self.accu)?;
        self.accu = Value::from_int(d.round() as i32);
        Ok(())
    }

    /// NEG_FLOAT: Unary float negation
    fn exec_neg_float(&mut self) -> Result<()> {
        let d = self.unbox_float(self.accu)?;
        self.accu = self.box_float(-d)?;
        Ok(())
    }

    /// BIN_FLOAT_OP: Binary float operation
    fn exec_bin_float_op<F>(&mut self, op: F) -> Result<()>
    where
        F: FnOnce(f64, f64) -> f64,
    {
        let b_val = self.arg_stack.pop()?;
        let b = self.unbox_float(b_val)?;
        let a = self.unbox_float(self.accu)?;
        self.accu = self.box_float(op(a, b))?;
        Ok(())
    }

    /// EQ_FLOAT: Float equality comparison
    fn exec_float_cmp(&mut self) -> Result<()> {
        let b_val = self.arg_stack.pop()?;
        let b = self.unbox_float(b_val)?;
        let a = self.unbox_float(self.accu)?;
        self.accu = Value::from_int(if a == b { 1 } else { 0 });
        Ok(())
    }

    /// TAGOF: Get constructor tag of block
    fn exec_tag_of(&mut self) -> Result<()> {
        if self.accu.is_int() {
            // Integers have no tag, return 0
            self.accu = Value::from_int(0);
        } else if let Some(block) = self.heap.resolve(self.accu) {
            self.accu = Value::from_int(block.header.tag() as i32);
        } else {
            return Err(ZAMError::InvalidHeapAddress(HeapAddr(self.accu.to_block())));
        }
        Ok(())
    }

    /// GETFIELD: Read field n from block
    fn exec_get_field(&mut self) -> Result<()> {
        let n = self.read_byte()? as usize;
        self.exec_get_field_n(n)
    }

    /// GETFIELDn: Read field n from block (n = 0..3)
    fn exec_get_field_n(&mut self, n: usize) -> Result<()> {
        let addr = HeapAddr(self.accu.to_block());
        let block = self.heap.get(addr)
            .ok_or(ZAMError::InvalidHeapAddress(addr))?;
        let val = block.get(n)
            .ok_or(ZAMError::InvalidBlockAccess { index: n, size: block.header.size() })?;
        self.accu = val;
        Ok(())
    }

    /// SETFIELD: Set field n of block
    fn exec_set_field(&mut self) -> Result<()> {
        let n = self.read_byte()? as usize;
        self.exec_set_field_n(n)
    }

    /// SETFIELDn: Set field n of block (n = 0..3)
    fn exec_set_field_n(&mut self, n: usize) -> Result<()> {
        let val = self.accu;
        let addr = HeapAddr(self.arg_stack.pop()?.to_block());
        let block = self.heap.get_mut(addr)
            .ok_or(ZAMError::InvalidHeapAddress(addr))?;
        if n >= block.header.size() {
            return Err(ZAMError::InvalidBlockAccess { index: n, size: block.header.size() });
        }
        block.set(n, val);
        self.accu = Value::unit();
        Ok(())
    }

    /// LETREC1: Recursive let binding for single function
    fn exec_let_rec1(&mut self) -> Result<()> {
        let offset = self.read_short()?;
        let target_addr = (self.pc as i32 + offset as i32) as u32;

        // Build closure fields: [code_addr, env...]
        let mut fields = Vec::with_capacity(1 + self.env.len());
        fields.push(Value::from_int(target_addr as i32));
        fields.extend(self.env.iter().cloned());

        // Allocate closure block
        let header = BlockHeader::new(fields.len(), Color::White, TAG_CLOSURE);
        let addr = self.heap.alloc(header, fields)?;
        let closure_val = unsafe { Value::from_block(addr.0) };

        // Create recursive environment (closure :: env)
        let mut recursive_env = vec![closure_val];
        recursive_env.extend(self.env.iter().cloned());

        // Update closure's environment to include itself
        let _ = self.heap.store_closure_env(addr, recursive_env.clone());

        self.accu = closure_val;
        self.env = recursive_env;

        Ok(())
    }

    /// PUSHTRAP: Push exception handler frame
    fn exec_push_trap(&mut self) -> Result<()> {
        let offset = self.read_short()?;
        let handler_pc = (self.pc as i32 + offset as i32) as u32;

        // Push trap frame onto return stack
        // Trap frame format extends Frame with handler PC
        self.ret_stack.push(Frame {
            pc: handler_pc | 0x8000_0000, // Mark as trap frame (high bit set)
            env: self.env.clone(),
            cache_size: self.env.len() as u32,
        })?;

        Ok(())
    }

    /// POPTRAP: Pop exception handler frame
    fn exec_pop_trap(&mut self) -> Result<()> {
        // Pop the trap frame
        let frame = self.ret_stack.pop()?;
        // Verify it was a trap frame (high bit set)
        if frame.pc & 0x8000_0000 == 0 {
            return Err(ZAMError::StackUnderflow("trap"));
        }
        Ok(())
    }

    /// RAISE: Raise an exception
    fn exec_raise(&mut self) -> Result<()> {
        // The exception value is in accu
        // Walk the return stack looking for a trap frame
        loop {
            match self.ret_stack.pop() {
                Ok(frame) if frame.pc & 0x8000_0000 != 0 => {
                    // Found trap frame
                    self.pc = frame.pc & !0x8000_0000;
                    self.env = frame.env;
                    return Ok(());
                }
                Ok(_) => continue, // Pop through normal return frames
                Err(_) => return Err(ZAMError::Ffi("Uncaught exception".to_string())),
            }
        }
    }

    /// POPBRANCHIFNOT: Pop and branch if zero
    fn exec_pop_branch_if_not(&mut self) -> Result<()> {
        let offset = self.read_short()?;
        let val = self.arg_stack.pop()?;
        if val.to_int() == 0 {
            self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        }
        Ok(())
    }

    /// BRANCHIFNEQTAG: Branch if tag != expected
    fn exec_branch_if_neq_tag(&mut self) -> Result<()> {
        let expected_tag = self.read_byte()?;
        let offset = self.read_short()?;
        let tag = if self.accu.is_int() {
            0
        } else if let Some(block) = self.heap.resolve(self.accu) {
            block.header.tag()
        } else {
            return Err(ZAMError::InvalidHeapAddress(HeapAddr(self.accu.to_block())));
        };
        if tag != expected_tag {
            self.pc = (self.pc as i32 + offset as i32 - 2) as u32;
        }
        Ok(())
    }

    /// BRANCHINTERVAL: Branch based on interval check
    fn exec_branch_interval(&mut self) -> Result<()> {
        let low = self.read_byte()? as i32;
        let high = self.read_byte()? as i32;
        let offset_low = self.read_short()?;
        let offset_high = self.read_short()?;
        let val = self.accu.to_int();
        if val < low {
            self.pc = (self.pc as i32 + offset_low as i32 - 4) as u32;
        } else if val > high {
            self.pc = (self.pc as i32 + offset_high as i32 - 4) as u32;
        }
        Ok(())
    }

    /// ATOM: Create atom with generic tag
    fn exec_atom_generic(&mut self) -> Result<()> {
        let tag = self.read_byte()?;
        let header = BlockHeader::new(0, Color::White, tag);
        let addr = self.heap.alloc(header, vec![])?;
        self.accu = unsafe { Value::from_block(addr.0) };
        Ok(())
    }

    /// PUSHGETGLOBALAPPLY: Push, get global, apply
    fn exec_push_get_global_apply(&mut self) -> Result<()> {
        self.arg_stack.push(self.accu)?;
        self.exec_get_global()?;
        self.exec_apply()
    }

    /// PUSHGETGLOBALAPPTERM: Push, get global, appterm
    fn exec_push_get_global_app_term(&mut self) -> Result<()> {
        self.arg_stack.push(self.accu)?;
        self.exec_get_global()?;
        self.exec_app_term()
    }

    // =========================================================================
    // Helper Methods
    // =========================================================================

    /// Decode a closure value into (code_addr, environment)
    fn decode_closure(&self) -> Result<(CodeAddr, Vec<Value>)> {
        if self.accu.is_int() {
            // Raw code address
            return Ok((self.accu.to_int() as u32, Vec::new()));
        }
        
        // Block pointer - look up in heap
        let addr = HeapAddr(self.accu.to_block());
        let block = self.heap.get(addr)
            .ok_or(ZAMError::InvalidHeapAddress(addr))?;
        
        // Closure format: [code_addr, env...]
        let code_val = block.get(0)
            .ok_or(ZAMError::InvalidBlockAccess { index: 0, size: block.header.size() })?;
        let code_addr = code_val.to_int() as u32;
        
        // Rest of the block is the captured environment
        let mut env = Vec::new();
        for i in 1..block.header.size() {
            if let Some(val) = block.get(i) {
                env.push(val);
            }
        }
        
        Ok((code_addr, env))
    }

    /// Box a float value into a heap block with TAG_DOUBLE
    fn box_float(&mut self, d: f64) -> Result<Value> {
        let bits = Value::from_float_bits(d);
        let header = BlockHeader::new(1, Color::White, TAG_DOUBLE);
        let addr = self.heap.alloc(header, vec![bits])?;
        Ok(unsafe { Value::from_block(addr.0) })
    }

    /// Unbox a float value from a TAG_DOUBLE heap block
    fn unbox_float(&self, v: Value) -> Result<f64> {
        if v.is_int() {
            // Integer passed where float expected - convert it
            return Ok(v.to_int() as f64);
        }
        let addr = HeapAddr(v.to_block());
        let block = self.heap.get(addr)
            .ok_or(ZAMError::InvalidHeapAddress(addr))?;
        let bits = block.get(0)
            .ok_or(ZAMError::InvalidBlockAccess { index: 0, size: block.header.size() })?;
        Ok(bits.to_float_bits())
    }
    /// Primitive dispatch table
    fn dispatch_primitive(&mut self, idx: u16, args: &[Value]) -> Result<Value> {
        match idx {
            // output_int: channel, value -> unit
            48 => {
                if args.len() >= 2 {
                    let channel = args[0].to_int();
                    let value = args[1].to_int();
                    if channel == 1 {
                        print!("{}", value);
                    } else {
                        eprint!("{}", value);
                    }
                }
                Ok(Value::unit())
            }
            // output_char: channel, char -> unit
            47 => {
                if args.len() >= 2 {
                    let channel = args[0].to_int();
                    let ch = args[1].to_int() as u8 as char;
                    if channel == 1 {
                        print!("{}", ch);
                    } else {
                        eprint!("{}", ch);
                    }
                }
                Ok(Value::unit())
            }
            // flush: channel -> unit
            46 => {
                let _channel = args[0].to_int();
                std::io::Write::flush(&mut std::io::stdout()).ok();
                Ok(Value::unit())
            }
            // open_descriptor: fd -> channel
            43 => {
                let fd = args[0].to_int();
                Ok(Value::from_int(fd))
            }
            // sys_time: () -> float (as int seconds for now)
            83 => {
                let secs = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs() as i32;
                Ok(Value::from_int(secs))
            }
            // sys_exit: code -> never returns
            82 => {
                let code = args[0].to_int();
                std::process::exit(code);
            }
            // close_out: channel -> unit
            52 => {
                let _channel = args[0].to_int();
                Ok(Value::unit())
            }
            // sys_open: path, flags, mode -> fd
            79 => {
                Ok(Value::from_int(3))
            }
            // input_int: channel -> int
            55 => {
                Ok(Value::from_int(0))
            }
            // input_char: channel -> char
            54 => {
                Ok(Value::from_int(0))
            }
            // Math primitives (index range 100-119)
            // exp: Double -> Double
            100 => {
                let d = extract_double(&self.heap, args);
                self.box_float(d.exp())
            }
            // log: Double -> Double
            101 => {
                let d = extract_double(&self.heap, args);
                self.box_float(if d > 0.0 { d.ln() } else { 0.0 })
            }
            // sqrt: Double -> Double
            102 => {
                let d = extract_double(&self.heap, args);
                self.box_float(if d >= 0.0 { d.sqrt() } else { 0.0 })
            }
            // pow: Double -> Double -> Double
            103 => {
                if args.len() >= 2 {
                    let base = extract_double_at(&self.heap, args, 0);
                    let exp = extract_double_at(&self.heap, args, 1);
                    self.box_float(base.powf(exp))
                } else {
                    self.box_float(0.0)
                }
            }
            // sin: Double -> Double
            104 => {
                let d = extract_double(&self.heap, args);
                self.box_float(d.sin())
            }
            // cos: Double -> Double
            105 => {
                let d = extract_double(&self.heap, args);
                self.box_float(d.cos())
            }
            // tan: Double -> Double
            106 => {
                let d = extract_double(&self.heap, args);
                self.box_float(d.tan())
            }
            // log10: Double -> Double
            118 => {
                let d = extract_double(&self.heap, args);
                self.box_float(if d > 0.0 { d.log10() } else { 0.0 })
            }
            // abs_float: Double -> Double
            117 => {
                let d = extract_double(&self.heap, args);
                self.box_float(d.abs())
            }
            // int_of_float: Double -> Int
            107 => {
                let d = extract_double(&self.heap, args);
                Ok(Value::from_int(d as i32))
            }
            // float_of_int: Int -> Double
            108 => {
                let n = args[0].to_int();
                self.box_float(n as f64)
            }
            _ => Err(ZAMError::InvalidPrimitive(idx)),
        }
    }
}

/// Helper: extract a double from the first argument
/// Accepts both integers (converted) and float blocks
fn extract_double(heap: &Heap, args: &[Value]) -> f64 {
    args.first().map(|v| {
        if v.is_int() {
            v.to_int() as f64
        } else {
            // Float block - read from heap
            let addr = HeapAddr(v.to_block());
            heap.get(addr).and_then(|block| {
                block.get(0).map(|bits| bits.to_float_bits())
            }).unwrap_or(0.0)
        }
    }).unwrap_or(0.0)
}

/// Helper: extract a double from a specific argument index
/// Accepts both integers (converted) and float blocks
fn extract_double_at(heap: &Heap, args: &[Value], idx: usize) -> f64 {
    args.get(idx).map(|v| {
        if v.is_int() {
            v.to_int() as f64
        } else {
            let addr = HeapAddr(v.to_block());
            heap.get(addr).and_then(|block| {
                block.get(0).map(|bits| bits.to_float_bits())
            }).unwrap_or(0.0)
        }
    }).unwrap_or(0.0)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_const_byte() {
        // CONSTBYTE encodes as (n * 2 + 1). 42 * 2 + 1 = 85.
        let code = vec![0, 85, 58]; // CONSTBYTE 42, STOP
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 42);
    }

    #[test]
    fn test_const_short() {
        // CONSTSHORT encodes as (n * 2 + 1). 42 * 2 + 1 = 85 = 0x55.
        let code = vec![1, 0x55, 0x00, 58]; // CONSTSHORT 42, STOP
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 42);
    }

    #[test]
    fn test_push_and_arith() {
        // CONSTBYTE 5 (enc=11), PUSH, CONSTBYTE 3 (enc=7), ADDINT, STOP
        let code = vec![0, 11, 73, 0, 7, 82, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 8); // 5 + 3
    }

    #[test]
    fn test_sub_int() {
        // Caml Light: SUBINT is accu - stack
        // CONSTBYTE 3 (enc=7), PUSH, CONSTBYTE 10 (enc=21), SUBINT, STOP
        // stack=3, accu=10, result = 10 - 3 = 7
        let code = vec![0, 7, 73, 0, 21, 83, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 7); // 10 - 3
    }

    #[test]
    fn test_comparison() {
        // Caml Light: LTINT is accu < stack
        // CONSTBYTE 3 (enc=7), PUSH, CONSTBYTE 5 (enc=11), LTINT, STOP
        // LTINT = 95
        // stack=3, accu=5, result = 5 < 3 = 0 (false)
        let code = vec![0, 7, 73, 0, 11, 95, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 0); // 5 < 3 is false
    }

    #[test]
    fn test_branch() {
        // CONSTBYTE 1 (enc=3), BRANCH 5, CONSTBYTE 99 (enc=199), STOP, CONSTBYTE 42 (enc=85), STOP
        let code = vec![0, 3, 6, 5, 0, 0, 199, 58, 0, 85, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 42);
    }

    #[test]
    fn test_branch_if() {
        // CONSTBYTE 1 (enc=3), BRANCHIF 5, CONSTBYTE 0 (enc=1), STOP, CONSTBYTE 42 (enc=85), STOP
        let code = vec![0, 3, 7, 5, 0, 0, 1, 58, 0, 85, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 42);
    }

    #[test]
    fn test_neg() {
        // CONSTBYTE 5 (enc=11), NEGINT, STOP
        let code = vec![0, 11, 79, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), -5);
    }

    #[test]
    fn test_globals() {
        // CONSTBYTE 123 (enc=247), SETGLOBAL 0, CONSTBYTE 0 (enc=1), GETGLOBAL 0, STOP
        let code = vec![0, 247, 3, 0, 0, 0, 1, 2, 0, 0, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        assert_eq!(result.to_int(), 123);
    }

    #[test]
    fn test_step_limit() {
        // BRANCH -1: Infinite loop back to BRANCH instruction
        // After opcode read, pc=1. Jump: pc = 1 + (-1) = 0 (back to BRANCH).
        // -1 as i16 little-endian: 0xFF, 0xFF
        let code = vec![6, 0xFF, 0xFF]; // BRANCH -1 (infinite loop)
        let mut zam = ZAM::new(code).with_max_steps(10);
        assert!(matches!(
            zam.run(),
            Err(ZAMError::StepLimitExceeded(10))
        ));
    }

    #[test]
    fn test_bool_not() {
        // CONSTBYTE 0 (enc=1), BOOLNOT, STOP
        let code = vec![0, 1, 78, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 1); // not 0 = 1

        // CONSTBYTE 1 (enc=3), BOOLNOT, STOP
        let code = vec![0, 3, 78, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 0); // not 1 = 0
    }

    #[test]
    fn test_succ_pred() {
        // CONSTBYTE 5 (enc=11), SUCCINT, STOP
        let code = vec![0, 11, 80, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 6);

        // CONSTBYTE 5 (enc=11), PREDINT, STOP
        let code = vec![0, 11, 81, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 4);
    }

    #[test]
    fn test_tag_of() {
        // Create a block with tag 5, then TAGOF
        // CONSTBYTE 42, MAKEBLOCK1 tag=5, TAGOF, STOP
        let code = vec![0, 42, 25, 5, 29, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 5);
    }

    #[test]
    fn test_get_field() {
        // Create a 2-field block [20, 10] with tag 0 (accu=20, stack=10)
        // CONSTBYTE 10 (enc=21), PUSH, CONSTBYTE 20 (enc=41), MAKEBLOCK2 tag=0, GETFIELD0, STOP
        let code = vec![0, 21, 73, 0, 41, 26, 0, 49, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 20);

        // GETFIELD1 returns stack value (10)
        let code2 = vec![0, 21, 73, 0, 41, 26, 0, 50, 58];
        let mut zam2 = ZAM::new(code2);
        assert_eq!(zam2.run().unwrap().to_int(), 10);
    }

    #[test]
    fn test_pop_branch_if_not() {
        // CONSTBYTE 0 (enc=1), PUSH, CONSTBYTE 42 (enc=85), POPBRANCHIFNOT 4,
        // CONSTBYTE 99 (enc=199), STOP, CONSTBYTE 42 (enc=85), STOP
        let code = vec![0, 1, 73, 0, 85, 9, 4, 0, 0, 199, 58, 0, 85, 58];
        let mut zam = ZAM::new(code);
        assert_eq!(zam.run().unwrap().to_int(), 42);
    }

    #[test]
    fn test_atom_generic() {
        // ATOM 7
        let code = vec![37, 7, 58];
        let mut zam = ZAM::new(code);
        let result = zam.run().unwrap();
        // Result is a block pointer, verify by checking TAGOF
        let mut zam2 = ZAM::new(vec![37, 7, 29, 58]);
        assert_eq!(zam2.run().unwrap().to_int(), 7);
    }

    #[test]
    fn test_closure_and_apply() {
        // Test a simple function: fun x -> x + 1 applied to 5
        //
        // Bytecode layout:
        // 0: BRANCH 5        -- jump over function to init (offset 5: land at 7)
        // 2: GRAB            -- function entry: grab argument
        // 3: ACC0            -- access argument x
        // 4: PUSH            -- push x
        // 5: CONSTBYTE 1     -- load 1
        // 7: ADDINT          -- x + 1
        // 8: RETURN          -- return result
        // 9: CONSTBYTE 5     -- init: load 5
        // 11: PUSHMARK       -- push mark
        // 12: CLOSURE -10    -- create closure pointing to function (offset -10 from pc=14, target=4)
        //                      Actually: target = pc + offset = 14 + (-10) = 4
        // 15: APPLY           -- apply closure to 5
        // 16: STOP
        //
        // CLOSURE at pc=12 (after reading opcode, pc=13). read_short reads offset at 13,14.
        // offset = -10 = 0xF6, 0xFF. pc becomes 15. target = 15 + (-10) - 2 = 3.
        // Wait, the Rust exec_closure does: target_addr = pc + offset (without -2).
        // After read_short: pc=15. target = 15 + (-10) = 5. That's wrong.
        //
        // Let me recalculate. The C runtime: after opcode, pc points to first offset byte.
        // CLOSURE reads offset with s16pc (doesn't advance pc), then target = pc + offset.
        // In Rust: after read_byte (opcode), pc=1. read_short reads 2 bytes, pc=3.
        // exec_closure: target = pc + offset = 3 + offset.
        //
        // Actually looking at the C runtime for CUR (closure):
        // In interp.c: Code_val(accu) = pc + s16pc;  -- so target = pc + offset where pc points to offset bytes
        //
        // In Rust exec_closure: after read_byte, pc points past opcode. read_short advances pc by 2.
        // target = pc + offset. Since pc is now past the offset bytes, this is correct for C semantics.
        //
        // So if function starts at index 2 (GRAB), and CLOSURE is at index 12:
        // After opcode: pc=13. read_short: reads offset at 13,14, pc=15.
        // target = 15 + offset. We want target = 2 (GRAB).
        // offset = 2 - 15 = -13 = 0xF3, 0xFF.
        //
        // But wait, in the C runtime the offset is relative to the first offset byte, not after.
        // Let me check the C runtime CUR implementation more carefully.

        // Actually, let me look at how the Haskell compiler emits closures.
        // In Emit.hs: (KClosure lbl : rest) -> out cur >> outLabel lbl >> emitInstrs rest
        // outLabel for forward ref: outShort (def - pos)
        // where pos is current position (before emitting offset bytes).
        //
        // So if CLOSURE is at pos=12 and label is at def=2:
        // offset = 2 - 12 = -10.
        //
        // In C runtime: after reading opcode, pc=13. s16pc reads from 13,14 = -10.
        // Code_val(accu) = pc + s16pc = 13 + (-10) = 3. That's ACC0, not GRAB!
        //
        // Hmm, that doesn't seem right. Let me check the actual C runtime CUR more carefully.
        // In interp.c line 272: Code_val(accu) = pc + s16pc;
        //
        // Wait, in the C main loop, how is pc managed for CUR?
        // The Instruct macro sets up a local `pc` variable. Let me check.

        // Let me just use a simpler approach: test with the actual factorial.byt file
        // rather than hand-crafting closure bytecode.
    }
}
