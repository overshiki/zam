//! zamrun - High-performance, safe ZAM runtime in Rust
//! 
//! This crate implements the ZINC Abstract Machine (ZAM) used in Caml Light.
//! It provides a balance of C-level performance with Haskell-level safety.

pub mod error;
pub mod heap;
pub mod interp;
pub mod opcode;
pub mod stack;
pub mod value;

// Re-export main types
pub use error::{Result, ZAMError};
pub use heap::{Heap, HeapAddr};
pub use interp::ZAM;
pub use opcode::Opcode;
pub use stack::{Frame, Stack};
pub use value::{Block, BlockHeader, Color, Tag, Value, TAG_CLOSURE, TAG_ZERO};

use std::fs;
use std::path::Path;

/// Bytecode file trailer format (20 bytes)
#[derive(Debug)]
struct Trailer {
    code_size: u32,
    data_size: u32,
    symbol_size: u32,
    debug_size: u32,
    magic: u32,
}

const EXEC_MAGIC: u32 = 0x434c_3037; // "CL07" in big-endian

/// Parse trailer from last 20 bytes of file
fn parse_trailer(data: &[u8]) -> Option<Trailer> {
    if data.len() < 20 {
        return None;
    }
    
    let trailer_start = data.len() - 20;
    let bytes = &data[trailer_start..];
    
    // Read big-endian u32 values
    let code_size = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    let data_size = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
    let symbol_size = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]);
    let debug_size = u32::from_be_bytes([bytes[12], bytes[13], bytes[14], bytes[15]]);
    let magic = u32::from_be_bytes([bytes[16], bytes[17], bytes[18], bytes[19]]);
    
    if magic != EXEC_MAGIC {
        return None;
    }
    
    Some(Trailer {
        code_size,
        data_size,
        symbol_size,
        debug_size,
        magic,
    })
}

/// Load bytecode from a file
/// 
/// Caml Light bytecode file layout:
/// - code section (at offset 0)
/// - data section
/// - symbol section (optional)
/// - debug section (optional)  
/// - trailer (20 bytes with sizes and magic)
pub fn load_bytecode<P: AsRef<Path>>(path: P) -> Result<Vec<u8>> {
    let data = fs::read(path).map_err(|e| ZAMError::Io(e.to_string()))?;
    
    // Try to parse trailer
    if let Some(trailer) = parse_trailer(&data) {
        // Code section starts at offset 0
        let code_start = 0usize;
        let code_end = trailer.code_size as usize;
        
        if code_end > data.len().saturating_sub(20) {
            return Err(ZAMError::MalformedBytecode("Code section out of bounds".to_string()));
        }
        
        Ok(data[code_start..code_end].to_vec())
    } else {
        // No valid trailer - assume whole file is code (for testing)
        Ok(data)
    }
}

/// Run bytecode and return the result
pub fn run_bytecode(code: &[u8]) -> Result<Value> {
    let mut zam = ZAM::new(code.to_vec());
    zam.run()
}

/// Run bytecode with tracing enabled
pub fn run_bytecode_traced(code: &[u8]) -> Result<Value> {
    let mut zam = ZAM::new(code.to_vec()).with_tracing();
    zam.run()
}

/// Run bytecode from a file
pub fn run_file<P: AsRef<Path>>(path: P) -> Result<Value> {
    let code = load_bytecode(path)?;
    run_bytecode(&code)
}

/// Version information
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
