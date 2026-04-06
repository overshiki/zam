//! Safe, growable stacks for ZAM runtime

use crate::error::{Result, ZAMError};
use crate::Value;

/// A growable stack with safety checks
#[derive(Debug, Clone)]
pub struct Stack<T> {
    /// Stack storage
    data: Vec<T>,
    /// Current stack pointer (next free slot)
    sp: usize,
    /// Maximum capacity before error
    max_capacity: usize,
}

impl<T: Clone + Default> Stack<T> {
    /// Create a new stack with initial capacity
    pub fn with_capacity(capacity: usize) -> Self {
        let mut data = Vec::with_capacity(capacity);
        data.resize(capacity, T::default());
        Stack {
            data,
            sp: capacity, // Stack grows downward (like C runtime)
            max_capacity: 1024 * 1024, // 1M entries default max
        }
    }

    /// Create a new stack with custom max capacity
    pub fn with_max_capacity(initial: usize, max: usize) -> Self {
        let mut data = Vec::with_capacity(initial);
        data.resize(initial, T::default());
        Stack {
            data,
            sp: initial,
            max_capacity: max,
        }
    }

    /// Check if stack is empty
    pub fn is_empty(&self) -> bool {
        self.sp == self.data.capacity()
    }

    /// Get current stack size (number of elements)
    pub fn len(&self) -> usize {
        self.data.capacity() - self.sp
    }

    /// Get remaining capacity
    pub fn remaining(&self) -> usize {
        self.sp
    }

    /// Get total capacity
    pub fn capacity(&self) -> usize {
        self.data.capacity()
    }

    /// Push a value onto the stack
    /// 
    /// # Errors
    /// Returns `StackOverflow` if stack is full and cannot grow
    pub fn push(&mut self, value: T) -> Result<()> {
        if self.sp == 0 {
            // Need to grow
            self.grow()?;
        }
        
        self.sp -= 1;
        self.data[self.sp] = value;
        Ok(())
    }

    /// Pop a value from the stack
    /// 
    /// # Errors
    /// Returns `StackUnderflow` if stack is empty
    pub fn pop(&mut self) -> Result<T> {
        if self.sp >= self.data.capacity() {
            return Err(ZAMError::StackUnderflow("unknown"));
        }
        
        let value = self.data[self.sp].clone();
        self.sp += 1;
        Ok(value)
    }

    /// Peek at a value without removing it
    /// 
    /// `offset` is 0 for top of stack, 1 for next, etc.
    pub fn peek(&self, offset: usize) -> Option<&T> {
        let index = self.sp.checked_add(offset)?;
        self.data.get(index)
    }

    /// Get mutable reference to top value
    pub fn peek_mut(&mut self, offset: usize) -> Option<&mut T> {
        let index = self.sp.checked_add(offset)?;
        self.data.get_mut(index)
    }

    /// Drop n elements from the stack
    pub fn drop(&mut self, n: usize) -> Result<()> {
        if self.len() < n {
            return Err(ZAMError::StackUnderflow("unknown"));
        }
        self.sp += n;
        Ok(())
    }

    /// Grow the stack
    fn grow(&mut self) -> Result<()> {
        let old_cap = self.data.capacity();
        if old_cap >= self.max_capacity {
            return Err(ZAMError::StackOverflow("unknown"));
        }
        
        let new_cap = (old_cap * 2).min(self.max_capacity);
        let old_len = self.len();
        
        // Save current elements
        let elements: Vec<T> = self.data[self.sp..].iter().cloned().collect();
        
        // Resize with default values at the front
        self.data.resize(new_cap, T::default());
        
        // Move data to the end
        self.sp = new_cap - old_len;
        for (i, elem) in elements.iter().enumerate() {
            self.data[self.sp + i] = elem.clone();
        }
        
        Ok(())
    }

    /// Clear the stack
    pub fn clear(&mut self) {
        self.sp = self.data.capacity();
    }

    /// Get stack pointer (for debugging)
    pub fn sp(&self) -> usize {
        self.sp
    }

    /// Iterate over stack elements (top first)
    pub fn iter(&self) -> impl Iterator<Item = &T> {
        self.data[self.sp..].iter()
    }
}

impl Stack<Value> {
    /// Create a standard argument stack
    pub fn arg_stack() -> Self {
        Self::with_capacity(1024)
    }

    /// Create a standard argument stack with custom capacity
    pub fn arg_stack_with_capacity(cap: usize) -> Self {
        Self::with_capacity(cap)
    }
}

/// Return stack frame
#[derive(Debug, Clone, Default)]
pub struct Frame {
    pub pc: u32,
    pub env: Vec<Value>,
    pub cache_size: u32,
}

/// The return stack
pub type ReturnStack = Stack<Frame>;

impl ReturnStack {
    /// Create a standard return stack
    pub fn ret_stack() -> Self {
        Self::with_capacity(1024)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_basic_push_pop() {
        let mut stack = Stack::with_capacity(10);
        
        assert!(stack.is_empty());
        
        stack.push(Value::from_int(1)).unwrap();
        stack.push(Value::from_int(2)).unwrap();
        stack.push(Value::from_int(3)).unwrap();
        
        assert_eq!(stack.len(), 3);
        
        assert_eq!(stack.pop().unwrap().to_int(), 3);
        assert_eq!(stack.pop().unwrap().to_int(), 2);
        assert_eq!(stack.pop().unwrap().to_int(), 1);
        
        assert!(stack.is_empty());
    }

    #[test]
    fn test_peek() {
        let mut stack = Stack::with_capacity(10);
        
        stack.push(Value::from_int(10)).unwrap();
        stack.push(Value::from_int(20)).unwrap();
        
        assert_eq!(stack.peek(0).unwrap().to_int(), 20);
        assert_eq!(stack.peek(1).unwrap().to_int(), 10);
        assert!(stack.peek(2).is_none());
    }

    #[test]
    fn test_underflow() {
        let mut stack: Stack<Value> = Stack::with_capacity(10);
        
        assert!(matches!(
            stack.pop(),
            Err(ZAMError::StackUnderflow(_))
        ));
    }

    #[test]
    fn test_growth() {
        let mut stack = Stack::with_max_capacity(2, 100);
        
        // Fill initial capacity
        stack.push(Value::from_int(1)).unwrap();
        stack.push(Value::from_int(2)).unwrap();
        
        assert_eq!(stack.capacity(), 2);
        
        // This should trigger growth
        stack.push(Value::from_int(3)).unwrap();
        
        assert!(stack.capacity() > 2);
        assert_eq!(stack.len(), 3);
        
        // Verify all values still accessible (pop order)
        assert_eq!(stack.pop().unwrap().to_int(), 3);
        assert_eq!(stack.pop().unwrap().to_int(), 2);
        assert_eq!(stack.pop().unwrap().to_int(), 1);
    }

    #[test]
    fn test_drop() {
        let mut stack = Stack::with_capacity(10);
        
        for i in 0..5 {
            stack.push(Value::from_int(i)).unwrap();
        }
        
        stack.drop(3).unwrap();
        assert_eq!(stack.len(), 2);
        
        assert_eq!(stack.pop().unwrap().to_int(), 1);
        assert_eq!(stack.pop().unwrap().to_int(), 0);
    }

    #[test]
    fn test_clear() {
        let mut stack = Stack::with_capacity(10);
        
        for i in 0..5 {
            stack.push(Value::from_int(i)).unwrap();
        }
        
        stack.clear();
        assert!(stack.is_empty());
        assert_eq!(stack.capacity(), 10); // Capacity preserved
    }

    #[test]
    fn test_frame_stack() {
        let mut stack = ReturnStack::ret_stack();
        
        stack.push(Frame {
            pc: 100,
            env: vec![Value::from_int(1)],
            cache_size: 1,
        }).unwrap();
        
        let frame = stack.pop().unwrap();
        assert_eq!(frame.pc, 100);
    }
}
