# ZAM Runtime

A handwritten Haskell implementation of the ZINC Abstract Machine (ZAM) runtime
from Caml Light. It is the only runtime in this repository: the `zam`
executable runs compiled bytecode with it in-process.

## Features

- **Instruction execution**: runs the ZAM bytecode produced by `zam-compiler`
- **Bytecode loader**: reads the `.byt` container (code, globals, trailer)
- **Pure state machine**: interpreter core in `RuntimeModel.Interpreter`
- **Traceable**: every state transition can be logged via `TraceEvent`
- **Testable**: pure API, exercised by the `runtime-tests` cabal test suite

## Modules

```
zam-runtime/
├── src/
│   ├── RuntimeModel/
│   │   ├── Values.hs       # Value, tagged integers, block pointers
│   │   ├── Stacks.hs       # Argument and return stacks
│   │   ├── Heap.hs         # Heap allocation, blocks, GC colors
│   │   ├── Bytecode.hs     # .byt container: globals encoding, assemble/decode
│   │   └── Interpreter.hs  # Opcode dispatch, machine loop, loadBytecode
│   └── RuntimeModel.hs     # Convenience re-exports
├── test/
│   └── SimpleTests.hs      # Cabal test suite (runtime-tests)
└── zam-runtime.cabal
```

The package is named `zam-runtime`; the Haskell modules keep the
`RuntimeModel.*` names.

## API Usage

```haskell
import qualified Data.ByteString as BS
import qualified RuntimeModel as RM

main :: IO ()
main = do
    code <- BS.readFile "data/factorial.ml.byt"
    let cfg = RM.defaultConfig { RM.cfgTraceEnabled = False }
    case RM.runBytecodeFile cfg code (RM.runUntilStop >> RM.getResult) of
        Left err        -> putStrLn $ "Error: " ++ show err
        Right (val, _)  -> putStrLn $ "Result: " ++ show val
```

`runBytecodeFile` reads the header/trailer of a `.byt` image and loads its
global data as well as its code. `RM.runBytecode` runs raw code bytes;
`RM.defaultConfig` carries `cfgTraceEnabled` and `cfgMaxSteps`.

## Build and Test

```bash
cabal build all
cabal test all
```

## Documentation

- [Haskell Runtime](../docs/runtime-haskell.md) - Runtime architecture and design
- [Usage Guide](../docs/usage.md) - Building and running the compiler

## License

MIT License - See project root for details
