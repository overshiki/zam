//! Simple heap for block allocation
//! 
//! This is a basic bump allocator for simplicity.
//! A production implementation would use a proper GC.

use crate::error::{Result, ZAMError};
use crate::value::{Block, BlockHeader, Color, Value};

/// Heap address
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct HeapAddr(pub usize);

/// Simple bump-allocated heap
/// 
/// Note: This implementation does not garbage collect.
/// For long-running programs, this will eventually exhaust memory.
pub struct Heap {
    /// Heap memory
    memory: Vec<Block>,
    /// Next allocation address (index into memory)
    next_addr: usize,
    /// Maximum number of blocks
    max_blocks: usize,
}

impl Heap {
    /// Create a new heap with initial capacity
    /// Note: Address 0 is reserved (marks NULL), so we start from 1
    pub fn with_capacity(capacity: usize) -> Self {
        Heap {
            memory: Vec::with_capacity(capacity),
            next_addr: 1, // Start from 1 (0 is reserved for NULL)
            max_blocks: capacity,
        }
    }

    /// Create a default heap (64K blocks)
    pub fn new() -> Self {
        Self::with_capacity(64 * 1024)
    }

    /// Allocate a new block
    pub fn alloc(&mut self, header: BlockHeader, fields: Vec<Value>) -> Result<HeapAddr> {
        if self.memory.len() >= self.max_blocks {
            return Err(ZAMError::HeapExhausted);
        }

        let block = Block::new(header, fields);
        let addr = HeapAddr(self.next_addr);
        
        if self.next_addr < self.memory.len() {
            self.memory[self.next_addr] = block;
        } else {
            self.memory.push(block);
        }
        
        self.next_addr += 1;
        Ok(addr)
    }

    /// Allocate a simple integer block
    pub fn alloc_ints(&mut self, values: Vec<i32>) -> Result<HeapAddr> {
        use crate::value::{BlockHeader, TAG_ZERO};
        
        let fields: Vec<Value> = values.into_iter().map(Value::from_int).collect();
        let header = BlockHeader::new(fields.len(), Color::White, TAG_ZERO);
        self.alloc(header, fields)
    }

    /// Look up a block by address
    /// Note: Addresses are 1-based indices, so we subtract 1 to get the array index
    pub fn get(&self, addr: HeapAddr) -> Option<&Block> {
        self.memory.get(addr.0.checked_sub(1)?)
    }

    /// Look up a block mutably
    pub fn get_mut(&mut self, addr: HeapAddr) -> Option<&mut Block> {
        self.memory.get_mut(addr.0.checked_sub(1)?)
    }

    /// Convert a Value (block pointer) to a block reference
    pub fn resolve(&self, value: Value) -> Option<&Block> {
        if value.is_block() && !value.is_mark() {
            self.get(HeapAddr(value.to_block()))
        } else {
            None
        }
    }

    /// Update a closure's environment in the heap
    /// The closure block format is: [code_addr, env...]
    pub fn store_closure_env(&mut self, addr: HeapAddr, new_env: Vec<Value>) -> Result<()> {
        if let Some(block) = self.get_mut(addr) {
            // Keep the first field (code address), replace the rest with new_env
            let mut new_fields = Vec::with_capacity(1 + new_env.len());
            if let Some(code_val) = block.get(0) {
                new_fields.push(code_val);
            } else {
                return Err(ZAMError::InvalidBlockAccess { index: 0, size: block.header.size() });
            }
            new_fields.extend(new_env);
            block.fields = new_fields;
            // Update header size
            block.header = BlockHeader::new(block.fields.len(), block.header.color(), block.header.tag());
            Ok(())
        } else {
            Err(ZAMError::InvalidHeapAddress(addr))
        }
    }

    /// Get the number of allocated blocks
    pub fn size(&self) -> usize {
        self.memory.len()
    }

    /// Get remaining capacity
    pub fn remaining(&self) -> usize {
        self.max_blocks - self.memory.len()
    }

    /// Clear the heap (reset allocation)
    pub fn clear(&mut self) {
        self.memory.clear();
        self.next_addr = 1; // Reset to initial address
    }
}

impl Default for Heap {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_basic_allocation() {
        let mut heap = Heap::with_capacity(100);
        
        let header = BlockHeader::new(3, Color::White, 0);
        let fields = vec![
            Value::from_int(1),
            Value::from_int(2),
            Value::from_int(3),
        ];
        
        let addr = heap.alloc(header, fields).unwrap();
        assert_eq!(addr.0, 1); // First allocation is at address 1
        
        let block = heap.get(addr).unwrap();
        assert_eq!(block.header.size(), 3);
        assert_eq!(block.get(0).unwrap().to_int(), 1);
        assert_eq!(block.get(2).unwrap().to_int(), 3);
    }

    #[test]
    fn test_alloc_ints() {
        let mut heap = Heap::with_capacity(100);
        
        let addr = heap.alloc_ints(vec![10, 20, 30]).unwrap();
        
        let block = heap.get(addr).unwrap();
        assert_eq!(block.get(0).unwrap().to_int(), 10);
        assert_eq!(block.get(1).unwrap().to_int(), 20);
        assert_eq!(block.get(2).unwrap().to_int(), 30);
    }

    #[test]
    fn test_heap_exhaustion() {
        let mut heap = Heap::with_capacity(2);
        
        // First allocation succeeds
        let header = BlockHeader::new(1, Color::White, 0);
        heap.alloc(header.clone(), vec![Value::from_int(1)]).unwrap();
        
        // Second allocation succeeds
        heap.alloc(header.clone(), vec![Value::from_int(2)]).unwrap();
        
        // Third allocation fails
        assert!(matches!(
            heap.alloc(header, vec![Value::from_int(3)]),
            Err(ZAMError::HeapExhausted)
        ));
    }

    #[test]
    fn test_resolve() {
        let mut heap = Heap::with_capacity(100);
        
        let addr = heap.alloc_ints(vec![42]).unwrap();
        let block_ptr = unsafe { Value::from_block(addr.0) };
        
        let block = heap.resolve(block_ptr).unwrap();
        assert_eq!(block.get(0).unwrap().to_int(), 42);
        
        // Integer should return None
        assert!(heap.resolve(Value::from_int(42)).is_none());
        
        // MARK should return None
        assert!(heap.resolve(Value::mark()).is_none());
    }
}
