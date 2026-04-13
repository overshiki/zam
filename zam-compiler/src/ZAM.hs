{-# LANGUAGE GADTs #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE TupleSections #-}

-- | ZAM Compiler Module
--
-- This module implements a compiler from Lambda IR to ZINC Abstract Machine (ZAM) bytecode.
-- The ZAM is a stack-based abstract machine designed for efficient execution of functional
-- languages, particularly those with lexical scoping and first-class functions.
--
-- == Architecture Overview
--
-- The compilation pipeline:
-- 1. Source code (ML-like syntax) → Parser → Lambda IR
-- 2. Lambda IR → This compiler → ZAM bytecode
-- 3. ZAM bytecode → Runtime (C/Rust/Haskell) → Execution
--
-- == Key Design Decisions
--
-- * De Bruijn indices for variable binding (no string names at runtime)
-- * Accumulator-based evaluation (single value register + stack)
-- * Environment frames for lexical scoping
-- * Closure conversion for higher-order functions
-- * Tail-call optimization via KReturn/KTermApply distinction
--
-- == ZAM Machine State
--
-- The ZAM consists of:
-- * Accumulator (accu): holds the current value being computed
-- * Stack: operand stack for temporary values
-- * Environment: linked list of frames holding bound variables
-- * Code: instruction sequence being executed
--
module ZAM where

import Control.Monad.State
import Control.Monad.Writer
import Data.List (sortBy)
import Debug.Trace (trace)
import Data.Map (Map)
import qualified Data.Map as M
import Data.Vector (Vector)
import qualified Data.Vector as V

-- ============================================================================
-- Section 1: Constants and Basic Types (corresponds to const.ml)
-- ============================================================================

-- | Atomic constants are the primitive, unboxed values in the language.
-- These are values that can be directly represented without heap allocation.
data AtomicConstant
    = ACInt Int           -- ^ Integer literal (e.g., 42, -7)
    | ACChar Char         -- ^ Character literal (e.g., 'a', '\n')
    | ACFloat Double      -- ^ Floating-point literal (e.g., 3.14)
    | ACString String     -- ^ String literal (heap-allocated but atomic at this level)
    deriving (Eq, Ord, Show)

-- | Structured constants are compile-time constant values that may contain
-- nested structure. Used for pattern matching and constant propagation.
data StructConstant
    = SCAtom AtomicConstant                  -- ^ Atomic constant wrapper
    | SCBlock ConstrTag [StructConstant]     -- ^ Constructor block with tag and fields
    deriving (Eq, Ord, Show)

-- | Constructor tags identify data constructors.
-- Regular constructors have numeric tags with known arity.
-- Extensible constructors (from extensible variants) are identified by
-- module and constructor name strings.
data ConstrTag
    = ConstrRegular Int Int    -- ^ Regular constructor: tag number, arity
    | ConstrExtensible String String  -- ^ Extensible: module name, constructor name
    deriving (Eq, Ord, Show)

-- | Extract an integer value from an atomic constant.
-- Used for pattern matching on integers and characters.
-- Raises an error for floats and strings.
intOfAtom :: AtomicConstant -> Int
intOfAtom (ACInt n) = n
intOfAtom (ACChar c) = fromEnum c
intOfAtom _ = error "intOfAtom: not an int/char"

-- ============================================================================
-- Section 2: Primitive Operations (corresponds to prim.ml)
-- ============================================================================

-- | Primitive operations built into the runtime.
-- These operations are directly supported by the ZAM without function calls.
data Primitive
    -- Virtual primitives: used during compilation but may not appear in final code
    = PDummy Int              -- ^ Create uninitialized heap block with n fields
    | PUpdate                 -- ^ Update a heap block field (for lazy evaluation/tying the knot)
    
    -- Field access primitives for heap-allocated data
    | PField Int              -- ^ Read the n-th field of a heap block
    | PSetField Int           -- ^ Set the n-th field of a heap block
    
    -- Block construction
    | PMakeBlock ConstrTag Int  -- ^ Create a new heap block with tag and n fields
    
    -- Global variable access (for top-level bindings)
    | PGetGlobal QualifiedIdent  -- ^ Read a global variable
    | PSetGlobal QualifiedIdent  -- ^ Write a global variable
    
    -- Integer arithmetic
    | PNegInt | PAddInt | PSubInt | PMulInt | PDivInt | PModInt
    
    -- Floating-point arithmetic
    | PAddFloat | PSubFloat | PMulFloat | PDivFloat | PNegFloat
    
    -- Type conversion
    | PIntOfFloat | PFloatOfInt
    
    -- Comparisons (parameterized by the test to perform)
    | PIntComp PrimTest       -- ^ Integer comparison
    | PFloatComp PrimTest     -- ^ Float comparison
    | PStringComp PrimTest    -- ^ String comparison
    
    -- Logical operations
    | PNot                    -- ^ Logical negation
    | PSequand                -- ^ Short-circuit AND (&&)
    | PSequor                 -- ^ Short-circuit OR (||)
    | PRaise                  -- ^ Raise an exception
    | PTagOf                  -- ^ Get constructor tag of a block
    | PIncr | PDecr           -- ^ Increment/decrement (for efficient for-loops)
    deriving (Eq, Show)

-- | Comparison tests for primitive operations.
-- PTNoteqImm is a special case for comparing against a specific constant,
-- which allows more efficient code generation in some cases.
data PrimTest
    = PTeq | PTNoteq | PTNoteqImm AtomicConstant  -- ^ Equal, not equal, not equal to immediate
    | PTLt | PTLe | PTGt | PTGe                   -- ^ Less, less-equal, greater, greater-equal
    deriving (Eq, Show)

-- | Boolean tests used in conditional branching.
-- These represent the various kinds of conditions that can be tested.
data BoolTest
    = PeqTest | PNoteqTest                   -- ^ Pointer equality/inequality
    | PIntTest PrimTest                      -- ^ Integer comparison
    | PFloatTest PrimTest                    -- ^ Float comparison
    | PStringTest PrimTest                   -- ^ String comparison
    | PNoteqTagTest ConstrTag                -- ^ Constructor tag inequality (pattern matching)
    deriving (Eq, Show)

-- | Invert a boolean test (swap true/false branches).
-- Used for optimizing negated conditions.
invertBoolTest :: BoolTest -> BoolTest
invertBoolTest PeqTest = PNoteqTest
invertBoolTest PNoteqTest = PeqTest
invertBoolTest (PIntTest t) = PIntTest (invertPrimTest t)
invertBoolTest (PFloatTest t) = PFloatTest (invertPrimTest t)
invertBoolTest (PStringTest t) = PStringTest (invertPrimTest t)
invertBoolTest (PNoteqTagTest t) = error "invertBoolTest: PNoteqTagTest"

-- | Invert a primitive comparison test.
-- Maps each comparison to its logical negation.
invertPrimTest :: PrimTest -> PrimTest
invertPrimTest PTeq = PTNoteq
invertPrimTest PTNoteq = PTeq
invertPrimTest (PTNoteqImm x) = error "invertPrimTest: PTNoteqImm"
invertPrimTest PTLt = PTGe
invertPrimTest PTLe = PTGt
invertPrimTest PTGt = PTLe
invertPrimTest PTGe = PTLt

-- | Create a BoolTest for comparing against an atomic constant.
-- This is used when generating pattern matching code for literals.
testForAtom :: AtomicConstant -> BoolTest
testForAtom (ACInt x) = PIntTest (PTNoteqImm (ACInt x))
testForAtom (ACChar x) = PIntTest (PTNoteqImm (ACInt (fromEnum x)))
testForAtom (ACFloat x) = PFloatTest (PTNoteqImm (ACFloat x))
testForAtom (ACString x) = PStringTest (PTNoteqImm (ACString x))

-- | Qualified identifier for global variables.
-- Format: "Module.identifier" or just "identifier" for builtins.
type QualifiedIdent = String

-- ============================================================================
-- Section 3: Lambda Intermediate Representation (corresponds to lambda.ml)
-- ============================================================================

-- | Lambda IR - the intermediate representation input to the ZAM compiler.
-- 
-- This is a higher-level functional IR with:
-- * De Bruijn indices for variables (LVar 0 = innermost binding)
-- * First-class functions with lexical scoping
-- * Pattern matching via LCond and LSwitch
-- * Exception handling primitives
--
-- De Bruijn indices: Instead of names, variables are identified by how many
-- binding constructs (LLet, LFunction, etc.) one must traverse outward to
-- reach their definition. Index 0 is the most recent binding.
data Lambda
    = LVar Int                          -- ^ Variable reference by De Bruijn index
    | LConst StructConstant             -- ^ Constant value
    | LApply Lambda [Lambda]            -- ^ Function application: function and argument list
    | LFunction Lambda                  -- ^ Function abstraction (lambda)
    | LLet [Lambda] Lambda              -- ^ Let binding: list of bound expressions, body
    | LLetRec [(Lambda, Int)] Lambda    -- ^ Recursive let: (definition, size) pairs, body
    | LPrim Primitive [Lambda]          -- ^ Primitive operation with arguments
    | LCCall String Int [Lambda]        -- ^ C primitive call: name, arity, arguments
    | LCond Lambda [(AtomicConstant, Lambda)]  -- ^ Conditional on atomic constants
    | LSwitch Int Lambda [(ConstrTag, Lambda)] -- ^ Pattern match: size, scrutinee, branches
    | LStaticFail Int                   -- ^ Static exception failure: pop n environment entries
    | LStaticHandle Lambda Lambda       -- ^ Static exception handler: body, handler
    | LHandle Lambda Lambda             -- ^ Dynamic exception handler: body, handler
    | LIfThenElse Lambda Lambda Lambda  -- ^ If-then-else: condition, then-branch, else-branch
    | LSequence Lambda Lambda           -- ^ Sequential composition: effect; result
    | LWhile Lambda Lambda              -- ^ While loop: condition, body
    | LFor Lambda Lambda Bool Lambda    -- ^ For loop: start, stop, up-flag, body
    | LShared Lambda (IORef Label)      -- ^ Shared code (common subexpression elimination)
    | LEvent Event Lambda               -- ^ Debug/profiling event annotation
    deriving (Show)

-- | Debug/profiling event markers.
-- Events can be inserted by the compiler to track execution.
data Event = Event
    { evKind :: EventKind    -- ^ Type of event (entry/exit)
    , evFile :: String       -- ^ Source file name
    , evChar :: Int          -- ^ Character position in source
    -- Note: evEnv and evPos omitted for simplicity
    } deriving (Show)

-- | Event kinds for execution tracing.
data EventKind
    = LBefore        -- ^ Entering an expression
    | LAfter Type    -- ^ Exiting an expression (with type info)
    deriving (Show)

-- | Simplified type representation.
type Type = String

-- | Label for code generation (jump targets).
type Label = Int

-- | Simulated IORef using State monad for the compiler.
-- In a real implementation, this would use actual mutable references.
type IORef = StateRef

-- | Simple reference implementation using an integer identifier.
data StateRef a = StateRef { unStateRef :: Int }

instance Show (StateRef a) where
    show (StateRef n) = "StateRef " ++ show n

-- ============================================================================
-- Section 4: ZAM Instructions (corresponds to instruct.ml)
-- ============================================================================

-- | ZAM (ZINC Abstract Machine) instructions.
--
-- The ZAM uses an accumulator-based architecture:
-- - Most operations work on the accumulator (accu)
-- - The stack is used for temporary values and function arguments
-- - The environment holds bound variables in frames
--
-- Instruction categories:
-- * Constants and globals: loading values
-- * Variable access: reading from environment/stack
-- * Function/closure: creating and calling functions
-- * Data construction: building heap blocks
-- * Primitives: arithmetic and comparisons
-- * Control flow: branches, switches, exception handling
-- * Debugging: event markers
data ZAMInstruction
    -- Constants and global variables
    = KQuote StructConstant           -- ^ Load constant into accumulator
    | KGetGlobal QualifiedIdent       -- ^ Load global variable into accumulator
    | KSetGlobal QualifiedIdent       -- ^ Store accumulator to global variable
    
    -- Variable access from environment
    | KAccess Int                     -- ^ Load environment[n] into accumulator
    
    -- Function and closure operations
    | KGrab                           -- ^ Capture argument from stack (for currying)
    | KPush                           -- ^ Push accumulator onto stack
    | KPushMark                       -- ^ Push application boundary marker
    | KLet                            -- ^ Create new environment frame with accumulator
    | KEndLet Int                     -- ^ Pop n environment frames
    | KApply                          -- ^ Apply accumulator (closure) to arguments on stack
    | KTermApply                      -- ^ Tail-call apply (no stack frame preservation)
    | KCheckSignals                   -- ^ Check for interrupts/gc
    | KReturn                         -- ^ Return from function (restore continuation)
    | KClosure Label                  -- ^ Create closure with code at label
    | KLetRec1 Label                  -- ^ Create single recursive closure
    
    -- Data construction
    | KMakeBlock ConstrTag Int        -- ^ Create heap block with tag and n fields from stack
    
    -- Primitive operations
    | KPrim Primitive                 -- ^ Execute primitive operation
    
    -- C primitive calls
    | KCCall String Int               -- ^ Call C primitive: name, arity
    
    -- Exception handling
    | KPushTrap Label                 -- ^ Push exception handler at label
    | KPopTrap                        -- ^ Pop exception handler
    
    -- Control flow
    | KLabel Label                    -- ^ Code label (jump target)
    | KBranch Label                   -- ^ Unconditional jump
    | KBranchIf Label                 -- ^ Jump if accumulator is true (non-zero)
    | KBranchIfNot Label              -- ^ Jump if accumulator is false (zero)
    | KStrictBranchIf Label           -- ^ Strict version (for optimization)
    | KStrictBranchIfNot Label        -- ^ Strict version (for optimization)
    | KTest BoolTest Label            -- ^ Test and jump if false
    | KBranchInterval Int Int Label Label  -- ^ Range check: lo, hi, lblIfInRange, lblIfOut
    | KSwitch (Vector Label)          -- ^ Jump table indexed by accumulator
    
    -- Debugging
    | KEvent Event                    -- ^ Debug/profiling event
    deriving (Show)

-- | A sequence of ZAM instructions.
type Code = [ZAMInstruction]

-- | A compiled ZAM phrase (compilation unit).
-- Contains initialization code and function definitions.
data ZAMPhrase = ZAMPhrase
    { kphRec :: Bool        -- ^ Whether this is a recursive let binding
    , kphInit :: Code       -- ^ Initialization code (to be executed)
    , kphFcts :: Code       -- ^ Function definitions (labels with code)
    } deriving (Show)

-- | Sentinel label value indicating "no label assigned yet".
noLabel :: Label
noLabel = -1

-- ============================================================================
-- Section 5: Compiler State (corresponds to back.ml global state)
-- ============================================================================

-- | State maintained during compilation.
-- The compiler uses a State monad to track:
-- * Label counter for generating unique labels
-- * Queue of functions still to compile (for nested functions)
-- * Shared code labels (for common subexpression elimination)
data CompileState = CompileState
    { labelCounter :: Int                    -- ^ Next available label number
    , stillToCompile :: [(Lambda, Label)]    -- ^ Functions waiting to be compiled
    , sharedLabels :: Map (IORef Label) Label  -- ^ Labels for shared code fragments
    } deriving (Show)

-- | Compiler monad: State transformer for compilation.
type CompileM = State CompileState

-- | Generate a fresh unique label.
newLabel :: CompileM Label
newLabel = do
    s <- get
    let lbl = labelCounter s + 1
    put s { labelCounter = lbl }
    return lbl

-- | Reset the label counter (used when starting a new compilation unit).
resetLabel :: CompileM ()
resetLabel = modify $ \s -> s { labelCounter = 0 }

-- | Add a function to the compilation queue.
-- When we encounter a function literal, we don't compile it immediately.
-- Instead, we queue it for later compilation and emit a reference.
pushToCompile :: Lambda -> Label -> CompileM ()
pushToCompile lam lbl = modify $ \s -> 
    s { stillToCompile = (lam, lbl) : stillToCompile s }

-- | Get the next function to compile from the queue.
-- Returns Nothing if the queue is empty.
popToCompile :: CompileM (Maybe (Lambda, Label))
popToCompile = do
    s <- get
    case stillToCompile s of
        [] -> return Nothing
        (x:xs) -> do
            put s { stillToCompile = xs }
            return (Just x)

-- | Clear the compilation queue.
clearToCompile :: CompileM ()
clearToCompile = modify $ \s -> s { stillToCompile = [] }

-- ============================================================================
-- Section 6: Core Compilation Functions (from back.ml)
-- ============================================================================

-- | Check if code is in a return position (for tail-call optimization).
-- Code is in return position if it ends with KReturn or only has
-- labels/events before KReturn.
--
-- Tail-call optimization allows a function call to reuse the current
-- stack frame instead of creating a new one, preventing stack overflow
-- in recursive functions.
isReturn :: Code -> Bool
isReturn (KReturn : _) = True
isReturn (KLabel _ : c) = isReturn c
isReturn (KEvent _ : c) = isReturn c
isReturn _ = False

-- | Ensure code has a label at the beginning.
-- If the code starts with KBranch or KLabel, use that label.
-- Otherwise, generate a new label and prepend it.
labelCode :: Code -> CompileM (Label, Code)
labelCode code@(KBranch _ : _) = do
    let KBranch lbl = head code
    return (lbl, code)
labelCode code@(KLabel lbl : _) = return (lbl, code)
labelCode code = do
    lbl <- newLabel
    return (lbl, KLabel lbl : code)

-- | Create a branch instruction to the given code.
-- If the code starts with KReturn or KBranch, use that directly.
-- Otherwise, generate a new label and emit a branch.
makeBranch :: Code -> CompileM (ZAMInstruction, Code)
makeBranch code@(KReturn : _) = return (KReturn, code)
makeBranch code@(KBranch _ : _) = 
    let (b@(KBranch _), rest) = (head code, tail code) in return (b, rest)
makeBranch code = do
    lbl <- newLabel
    return (KBranch lbl, KLabel lbl : code)

-- | Discard dead code until a label or global assignment.
-- Used after unconditional branches or returns to eliminate unreachable code.
discardDeadCode :: Code -> Code
discardDeadCode [] = []
discardDeadCode code@(KLabel _ : _) = code
discardDeadCode code@(KSetGlobal _ : _) = code
discardDeadCode (_ : rest) = discardDeadCode rest

-- | Add a switch instruction with optimization for single-target cases.
-- If all labels in the switch table are the same, emit a direct branch
-- instead of a switch instruction.
addSwitchTable :: Vector Label -> Code -> Code
addSwitchTable switchTable code =
    if V.all (== V.head switchTable) switchTable
    then case code of
        KLabel lbl : code1 | lbl == V.head switchTable -> code
        _ -> KBranch (V.head switchTable) : code
    else KSwitch switchTable : code

-- ============================================================================
-- Section 7: Expression Compilation (core function: compExpr)
-- ============================================================================

-- | Main expression compilation function.
--
-- Arguments:
--   * staticFail: label to jump to on pattern match failure
--   * Lambda: the expression to compile
--   * Code: continuation code (what to execute after this expression)
--
-- Returns: compiled instruction sequence
--
-- The compilation uses a continuation-passing style where each expression
-- compiler prepends instructions to the continuation code.
compExpr :: Label -> Lambda -> Code -> CompileM Code

-- Variable access: emit KAccess with De Bruijn index
compExpr staticFail (LVar n) code = 
    return $ KAccess n : code

-- Constant: emit KQuote, with optimization for redundant loads
compExpr staticFail (LConst cst) code =
    case code of
        (KQuote _ : _) -> return code  -- Constant folding: don't load twice
        (KGetGlobal _ : _) -> return code
        (KAccess _ : _) -> return code
        (KPushMark : _) -> return code
        _ -> return $ KQuote cst : code

-- Function application with tail-call optimization
compExpr staticFail (LApply body args) code = do
    if isReturn code
    then do
        -- Tail position: use KTermApply for tail-call optimization
        bodyCode <- compExpr staticFail body (KTermApply : discardDeadCode code)
        argsCode <- compExpList args (KPush : bodyCode)
        return argsCode
    else do
        -- Non-tail position: regular call with stack frame
        bodyCode <- compExpr staticFail body (KApply : code)
        argsCode <- compExpList args (KPush : bodyCode)
        return $ KPushMark : argsCode

-- Function abstraction (lambda)
-- In tail position: compile with KGrab to capture argument
-- Otherwise: create a closure with KClosure
compExpr staticFail (LFunction body) code = do
    if isReturn code
    then do
        -- Tail position: function returns directly
        bodyCode <- compExpr staticFail body code
        return $ KGrab : bodyCode
    else do
        -- Non-tail: create a closure pointing to the function code
        lbl <- newLabel
        pushToCompile body lbl
        return $ KClosure lbl : code

-- Let binding (multi-parameter)
-- Compiles each bound expression in order, creating KLet bindings,
-- then compiles the body with appropriate environment extensions.
compExpr staticFail (LLet args body) code = do
    let code1 = if isReturn code then code else KEndLet (length args) : code
    let n = length args
    let go [] = compExpr staticFail body code1
        go (exp:rest) = do
            restCode <- go rest
            -- Adjust variable indices: RHS expressions should not see the
            -- current let binding as active yet (it hasn't been pushed).
            -- Only count up to n KLets (for this let's args), not all
            -- subsequent nested lets.
            let adjustedExp = adjustVars n exp (KLet : restCode)
            compExpr staticFail adjustedExp (KLet : restCode)
    go args

-- Single recursive let binding
-- Uses the DUMMY; LET; CLOSURE; UPDATE sequence to create a self-referential closure.
-- The PDummy creates an uninitialized heap block, which is then updated
-- after the closure is created to point to itself.
compExpr staticFail (LLetRec [(LFunction f, _)] body) code = do
    let code1 = if isReturn code then code else KEndLet 1 : code
    lbl <- newLabel
    pushToCompile f lbl
    bodyCode <- compExpr staticFail body code1
    -- Correct order: DUMMY creates placeholder -> LET binds to environment -> 
    -- CLOSURE creates closure -> UPDATE updates placeholder
    return $ KPrim (PDummy 1) : KLet : KClosure lbl : KPush : KAccess 0 : KPrim PUpdate : bodyCode

-- Multiple recursive let bindings
-- Creates dummy placeholders for all bindings first, then updates them
-- with the actual closures.
compExpr staticFail (LLetRec args body) code = do
    let size = length args
    let code1 = if isReturn code then code else KEndLet size : code
    let go i [] = compExpr staticFail body code1
        go i ((exp, sz):rest) = do
            restCode <- go (i-1) rest
            compExpr staticFail exp (
                KPush : KAccess i : KPrim PUpdate : restCode)
    initCode <- go (size-1) args
    -- Create dummy and let for each recursive binding
    let addDummy (e, sz) c = KPrim (PDummy sz) : KLet : c
    return $ foldr addDummy initCode args

-- Global variable get
compExpr staticFail (LPrim (PGetGlobal qualid) []) code =
    return $ KGetGlobal qualid : code

-- Global variable set
compExpr staticFail (LPrim (PSetGlobal qualid) [exp]) code = do
    expCode <- compExpr staticFail exp (KSetGlobal qualid : code)
    return expCode

-- Block construction
compExpr staticFail (LPrim (PMakeBlock tag n) explist) code = do
    listCode <- compExpList explist (KMakeBlock tag (length explist) : code)
    return listCode

-- Logical NOT with branch optimization
-- If followed by a branch, invert the branch instead of emitting NOT
compExpr staticFail (LPrim PNot [exp]) code =
    case code of
        KBranchIf lbl : code' -> 
            compExpr staticFail exp (KBranchIfNot lbl : code')
        KBranchIfNot lbl : code' ->
            compExpr staticFail exp (KBranchIf lbl : code')
        _ -> 
            compExpr staticFail exp (KPrim PNot : code)

-- Short-circuit AND (&&)
-- If exp1 is false, jump to false branch without evaluating exp2
compExpr staticFail (LPrim PSequand [exp1, exp2]) code =
    case code of
        KBranch lbl : _ -> do
            exp2Code <- compExpr staticFail exp2 code
            compExpr staticFail exp1 (KStrictBranchIfNot lbl : exp2Code)
        KBranchIfNot lbl : _ -> do
            exp2Code <- compExpr staticFail exp2 code
            compExpr staticFail exp1 (KBranchIfNot lbl : exp2Code)
        KBranchIf lbl : code' -> do
            (lbl1, code1) <- labelCode code'
            exp2Code <- compExpr staticFail exp2 (KBranchIf lbl : code1)
            compExpr staticFail exp1 (KBranchIfNot lbl1 : exp2Code)
        _ -> do
            lbl <- newLabel
            exp2Code <- compExpr staticFail exp2 (KLabel lbl : code)
            compExpr staticFail exp1 (KStrictBranchIfNot lbl : exp2Code)

-- Short-circuit OR (||)
-- If exp1 is true, jump to true branch without evaluating exp2
compExpr staticFail (LPrim PSequor [exp1, exp2]) code =
    case code of
        KBranch lbl : _ -> do
            exp2Code <- compExpr staticFail exp2 code
            compExpr staticFail exp1 (KStrictBranchIf lbl : exp2Code)
        KBranchIf lbl : _ -> do
            exp2Code <- compExpr staticFail exp2 code
            compExpr staticFail exp1 (KBranchIf lbl : exp2Code)
        KBranchIfNot lbl : code' -> do
            (lbl1, code1) <- labelCode code'
            exp2Code <- compExpr staticFail exp2 (KBranchIfNot lbl : code1)
            compExpr staticFail exp1 (KBranchIf lbl1 : exp2Code)
        _ -> do
            lbl <- newLabel
            exp2Code <- compExpr staticFail exp2 (KLabel lbl : code)
            compExpr staticFail exp1 (KStrictBranchIf lbl : exp2Code)

-- Integer comparison with branch optimization
-- When the result is immediately used for branching, emit a test instruction
-- instead of computing a boolean value.
compExpr staticFail (LPrim (PIntComp tst) explist) code =
    case code of
        KBranchIf lbl : code' ->
            compExpList explist (KTest (PIntTest tst) lbl : code')
        KBranchIfNot lbl : code' ->
            compExpList explist (KTest (PIntTest (invertPrimTest tst)) lbl : code')
        _ ->
            compExpList explist (KPrim (PIntComp tst) : code)

-- Float comparison with branch optimization
compExpr staticFail (LPrim (PFloatComp tst) explist) code =
    case code of
        KBranchIf lbl : code' ->
            compExpList explist (KTest (PFloatTest tst) lbl : code')
        KBranchIfNot lbl : code' ->
            compExpList explist (KTest (PFloatTest (invertPrimTest tst)) lbl : code')
        _ ->
            compExpList explist (KPrim (PFloatComp tst) : code)

-- Exception raising
compExpr staticFail (LPrim PRaise explist) code = do
    listCode <- compExpList explist (KPrim PRaise : discardDeadCode code)
    return listCode

-- Other primitives (fallback case)
compExpr staticFail (LPrim p explist) code = do
    listCode <- compExpList explist (KPrim p : code)
    return listCode

-- C primitive call
-- C_CALLn expects: accu = first arg, asp[0..] = remaining args in order
compExpr staticFail (LCCall name arity explist) code = do
    listCode <- compExpListCCall explist (KCCall name arity : code)
    return listCode

-- Static exception handling (optimized pattern matching)
-- If handler is LStaticFail 0 (re-raise), skip the handler entirely
compExpr staticFail (LStaticHandle body (LStaticFail 0)) code =
    compExpr staticFail body code
compExpr staticFail (LStaticHandle body handler) code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    handlerCode <- compExpr staticFail handler code1
    bodyCode <- compExpr lbl2 body (branch1 : KLabel lbl2 : handlerCode)
    return bodyCode

-- Static failure (pattern match failure)
-- Jump to the failure continuation, popping environment frames if needed
compExpr staticFail (LStaticFail n) code = do
    let c = KBranch staticFail : discardDeadCode code
    return $ if n == 0 then c else KEndLet n : c

-- Dynamic exception handling
-- Sets up exception trap and handles any raised exceptions
compExpr staticFail (LHandle body handler) code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    let code2 = if isReturn code1 then code1 else KEndLet 1 : code1
    handlerCode <- compExpr staticFail handler code2
    bodyCode <- compExpr staticFail body (
        KPopTrap : branch1 : KLabel lbl2 : handlerCode)
    return $ KPushTrap lbl2 : bodyCode

-- If-then-else with condition normalization
-- Converts non-boolean conditions (integers) to boolean comparisons
compExpr staticFail (LIfThenElse cond ifso ifnot) code =
    -- If the condition is an integer (not already a boolean/test),
    -- we need to convert it to a boolean by comparing with 0
    let cond' = case cond of
            LConst (SCAtom (ACInt n)) -> 
                -- Convert integer constant to comparison
                LPrim (PIntComp PTNoteq) [cond, LConst (SCAtom (ACInt 0))]
            LVar _ -> 
                -- Convert variable to comparison  
                LPrim (PIntComp PTNoteq) [cond, LConst (SCAtom (ACInt 0))]
            LPrim (PIntComp _) _ -> cond  -- Already a comparison
            LPrim (PFloatComp _) _ -> cond  -- Already a comparison
            LPrim (PStringComp _) _ -> cond  -- Already a comparison
            _ -> cond  -- Other cases
    in compTest2 staticFail cond' ifso ifnot code

-- Sequential composition: evaluate exp1 for effects, then exp2 for value
compExpr staticFail (LSequence exp1 exp2) code = do
    c2 <- compExpr staticFail exp2 code
    c1 <- compExpr staticFail exp1 c2
    return c1

-- While loop compilation
-- Creates a loop with branch back to condition check
compExpr staticFail (LWhile cond body) code = do
    lbl1 <- newLabel
    lbl2 <- newLabel
    condCode <- compExpr staticFail cond (
        KBranchIf lbl2 : KQuote (SCAtom (ACInt 0)) : code)
    bodyCode <- compExpr staticFail body (KLabel lbl1 : KCheckSignals : condCode)
    return $ KBranch lbl1 : KLabel lbl2 : KCheckSignals : bodyCode

-- For loop compilation
-- Compiles to: let i = ref start in while (condition) do body; incr i
compExpr staticFail (LFor start stop upFlag body) code = do
    lblEnd <- newLabel
    lblLoop <- newLabel
    let testOp = if upFlag then PTGe else PTLe
        incOp = if upFlag then PIncr else PDecr
    -- Build code from inside out
    bodyCode <- compExpr staticFail body (
        KEndLet 1 :
        KAccess 1 : KPrim incOp :
        KBranch lblLoop :
        KLabel lblEnd : KEndLet 3 :
        KQuote (SCAtom (ACInt 0)) : code)
    let loopCode = KLabel lblLoop : KCheckSignals :
                   KAccess 1 : KPrim (PField 0) : KLet :
                   KPush : KAccess 1 :
                   KTest (PIntTest testOp) lblEnd :
                   bodyCode
    stopCode <- compExpr staticFail stop (KLet : loopCode)
    startCode <- compExpr staticFail start (
        KMakeBlock (ConstrRegular 0 1) 1 : KLet : stopCode)
    return startCode

-- Pattern matching on constants (cond)
-- Uses decision tree for integers/chars, sequential tests for others
compExpr staticFail (LCond arg casel) code = do
    let isIntCase ((ACInt _, _) : _) = True
        isIntCase ((ACChar _, _) : _) = True
        isIntCase _ = False
    
    if isIntCase casel
    then do
        let tree = compileNBranch intOfAtom casel
        decisionCode <- compDecision staticFail tree code
        argCode <- compExpr staticFail arg decisionCode
        return argCode
    else do
        let tests = map (\(cst, act) -> (testForAtom cst, act)) casel
        testsCode <- compTests staticFail tests code
        argCode <- compExpr staticFail arg testsCode
        return argCode

-- Pattern matching on constructors (switch)
-- Optimized cases for common patterns
compExpr staticFail (LSwitch 1 arg [(tag, exp)]) code =
    -- Single branch optimization: just compile the expression
    compExpr staticFail exp code
compExpr staticFail (LSwitch 2 arg [(ConstrRegular 0 _, exp0)]) code = do
    exp0Code <- compExpr staticFail exp0 code
    compExpr staticFail arg (KBranchIf staticFail : exp0Code)
compExpr staticFail (LSwitch 2 arg [(ConstrRegular 1 _, exp1)]) code = do
    exp1Code <- compExpr staticFail exp1 code
    compExpr staticFail arg (KBranchIfNot staticFail : exp1Code)
compExpr staticFail (LSwitch 2 arg casel@[(ConstrRegular 0 _, _), (ConstrRegular 1 _, _)]) code =
    compTest2 staticFail arg (lookupTag (ConstrRegular 1 0) casel) (lookupTag (ConstrRegular 0 0) casel) code
    where lookupTag t cs = case filter ((==t) . fst) cs of [(_, e)] -> e
compExpr staticFail (LSwitch size arg casel) code = do
    -- Full switch implementation
    let code1 = if any isExtensible casel 
                then compTests staticFail (map (\(t, a) -> (PNoteqTagTest t, a)) casel) code
                else do
                    switchCode <- compDirectSwitch size casel code
                    compExpr staticFail arg (KPrim PTagOf : switchCode)
    code1
  where
    isExtensible (ConstrExtensible _ _, _) = True
    isExtensible _ = False

-- Shared code (common subexpression elimination)
compExpr staticFail (LShared expr ref) code = do
    -- Simplified: omit IORef handling, compile directly
    lbl <- newLabel
    exprCode <- compExpr staticFail expr code
    return $ KLabel lbl : exprCode

-- Debug event markers
compExpr staticFail (LEvent event expr) code =
    case evKind event of
        LBefore -> do
            exprCode <- compExpr staticFail expr code
            return $ KEvent event : exprCode
        LAfter _ -> 
            if isReturn code
            then compExpr staticFail expr code  -- Don't break tail call optimization
            else compExpr staticFail expr (KEvent event : code)

-- Fallback for unsupported expressions
compExpr staticFail expr code = error $ "Unsupported expression: " ++ show expr

-- ============================================================================
-- Section 8: Helper Compilation Functions
-- ============================================================================

-- | Compile a list of expressions for multi-argument primitives/applications.
-- Compiles expressions right-to-left, pushing each result onto the stack.
compExpList :: [Lambda] -> Code -> CompileM Code
compExpList [] code = return code
compExpList [exp] code = compExpr noLabel exp code
compExpList (exp:rest) code = do
    expCode <- compExpr noLabel exp code
    restCode <- compExpList rest (KPush : expCode)
    return restCode

-- | Compile expressions for C primitive calls.
-- 
-- C_CALLn expects: accu = first arg, asp[0..] = remaining args in order
-- 
-- IMPORTANT: compExpr PREPENDS instructions to the code list!
-- So if we want [A, B, C, code], we need to compile C, then B, then A
--
-- For C_CALL2 [arg1, arg2]:
--   We want: KQuote arg2, KPush, KAccess arg1, KCCall ..., code
--   Since compExpr prepends:
--     - Compile arg1 with continuation (KPush : KQuote arg2 : code) -> KAccess arg1 : KPush : KQuote arg2 : code
--     - Wait, that gives wrong order too!
--
-- Let me think again:
--   compExpr arg code = return (instr ++ code)
--   So compExpr arg1 (compExpr arg2 code) = instr1 ++ (instr2 ++ code) = instr1 ++ instr2 ++ code
--   We want: arg2_instr, PUSH, arg1_instr, code
--   So: compExpr arg2 (KPush : arg1_instr ++ code)? No, arg1_instr is not known yet.
--
-- Solution: Build the code manually since we know the exact instructions
compExpListCCall :: [Lambda] -> Code -> CompileM Code
compExpListCCall [] code = return code
compExpListCCall [exp] code = compExpr noLabel exp code
compExpListCCall args code = do
    -- C_CALLn expects: accu = first arg, asp[0..] = remaining args in order
    -- We compile args in reverse order, interleaving PUSH:
    -- argN_code, PUSH, arg{N-1}_code, PUSH, ..., arg2_code, PUSH, arg1_code, KCCall, code
    -- Note: adjustVars is already applied by LLet compilation, so we don't apply it again here
    argInstrs <- mapM compileArg (reverse args)
    return $ interleavePush argInstrs ++ code
  where
    compileArg (LConst sc) = return [KQuote sc]
    compileArg (LVar n) = return [KAccess n]
    compileArg e = do
        -- For complex expressions, compile them normally
        c <- compExpr noLabel e []
        return c
    
    -- Interleave PUSH between argument instruction sequences
    -- First arg has no PUSH before it, rest have PUSH
    interleavePush [] = []
    interleavePush [is] = is
    interleavePush (is:rest) = is ++ [KPush] ++ interleavePush rest

-- | Count KLet instructions in the continuation.
-- These represent pending bindings that haven't been applied yet.
countPendingLets :: Code -> Int
countPendingLets [] = 0
countPendingLets (KLet : rest) = 1 + countPendingLets rest
countPendingLets (_ : rest) = countPendingLets rest

-- | Adjust variable indices in an expression based on pending lets.
-- 
-- When compiling inside a let-binding that hasn't been pushed to the
-- environment yet, variable references need to be adjusted because
-- the De Bruijn indices count from the *current* environment top.
--
-- Only counts up to maxPending KLets, so that nested lets don't over-adjust.
adjustVars :: Int -> Lambda -> Code -> Lambda
adjustVars maxPending exp code =
    let pending = min maxPending (countPendingLets code)
    in if pending == 0 then exp else adjust pending exp
  where
    adjust :: Int -> Lambda -> Lambda
    adjust p (LVar n) = LVar (max 0 (n - p))
    adjust _ e@(LConst _) = e
    adjust p (LApply f args) = LApply (adjust p f) (map (adjust p) args)
    -- Don't recurse into binding constructs - their variables have local scope
    adjust _ e@(LFunction _) = e
    adjust _ e@(LLet _ _) = e
    adjust _ e@(LLetRec _ _) = e
    adjust p (LPrim prim args) = LPrim prim (map (adjust p) args)
    adjust p (LCCall name arity args) = LCCall name arity (map (adjust p) args)
    adjust p (LCond arg cases) = LCond (adjust p arg) (map (\(c, e) -> (c, adjust p e)) cases)
    adjust p (LSwitch size arg cases) = LSwitch size (adjust p arg) (map (\(t, e) -> (t, adjust p e)) cases)
    adjust _ e@(LStaticFail _) = e
    adjust p (LStaticHandle body handler) = LStaticHandle (adjust p body) (adjust p handler)
    adjust p (LHandle body handler) = LHandle (adjust p body) (adjust p handler)
    adjust p (LIfThenElse cond t f) = LIfThenElse (adjust p cond) (adjust p t) (adjust p f)
    adjust p (LSequence e1 e2) = LSequence (adjust p e1) (adjust p e2)
    adjust p (LWhile cond body) = LWhile (adjust p cond) (adjust p body)
    adjust p (LFor start stop up body) = LFor (adjust p start) (adjust p stop) up (adjust p body)
    adjust _ e@(LShared _ _) = e
    adjust _ e@(LEvent _ _) = e

-- | Compile a two-way branch (if-then-else).
-- Generates efficient code with shared continuation.
compTest2 :: Label -> Lambda -> Lambda -> Lambda -> Code -> CompileM Code
compTest2 staticFail cond ifso ifnot code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    ifnotCode <- compExpr staticFail ifnot code1
    ifsoCode <- compExpr staticFail ifso (branch1 : KLabel lbl2 : ifnotCode)
    condCode <- compExpr staticFail cond (KBranchIfNot lbl2 : ifsoCode)
    return condCode

-- | Compile a sequence of tests for pattern matching.
-- Each test has a corresponding expression to evaluate if the test passes.
-- If all tests fail, control falls through to the failure continuation.
compTests :: Label -> [(BoolTest, Lambda)] -> Code -> CompileM Code
compTests staticFail casel code = do
    (branch1, code1) <- makeBranch code
    let comp [] = error "compTests: empty"
        comp [(test, exp)] = do
            c <- compExpr noLabel exp code1
            return $ KTest test staticFail : c
        comp ((test, exp):rest) = do
            lbl <- newLabel
            restCode <- comp rest
            expCode <- compExpr noLabel exp (branch1 : KLabel lbl : restCode)
            return $ KTest test lbl : expCode
    comp casel

-- | Compile a direct switch (jump table) for constructor pattern matching.
-- Simplified implementation - full version would build proper jump tables.
compDirectSwitch :: Int -> [(ConstrTag, Lambda)] -> Code -> CompileM Code
compDirectSwitch size casel code = do
    (branch1, code1) <- makeBranch code
    let switchTable = V.replicate size noLabel
    let compCase [] = error "compDirectSwitch: empty"
        compCase [(tag, exp)] = do
            let (lbl, code2) = undefined  -- Would use labelCode here
            -- Simplified: omit full implementation
            return code2
        compCase ((tag, exp):rest) = do
            -- Recursively process cases
            compCase rest
    -- Simplified version
    return code

-- ============================================================================
-- Section 9: Decision Tree Compilation (for integer/character pattern matching)
-- ============================================================================

-- | Decision tree for efficient multi-way branching.
-- Represents a binary search over intervals of case values.
data DecisionTree
    = DTFail                                    -- ^ No matching case (failure)
    | DTInterval DecisionTree Decision DecisionTree  -- ^ Left subtree, current interval, right subtree

-- | A decision interval represents a dense range of case values.
-- Cases within an interval use a jump table; intervals are searched via binary search.
data Decision = Decision
    { low :: Int           -- ^ Lower bound of this interval (inclusive)
    , act :: Vector Lambda -- ^ Actions for each value in the interval
    , high :: Int          -- ^ Upper bound of this interval (inclusive)
    } deriving (Show)

-- | Build a decision tree for N-way branching.
-- 
-- The algorithm:
-- 1. Sort cases by their key values
-- 2. Partition into "dense" intervals where values are close together
-- 3. Build a balanced binary search tree over these intervals
--
-- Dense intervals allow jump tables (fast), while sparse gaps use binary search.
compileNBranch :: (AtomicConstant -> Int) -> [(AtomicConstant, Lambda)] -> DecisionTree
compileNBranch intOfKey casel = 
    let cases = sortBy (\(k1, _) (k2, _) -> compare (intOfKey k1) (intOfKey k2)) casel
        keyv = V.fromList $ map (intOfKey . fst) cases
        actv = V.fromList $ map snd cases
        n = V.length keyv
        
        -- Extract actions for a range of keys
        extractAct start stop = 
            V.generate (keyv V.! stop - keyv V.! start + 1) $ \i ->
                actv V.! (start + i)
        
        -- Partition into dense intervals
        -- An interval is "dense" if the range of values isn't too much larger
        -- than the number of cases (controlled by the 4x heuristic)
        partition start 
            | start >= n = []
            | otherwise = 
                let stop = findStop start (n-1)
                    dec = Decision
                        { low = keyv V.! start
                        , act = extractAct start stop
                        , high = keyv V.! stop
                        }
                in dec : partition (stop + 1)
        
        -- Find the end of a dense interval starting at 'start'
        findStop start stop 
            | stop <= start = start
            | keyv V.! stop - keyv V.! start > 4 * (stop - start) = findStop start (stop - 1)
            | otherwise = stop
        
        part = V.fromList $ partition 0
        
        -- Build balanced binary search tree over intervals
        makeTree start stop
            | start > stop = DTFail
            | otherwise = 
                let mid = (start + stop) `div` 2
                in DTInterval (makeTree start (mid-1)) (part V.! mid) (makeTree (mid+1) stop)
    in makeTree 0 (V.length part - 1)

-- | Compile a decision tree to ZAM code.
-- Generates binary search over intervals with jump tables within each interval.
compDecision :: Label -> DecisionTree -> Code -> CompileM Code
compDecision staticFail tree code = do
    (branch1, code1) <- makeBranch code
    let compDec DTFail c = 
            return $ KBranch staticFail : discardDeadCode c
        compDec (DTInterval left dec right) c = do
            let (lblRight, codeRight) = case right of
                    DTFail -> (staticFail, c)
                    _ -> undefined  -- Would use labelCode here
            let (lblLeft, codeLeft) = case left of
                    DTFail -> (staticFail, codeRight)
                    _ -> undefined
            -- Simplified: omit full implementation
            return $ KBranchInterval (low dec) (high dec) lblLeft lblRight : c
    compDec tree code1

-- ============================================================================
-- Section 10: Top-Level Compilation Functions
-- ============================================================================

-- | Compile all queued functions.
-- This is called after compiling the main expression to process any
-- nested function definitions that were queued.
compileRest :: Code -> CompileM Code
compileRest code = do
    m <- popToCompile
    case m of
        Nothing -> return code
        Just (exp, lbl) -> do
            -- Compile function body with KReturn context
            expCode <- compExpr noLabel exp (KReturn : code)
            -- Always add KGrab - function entry point must consume its argument
            let funcCode = KGrab : expCode
            restCode <- compileRest (KLabel lbl : funcCode)
            return restCode

-- | Compile a Lambda expression to a ZAM phrase.
-- This is the main entry point for compilation.
--
-- Arguments:
--   * recFlag: whether this is a recursive let binding
--   * expr: the Lambda expression to compile
--
-- Returns: a ZAMPhrase containing initialization code and function definitions
compileLambda :: Bool -> Lambda -> CompileM ZAMPhrase
compileLambda recFlag expr = do
    clearToCompile
    resetLabel
    initCode <- compExpr noLabel expr []
    functionCode <- compileRest []
    return $ ZAMPhrase
        { kphRec = recFlag
        , kphInit = initCode
        , kphFcts = functionCode
        }

-- ============================================================================
-- Section 11: Examples and Testing
-- ============================================================================

-- | Example 1: let x = 1 in x + 2
-- Demonstrates basic let binding and arithmetic
example1 :: Lambda
example1 = LLet [LConst (SCAtom (ACInt 1))] $
    LPrim PAddInt [LVar 0, LConst (SCAtom (ACInt 2))]

-- | Example 2: if true then 1 else 2
-- Demonstrates conditional compilation
example2 :: Lambda
example2 = LIfThenElse (LConst (SCAtom (ACInt 1))) 
    (LConst (SCAtom (ACInt 1)))
    (LConst (SCAtom (ACInt 2)))

-- | Example 3: Factorial function (5!)
-- Demonstrates recursive functions and pattern matching
factorial :: Lambda
factorial = LLetRec 
    [(LFunction (LIfThenElse 
        (LPrim (PIntComp PTLe) [LVar 0, LConst (SCAtom (ACInt 0))])
        (LConst (SCAtom (ACInt 1)))
        (LPrim PMulInt [LVar 0, LApply (LVar 1) [LPrim PSubInt [LVar 0, LConst (SCAtom (ACInt 1))]]])
    ), 1)]
    (LApply (LVar 0) [LConst (SCAtom (ACInt 5))])

-- | Run a compilation action with initial state.
runCompile :: CompileM a -> a
runCompile m = evalState m (CompileState 0 [] M.empty)

-- | Test compilation of a single expression.
testCompile :: Lambda -> ZAMPhrase
testCompile lam = runCompile $ compileLambda False lam

-- | Main function for testing compilation examples.
main :: IO ()
main = do
    putStrLn "Example 1 (let x = 1 in x + 2):"
    print $ testCompile example1
    
    putStrLn "\nExample 2 (if true then 1 else 2):"
    print $ testCompile example2
