# ZAM Runtime Model

Haskell implementations of the ZINC Abstract Machine (ZAM) runtime from Caml Light.

## Features

- **Two implementations**: Handwritten and Agda-extracted (verified)
- **Full instruction execution**: Both runtimes execute ZAM bytecode
- **Common API**: Type class interface for both runtimes
- **Differential testing**: Compare implementations side-by-side
- **Shared types**: Common representation for values, state, errors

## Quick Start

### Build

```bash
cd /home/le/lang/haskell/zam
cabal build zam-runtime-model
```

### Run Tests

```bash
# Test handwritten implementation
cabal run zam-handwritten

# Test verified (Agda-extracted) implementation  
cabal run zam-verified

# Compare both implementations
cabal run zam-diff
```

### Expected Output

All three commands should succeed with matching results:

```
=== Differential Testing: Handwritten vs Verified ===
Test bytecode: [0,42,58]

--- Handwritten Runtime ---
PC: 3, Accu: 42

--- Verified Runtime ---
PC: 3, Accu: Block@0x15

--- Comparison ---
PASS: Results match!
```

## Executables

### 1. zam-handwritten

Handwritten Haskell implementation with full instruction support:
- CONSTBYTE, CONSTSHORT - Load constants
- ACC0-ACC5 - Environment access  
- PUSH - Stack operations
- ADDINT, SUBINT, MULINT - Arithmetic
- STOP - Halt execution

```bash
cabal run zam-handwritten
```

### 2. zam-verified

Verified implementation extracted from Agda proofs:
- Uses Agda-extracted interpreter core
- Full state conversion (Haskell ↔ Agda)
- Same instruction set as handwritten

```bash
cabal run zam-verified
```

### 3. zam-diff

Differential testing tool that runs both implementations and compares results:

```bash
cabal run zam-diff
```

## API Usage

```haskell
import RuntimeModel.Common.Types
import RuntimeModel.Common.API
import RuntimeModel.Handwritten  -- or RuntimeModel.Verified

-- Create runtime
let rt = handwrittenRuntime  -- or verifiedRuntime

-- Initialize with bytecode
let state = runtimeInitialState rt [0, 42, 58]

-- Run the program
result <- runtimeRun rt state

case result of
    Left err  -> putStrLn $ "Error: " ++ ppError err
    Right final -> putStrLn $ "Result: " ++ ppValue (zamAccu final)
```

## Architecture

```
┌─────────────────────────────────────────┐
│         RuntimeModel.Common             │
│  ┌─────────────┐    ┌────────────────┐  │
│  │   Types     │    │      API       │  │
│  │  (shared)   │    │  (type class)  │  │
│  └─────────────┘    └────────────────┘  │
└─────────────────────────────────────────┘
            │                      │
     ┌──────┴──────┐        ┌─────┴──────┐
     ▼             ▼        ▼            ▼
┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐
│ Handwritten│ │ Verified │ │   Diff   │ │  Tests   │
│  Runtime   │ │  Runtime │ │  Tool    │ │          │
└──────────┘ └──────────┘ └──────────┘ └──────────┘
       │              │            │
       └──────────────┴────────────┘
              Both produce
              matching results!
```

## Implementation Details

### Handwritten Runtime

- Pure Haskell implementation
- Direct bytecode interpretation
- Proper stack and environment management
- Tagged integer representation

### Verified Runtime

- Agda-extracted core (`ZAM.InterpreterExtractable`)
- Bidirectional state conversion
- Uses Agda's step function for execution
- Handles Agda/Haskell type differences

### Key Technical Challenges

| Challenge | Solution |
|-----------|----------|
| Bytecode type mismatch | Explicit `Word8` → `Data.Word.Word8` conversion |
| Halt detection | PC bounds check before stepping |
| Value encoding | Decode values for comparison (tagged vs raw) |
| Either types | Pattern synonym compatibility layer |

## Test Example

Bytecode `[0, 42, 58]` represents:
- `0` - CONSTBYTE opcode
- `42` - The constant value
- `58` - STOP opcode

Both runtimes correctly:
1. Load 42 into accumulator
2. Advance PC to 3
3. Halt on STOP
4. Return matching results

## Project Structure

```
zam-runtime-model/
├── src/
│   ├── RuntimeModel/
│   │   ├── Common/
│   │   │   ├── Types.hs      # Value, ZAMState, ZAMError
│   │   │   └── API.hs        # ZAMRuntime type class
│   │   ├── Handwritten.hs    # Full interpreter
│   │   └── Verified.hs       # Agda wrapper
│   └── RuntimeModel.hs       # Main module
├── app/
│   ├── handwritten/Main.hs   # Handwritten executable
│   ├── verified/Main.hs      # Verified executable
│   └── diff/Main.hs          # Differential testing
└── zam-runtime-model.cabal
```

## Documentation

- [Two Runtimes Implementation](../docs/Two-Runtimes-Implementation.md) - Detailed design
- [Using Verified Runtime](../docs/Using-Verified-Runtime.md) - Agda extraction guide

## Status

✅ **Complete** - Both runtimes execute correctly with matching results

## License

MIT License - See project root for details
