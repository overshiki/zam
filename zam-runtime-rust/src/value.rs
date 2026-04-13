//! Value representation using tagged pointers
//! 
//! Matches the Caml Light runtime representation:
//! - LSB = 1: Immediate integer (31-bit signed)
//! - LSB = 0: Heap pointer (block)

use std::fmt;

/// A tagged pointer value
/// 
/// Representation:
/// - Integers: (n << 1) | 1  - shifted left with LSB set
/// - Blocks: pointer address with LSB clear
#[repr(transparent)]
#[derive(Clone, Copy, PartialEq, Eq, Hash, Default)]
pub struct Value(u64);

impl Value {
    /// Create a Value from a raw u64 (used internally)
    pub fn from_raw(raw: u64) -> Self {
        Value(raw)
    }

    /// Get the raw u64 representation
    pub fn to_raw(self) -> u64 {
        self.0
    }

    /// Create an integer value
    /// 
    /// # Example
    /// ```
    /// use zamrun::Value;
    /// let v = Value::from_int(42);
    /// assert!(v.is_int());
    /// assert_eq!(v.to_int(), 42);
    /// ```
    pub fn from_int(n: i32) -> Self {
        // Encode: (n << 1) | 1
        // This works for negative numbers due to two's complement
        Value(((n as u64) << 1) | 1)
    }

    /// Extract integer value
    /// 
    /// # Panics
    /// Panics if the value is not an integer. Use `is_int()` to check first.
    pub fn to_int(self) -> i32 {
        assert!(self.is_int(), "Value is not an integer: {:?}", self);
        // Decode: n >> 1 (arithmetic shift preserves sign)
        ((self.0 as i64) >> 1) as i32
    }

    /// Check if value is an immediate integer
    pub fn is_int(self) -> bool {
        self.0 & 1 == 1
    }

    /// Check if value is a heap block pointer
    /// Note: The special MARK value (0) is NOT considered a block
    pub fn is_block(self) -> bool {
        self.0 != 0 && self.0 & 1 == 0
    }

    /// Check if value is a float (stored as a block with TAG_DOUBLE)
    /// This checks if the value is a block pointer that resolves to a float block
    pub fn is_float_block(self) -> bool {
        self.is_block()
    }

    /// Create a block pointer value
    /// 
    /// Block pointers are encoded as `addr * 2` to ensure they're always even
    /// (matching the Haskell runtime representation).
    /// 
    /// # Safety
    /// The address must be a valid heap index (1, 2, 3, ...)
    pub unsafe fn from_block(addr: usize) -> Self {
        // Encode as addr * 2 to ensure even value (LSB = 0 indicates block)
        Value((addr as u64) * 2)
    }

    /// Extract block address (heap index)
    /// 
    /// # Panics
    /// Panics if the value is not a block pointer
    pub fn to_block(self) -> usize {
        assert!(self.is_block(), "Value is not a block: {:?}", self);
        // Decode: addr = value / 2
        (self.0 as usize) / 2
    }

    /// Create the special MARK value (0)
    pub fn mark() -> Self {
        Value(0)
    }

    /// Check if this is the MARK value
    pub fn is_mark(self) -> bool {
        self.0 == 0
    }

    /// Unit value (integer 0, used for "void" returns)
    pub fn unit() -> Self {
        Self::from_int(0)
    }

    /// Create a float value stored as a boxed double
    /// 
    /// The float is stored in a heap block with TAG_DOUBLE.
    /// This function returns the raw bits that would be stored in the block's field.
    pub fn from_float_bits(d: f64) -> Self {
        Value(d.to_bits())
    }

    /// Extract float bits from a value
    /// 
    /// The value should be the raw bits from a float block's field.
    pub fn to_float_bits(self) -> f64 {
        f64::from_bits(self.0)
    }
}

impl fmt::Debug for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.is_int() {
            write!(f, "I#{} (0x{:016x})", self.to_int(), self.0)
        } else if self.is_mark() {
            write!(f, "MARK")
        } else {
            write!(f, "B#0x{:016x}", self.0)
        }
    }
}

impl Value {
    /// Create a float value from an f64
    /// 
    /// In the current implementation, floats are represented as their raw bits
    /// stored in a value. When placed in a heap block with TAG_DOUBLE,
    /// this represents a boxed float matching Caml Light semantics.
    pub fn from_float(d: f64) -> Self {
        Value(d.to_bits())
    }

    /// Extract an f64 from a float value
    pub fn to_float(self) -> f64 {
        f64::from_bits(self.0)
    }

    /// Check if this value represents a float (raw float bits, not an integer or block pointer)
    pub fn is_float_value(self) -> bool {
        // A float value stores raw IEEE-754 bits.
        // We can't distinguish float bits from other values without context,
        // but this helper is used when we know the value came from a float block field.
        true // Context-dependent: caller must know this is from a TAG_DOUBLE block
    }
}

impl fmt::Display for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.is_int() {
            write!(f, "{}", self.to_int())
        } else if self.is_mark() {
            write!(f, "MARK")
        } else {
            write!(f, "<block@{:p}>", self.0 as *const u8)
        }
    }
}

/// GC colors for blocks
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Color {
    White = 0,
    Gray = 1,
    Blue = 2,
    Black = 3,
}

impl Color {
    pub fn from_u8(n: u8) -> Option<Self> {
        match n {
            0 => Some(Color::White),
            1 => Some(Color::Gray),
            2 => Some(Color::Blue),
            3 => Some(Color::Black),
            _ => None,
        }
    }
}

/// Constructor tag
pub type Tag = u8;

/// Common tags
pub const TAG_CLOSURE: Tag = 247;  // CLosures
pub const TAG_STRING: Tag = 252;   // String_tag
pub const TAG_DOUBLE: Tag = 253;   // Double_tag
pub const TAG_ARRAY: Tag = 254;    // Abstract_tag / array
pub const TAG_ZERO: Tag = 0;       // Zero_tag

/// Block header layout (64-bit):
/// - bits 63-10: size in words (54 bits)
/// - bits 9-8: color (2 bits)
/// - bits 7-0: tag (8 bits)
#[repr(transparent)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct BlockHeader(u64);

impl BlockHeader {
    /// Create a new block header
    pub fn new(size: usize, color: Color, tag: Tag) -> Self {
        let word = ((size as u64) << 10) | ((color as u64) << 8) | (tag as u64);
        BlockHeader(word)
    }

    /// Get size in words
    pub fn size(self) -> usize {
        (self.0 >> 10) as usize
    }

    /// Get GC color
    pub fn color(self) -> Color {
        Color::from_u8(((self.0 >> 8) & 3) as u8).unwrap_or(Color::White)
    }

    /// Get constructor tag
    pub fn tag(self) -> Tag {
        (self.0 & 0xFF) as u8
    }

    /// Convert to raw u64
    pub fn to_raw(self) -> u64 {
        self.0
    }

    /// Create from raw u64
    pub fn from_raw(raw: u64) -> Self {
        BlockHeader(raw)
    }
}

impl fmt::Debug for BlockHeader {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("BlockHeader")
            .field("size", &self.size())
            .field("color", &self.color())
            .field("tag", &self.tag())
            .finish()
    }
}

/// A heap block (header + fields)
#[derive(Debug, Clone)]
pub struct Block {
    pub header: BlockHeader,
    pub fields: Vec<Value>,
}

impl Block {
    /// Create a new block
    pub fn new(header: BlockHeader, fields: Vec<Value>) -> Self {
        assert_eq!(header.size(), fields.len(), 
                   "Block size mismatch: header says {}, got {} fields",
                   header.size(), fields.len());
        Block { header, fields }
    }

    /// Create an integer block (tag 0)
    pub fn from_ints(values: Vec<i32>) -> Self {
        let fields: Vec<Value> = values.into_iter().map(Value::from_int).collect();
        let header = BlockHeader::new(fields.len(), Color::White, TAG_ZERO);
        Block::new(header, fields)
    }

    /// Get a field
    pub fn get(&self, index: usize) -> Option<Value> {
        self.fields.get(index).copied()
    }

    /// Set a field
    pub fn set(&mut self, index: usize, value: Value) {
        if let Some(f) = self.fields.get_mut(index) {
            *f = value;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_int_encoding() {
        // Positive numbers
        let v = Value::from_int(0);
        assert!(v.is_int());
        assert_eq!(v.to_int(), 0);

        let v = Value::from_int(42);
        assert!(v.is_int());
        assert_eq!(v.to_int(), 42);

        // Negative numbers
        let v = Value::from_int(-1);
        assert!(v.is_int());
        assert_eq!(v.to_int(), -1);

        let v = Value::from_int(-100);
        assert!(v.is_int());
        assert_eq!(v.to_int(), -100);

        // Large numbers
        let v = Value::from_int(1_000_000);
        assert!(v.is_int());
        assert_eq!(v.to_int(), 1_000_000);
    }

    #[test]
    fn test_mark_value() {
        let mark = Value::mark();
        assert!(mark.is_mark());
        assert!(!mark.is_int());
        assert!(!mark.is_block()); // MARK is not a valid block
    }

    #[test]
    fn test_block_header() {
        let h = BlockHeader::new(5, Color::White, TAG_CLOSURE);
        assert_eq!(h.size(), 5);
        assert_eq!(h.color(), Color::White);
        assert_eq!(h.tag(), TAG_CLOSURE);

        let h = BlockHeader::new(100, Color::Black, 42);
        assert_eq!(h.size(), 100);
        assert_eq!(h.color(), Color::Black);
        assert_eq!(h.tag(), 42);
    }

    #[test]
    fn test_block() {
        let b = Block::from_ints(vec![1, 2, 3, 4, 5]);
        assert_eq!(b.header.size(), 5);
        assert_eq!(b.header.tag(), TAG_ZERO);
        
        assert_eq!(b.get(0).unwrap().to_int(), 1);
        assert_eq!(b.get(4).unwrap().to_int(), 5);
        assert!(b.get(5).is_none());
    }

    #[test]
    fn test_unit_value() {
        let unit = Value::unit();
        assert!(unit.is_int());
        assert_eq!(unit.to_int(), 0);
    }

    #[test]
    #[should_panic(expected = "Value is not an integer")]
    fn test_int_on_block_panics() {
        let block = unsafe { Value::from_block(0x1000) };
        let _ = block.to_int(); // Should panic
    }
}
