//! Error types for ZAM runtime

use thiserror::Error;

/// Errors that can occur during ZAM execution
#[derive(Error, Debug, Clone, PartialEq)]
pub enum ZAMError {
    #[error("Invalid opcode: {0}")]
    InvalidOpcode(u8),

    #[error("Invalid program counter: {0}")]
    InvalidPC(u32),

    #[error("Stack overflow in {0} stack")]
    StackOverflow(&'static str),

    #[error("Stack underflow in {0} stack")]
    StackUnderflow(&'static str),

    #[error("Heap exhausted")]
    HeapExhausted,

    #[error("Invalid heap address: {0:?}")]
    InvalidHeapAddress(crate::HeapAddr),

    #[error("Invalid block access: index {index} in block of size {size}")]
    InvalidBlockAccess { index: usize, size: usize },

    #[error("Invalid primitive index: {0}")]
    InvalidPrimitive(u16),

    #[error("Invalid argument count for primitive: expected {expected}, got {got}")]
    InvalidArgCount { expected: u8, got: usize },

    #[error("Division by zero")]
    DivisionByZero,

    #[error("IO error: {0}")]
    Io(String),

    #[error("FFI error: {0}")]
    Ffi(String),

    #[error("Step limit exceeded: {0}")]
    StepLimitExceeded(u64),

    #[error("Execution stopped")]
    Stopped,

    #[error("Malformed bytecode: {0}")]
    MalformedBytecode(String),

    #[error("Environment index out of bounds: {index} (size: {size})")]
    EnvIndexOutOfBounds { index: usize, size: usize },

    #[error("Global index out of bounds: {index} (size: {size})")]
    GlobalIndexOutOfBounds { index: usize, size: usize },

    #[error("Not yet implemented: {0}")]
    NotImplemented(&'static str),
}

/// Result type alias for ZAM operations
pub type Result<T> = std::result::Result<T, ZAMError>;

/// Stack-specific errors
#[derive(Error, Debug, Clone, PartialEq)]
pub enum StackError {
    #[error("Stack overflow")]
    Overflow,

    #[error("Stack underflow")]
    Underflow,

    #[error("Invalid peek offset: {offset} (size: {size})")]
    InvalidOffset { offset: usize, size: usize },
}

/// Heap-specific errors
#[derive(Error, Debug, Clone, PartialEq)]
pub enum HeapError {
    #[error("Out of memory: requested {requested}, available {available}")]
    OutOfMemory { requested: usize, available: usize },

    #[error("Invalid address: {0:?}")]
    InvalidAddress(crate::HeapAddr),

    #[error("Double free")]
    DoubleFree,
}
