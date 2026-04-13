-- ZAM Interpreter Core
-- State transitions for the ZINC Abstract Machine

{-# OPTIONS --guardedness --sized-types #-}

module ZAM.Interpreter where

open import Data.Nat using (ℕ; zero; suc; _+_; _∸_; _<_; _≤_)
open import Data.Integer using (ℤ; 0ℤ; _+_; _-_; _*_)
open import Data.Bool using (Bool; true; false; not; if_then_else_)
open import Data.Unit using (⊤; tt)
open import Data.Empty using (⊥)
open import Data.Maybe using (Maybe; just; nothing; _>>=_; is-just; from-just)
open import Data.List using (List; []; _∷_; length; _++_; take; drop; replicate)
open import Data.Word64 using (Word64)
open import Data.Product using (_×_; _,_; ∃; ∃-syntax)
open import Data.Sum using (_⊎_; inj₁; inj₂)
open import Data.String using (String)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym; trans)
open import Relation.Nullary using (Dec; yes; no)

open import ZAM.Values
  using (Value; Addr; Block; Header; Closure; Color; mkValue; mkAddr; mkBlock; mkHeader'; mkClosure'
       ; raw; unAddr; hWosize; hColor; hTag; bHeader; bFields; cCode; cEnv; valLong; longVal; isInt; isBlock; markValue)
open import ZAM.Stack
  using (Stack; empty; _▷_; push; pop; peek; size; toList; fromList; StackError; popMaybe; peekMaybe)
open import ZAM.Heap
  using (Heap; emptyHeap; heapLookup; heapAlloc; heapStore; heapStoreField; heapStoreClosureEnv
       ; makeClosure; decodeClosure; nextAddr)

-- ============================================================================
-- Hardware-level types (postulated for GHC extraction)
-- ============================================================================

postulate
  Word8 : Set
  CodeAddr : Set
  codeAddrZero : CodeAddr
  codeAddrFromℤ : ℤ → CodeAddr
  eqWord8 : Word8 → Word8 → Bool
  ltWord8 : Word8 → Word8 → Bool
  addCodeAddr : CodeAddr → ℤ → CodeAddr

{-# COMPILE GHC codeAddrZero = 0 #-}
{-# COMPILE GHC codeAddrFromℤ = fromIntegral #-}

{-# COMPILE GHC Word8 = type Data.Word.Word8 #-}
{-# COMPILE GHC CodeAddr = type Int #-}
{-# COMPILE GHC eqWord8 = \ x y -> x == y #-}
{-# COMPILE GHC ltWord8 = \ x y -> x < y #-}
{-# COMPILE GHC addCodeAddr = \ pc offset -> pc + fromIntegral offset #-}

-- ============================================================================
-- Error Type
-- ============================================================================

data Error : Set where
  InvalidOpcode   : Word8 → Error
  StackErr        : StackError → Error
  HeapErr         : String → Error
  InvalidPC       : CodeAddr → Error
  StepLimit       : Error
  NotImplemented  : String → Error

{-# COMPILE GHC Error = data Error (InvalidOpcode | StackErr | HeapErr | InvalidPC | StepLimit | NotImplemented) #-}

postulate
  showWord8 : Word8 → String
  showCodeAddr : CodeAddr → String
  appendString : String → String → String

{-# COMPILE GHC showWord8 = show #-}
{-# COMPILE GHC showCodeAddr = show #-}
{-# COMPILE GHC appendString = (++) #-}

-- ============================================================================
-- Frame Types (for return stack)
-- ============================================================================

record ReturnFrame : Set where
  constructor mkReturnFrame
  field
    rfPc        : CodeAddr
    rfEnv       : List Value
    rfCacheSize : ℕ

open ReturnFrame public

{-# COMPILE GHC ReturnFrame = data ReturnFrame (ReturnFrame) #-}

record TrapFrame : Set where
  constructor mkTrapFrame
  field
    tfPc        : CodeAddr
    tfEnv       : List Value
    tfCacheSize : ℕ
    tfAsp       : ℕ
    tfTp        : ℕ

open TrapFrame public

{-# COMPILE GHC TrapFrame = data TrapFrame (TrapFrame) #-}

data Frame : Set where
  FReturn : ReturnFrame → Frame
  FTrap   : TrapFrame → Frame

{-# COMPILE GHC Frame = data Frame (FReturn | FTrap) #-}

-- ============================================================================
-- Bytecode Buffer (simplified as list for now)
-- ============================================================================

Bytecode : Set
Bytecode = List Word8

-- Postulated functions for bytecode access
postulate
  fetchByte' : CodeAddr → Bytecode → Maybe (Word8 × CodeAddr)
  fetchShort' : CodeAddr → Bytecode → Maybe (ℤ × CodeAddr)
  codeSize : Bytecode → ℕ

{-# COMPILE GHC Bytecode = type [Data.Word.Word8] #-}
{-# COMPILE GHC fetchByte' = 
  \ pc code -> 
    if pc >= 0 && pc < length code 
    then Just (code !! pc, pc + 1) 
    else Nothing 
  #-}
{-# COMPILE GHC fetchShort' = 
  \ pc code ->
    if pc >= 0 && pc + 1 < length code
    then let lo = fromIntegral (code !! pc)
             hi = fromIntegral (code !! (pc + 1))
         in Just (lo + (hi `shiftL` 8), pc + 2)
    else Nothing
  #-}
{-# COMPILE GHC codeSize = length #-}

-- ============================================================================
-- ZAM State
-- ============================================================================

postulate
  ArgStack : Set
  RetStack : Set

{-# COMPILE GHC ArgStack = type [Value] #-}
{-# COMPILE GHC RetStack = type [Frame] #-}

record State : Set where
  constructor mkState
  field
    -- Registers
    pc        : CodeAddr
    accu      : Value
    asp       : ArgStack       -- Argument stack
    rsp       : RetStack       -- Return stack
    env       : List Value     -- Environment (cache + heap)
    cacheSize : ℕ
    tp        : Maybe ℕ        -- Trap frame pointer
    
    -- Memory
    heap      : Heap
    globals   : List Value
    code      : Bytecode       -- Bytecode being executed
    
    -- Metadata
    stepCount : ℕ

open State public

{-# COMPILE GHC State = data State (State) #-}

-- | Initial state
initialState : Bytecode → State
initialState bytecode = mkState
  codeAddrZero       -- pc
  (valLong 0ℤ)       -- accu
  empty              -- asp
  empty              -- rsp
  []                 -- env
  0                  -- cacheSize
  nothing            -- tp
  emptyHeap          -- heap
  (replicate 32 (valLong 0ℤ))  -- globals
  bytecode           -- code
  0                  -- stepCount

{-# COMPILE GHC initialState = 
  \ bytecode ->
    State 0 (valLong 0) ZAM.Stack.Empty ZAM.Stack.Empty [] 0 
            Nothing ZAM.Heap.emptyHeap (replicate 32 (valLong 0)) bytecode 0
  #-}

-- ============================================================================
-- Result Type: Either Error or State
-- ============================================================================

Result : Set → Set
Result A = Error ⊎ A

pattern ok x = inj₂ x
pattern err e = inj₁ e

-- ============================================================================
-- Memory Access Helpers
-- ============================================================================

-- | Read a byte from code at current PC
-- Returns the byte and advances PC
fetchByte : State → Result (Word8 × State)
fetchByte s with fetchByte' (pc s) (code s)
... | nothing = err (InvalidPC (pc s))
... | just (b , newPc) = ok (b , mkState newPc (accu s) (asp s) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC fetchByte = 
  \ s -> 
    let pc = ZAM.Interpreter.pc s
        code = ZAM.Interpreter.code s
    in if pc >= 0 && pc < length code
       then Right (code !! pc, s { ZAM.Interpreter.pc = pc + 1 })
       else Left (InvalidPC pc)
  #-}

-- | Read a 16-bit signed short from code at current PC
fetchShort : State → Result (ℤ × State)
fetchShort s with fetchShort' (pc s) (code s)
... | nothing = err (InvalidPC (pc s))
... | just (w , newPc) = ok (w , mkState newPc (accu s) (asp s) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC fetchShort = 
  \ s ->
    let pc = ZAM.Interpreter.pc s
        code = ZAM.Interpreter.code s
    in if pc >= 0 && pc + 1 < length code
       then let lo = fromIntegral (code !! pc)
                hi = fromIntegral (code !! (pc + 1))
            in Right (lo + (hi `shiftL` 8), s { ZAM.Interpreter.pc = pc + 2 })
       else Left (InvalidPC pc)
  #-}

-- | Get value from environment at index n
getEnv : ℕ → List Value → Maybe Value
getEnv n [] = nothing
getEnv zero (x ∷ _) = just x
getEnv (suc n) (_ ∷ xs) = getEnv n xs

{-# COMPILE GHC getEnv = 
  \ n env -> if n < length env then Just (env !! n) else Nothing
  #-}

-- | Set value in environment at index n
setEnv : ℕ → Value → List Value → List Value
setEnv n v [] = []
setEnv zero v (_ ∷ xs) = v ∷ xs
setEnv (suc n) v (x ∷ xs) = x ∷ setEnv n v xs

{-# COMPILE GHC setEnv = 
  \ n v env -> take n env ++ [v] ++ drop (n + 1) env
  #-}

postulate
  natFromℤ : ℤ → ℕ

{-# COMPILE GHC natFromℤ = fromIntegral #-}

-- | Decode a closure value to get code address and environment
-- Handles both block pointers (heap-allocated) and raw code addresses
decodeClosure' : Value → Heap → Maybe (CodeAddr × List Value)
decodeClosure' val heap with isInt val
... | true  = just (codeAddrFromℤ (longVal val) , [])  -- Raw code address
... | false with heapLookup heap (mkAddr (natFromℤ (longVal val)))
...   | nothing    = nothing
...   | just block = 
      let (code , env) = decodeClosure block
      in just (codeAddrFromℤ (Data.Integer.+ code) , env)

{-# COMPILE GHC decodeClosure' = 
  \ val heap ->
    if ZAM.Values.isInt val
    then Just (ZAM.Values.longVal val, [])
    else
      let addr = ZAM.Values.mkAddr (ZAM.Values.longVal val)
      in case ZAM.Heap.heapLookup heap addr of
        Nothing -> Nothing
        Just block -> Just (ZAM.Heap.decodeClosure block)
  #-}

-- ============================================================================
-- Core Instruction Implementations
-- ============================================================================

postulate
  word64FromByte : Word8 → Word64
  word64Fromℤ : ℤ → Word64

{-# COMPILE GHC word64FromByte = fromIntegral #-}
{-# COMPILE GHC word64Fromℤ = fromIntegral #-}

-- CONSTBYTE: load raw byte into accu
execConstByte : State → Result State
execConstByte s with fetchByte s
... | err e = err e
... | ok (b , s') =
  ok (mkState (pc s') (mkValue (word64FromByte b)) (asp s') (rsp s') (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))

{-# COMPILE GHC execConstByte = 
  \ s -> 
    case fetchByte s of
      Left e -> Left e
      Right (b, s') -> Right (s' { ZAM.Interpreter.accu = ZAM.Values.mkValue (fromIntegral b) })
  #-}

-- CONSTSHORT: load raw 16-bit value into accu
execConstShort : State → Result State
execConstShort s with fetchShort s
... | err e = err e
... | ok (w , s') =
  ok (mkState (pc s') (mkValue (word64Fromℤ w)) (asp s') (rsp s') (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))

{-# COMPILE GHC execConstShort = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (w, s') -> Right (s' { ZAM.Interpreter.accu = ZAM.Values.mkValue (fromIntegral w) })
  #-}

postulate
  lit : String → String
  showNat : ℕ → String

-- ACCESS n: load variable at index n
execAccess : ℕ → State → Result State
execAccess n s with getEnv n (env s)
... | nothing   = err (HeapErr (appendString (lit "Env index ") (showNat n)))
... | just val  = ok (mkState (pc s) val (asp s) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC lit = id #-}
{-# COMPILE GHC showNat = show #-}
{-# COMPILE GHC execAccess = 
  \ n s ->
    let env = ZAM.Interpreter.env s
    in if n < length env
       then Right (s { ZAM.Interpreter.accu = env !! n })
       else Left (HeapErr ("Env index " ++ show n))
  #-}

-- ACC0-ACC5: fast path for common access patterns
execAcc0 : State → Result State
execAcc0 = execAccess 0

execAcc1 : State → Result State
execAcc1 = execAccess 1

execAcc2 : State → Result State
execAcc2 = execAccess 2

execAcc3 : State → Result State
execAcc3 = execAccess 3

execAcc4 : State → Result State
execAcc4 = execAccess 4

execAcc5 : State → Result State
execAcc5 = execAccess 5

{-# COMPILE GHC execAcc0 = execAccess 0 #-}
{-# COMPILE GHC execAcc1 = execAccess 1 #-}
{-# COMPILE GHC execAcc2 = execAccess 2 #-}
{-# COMPILE GHC execAcc3 = execAccess 3 #-}
{-# COMPILE GHC execAcc4 = execAccess 4 #-}
{-# COMPILE GHC execAcc5 = execAccess 5 #-}

-- PUSH: push accumulator to argument stack
execPush : State → Result State
execPush s =
  ok (mkState (pc s) (accu s) (push (accu s) (asp s)) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execPush = 
  \ s -> Right (s { ZAM.Interpreter.asp = ZAM.Stack.push (ZAM.Interpreter.accu s) (ZAM.Interpreter.asp s) })
  #-}

-- PUSHMARK: push MARK sentinel to argument stack
execPushMark : State → Result State
execPushMark s =
  ok (mkState (pc s) (accu s) (push markValue (asp s)) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execPushMark = 
  \ s -> Right (s { ZAM.Interpreter.asp = ZAM.Stack.push ZAM.Values.markValue (ZAM.Interpreter.asp s) })
  #-}

-- LET: push accumulator to environment
execLet : State → Result State
execLet s =
  ok (mkState (pc s) (accu s) (asp s) (rsp s) (accu s ∷ env s) (suc (cacheSize s)) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execLet = 
  \ s -> Right (s { 
    ZAM.Interpreter.env = ZAM.Interpreter.accu s : ZAM.Interpreter.env s,
    ZAM.Interpreter.cacheSize = ZAM.Interpreter.cacheSize s + 1
  })
  #-}

-- ENDLET n: pop n values from environment
execEndLet : ℕ → State → Result State
execEndLet n s =
  ok (mkState (pc s) (accu s) (asp s) (rsp s) (drop n (env s)) (cacheSize s ∸ n) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execEndLet = 
  \ n s -> Right (s {
    ZAM.Interpreter.env = drop n (ZAM.Interpreter.env s),
    ZAM.Interpreter.cacheSize = max 0 (ZAM.Interpreter.cacheSize s - n)
  })
  #-}

-- APPLY: function application
execApply : State → Result State
execApply s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (arg , asp'') =
    let retFrame = FReturn (mkReturnFrame (pc s) (env s) (cacheSize s))
    in ok (mkState 0 (accu s) asp'' (push retFrame (rsp s)) (arg ∷ []) 1 (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execApply = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (arg, asp') ->
        let retFrame = FReturn (ReturnFrame (ZAM.Interpreter.pc s) (ZAM.Interpreter.env s) (ZAM.Interpreter.cacheSize s))
        in Right (s {
          ZAM.Interpreter.pc = 0,
          ZAM.Interpreter.env = arg : [],
          ZAM.Interpreter.cacheSize = 1,
          ZAM.Interpreter.rsp = ZAM.Stack.push retFrame (ZAM.Interpreter.rsp s),
          ZAM.Interpreter.asp = asp'
        })
  #-}

-- APPTERM: tail call
execAppTerm : State → Result State
execAppTerm s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (arg , asp') =
    ok (mkState 0 (accu s) asp' (rsp s) (arg ∷ []) 1 (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execAppTerm = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (arg, asp') ->
        Right (s {
          ZAM.Interpreter.pc = 0,
          ZAM.Interpreter.env = arg : [],
          ZAM.Interpreter.cacheSize = 1,
          ZAM.Interpreter.asp = asp'
        })
  #-}

-- RETURN: return from function
execReturn : State → Result State
execReturn s with popMaybe (rsp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (FReturn rf , rsp') =
    ok (mkState (rfPc rf) (accu s) (asp s) rsp' (rfEnv rf) (rfCacheSize rf) (tp s) (heap s) (globals s) (code s) (stepCount s))
... | just (FTrap _ , _) =
    err (StackErr ZAM.Stack.StackUnderflow)

{-# COMPILE GHC execReturn = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.rsp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (FReturn rf, rsp') ->
        Right (s {
          ZAM.Interpreter.pc = rfPc rf,
          ZAM.Interpreter.env = rfEnv rf,
          ZAM.Interpreter.cacheSize = rfCacheSize rf,
          ZAM.Interpreter.rsp = rsp'
        })
      Just (FTrap _, _) -> Left (StackErr ZAM.Stack.StackUnderflow)
  #-}

postulate
  _==_ : Value → Value → Bool

-- GRAB: grab argument from stack or create partial application
execGrab : State → Result State
execGrab s with peekMaybe 0 (asp s)
-- Stack is empty or has MARK: create partial application
... | nothing = ok s  -- Simplified: in full version, create closure
... | just v with v == markValue
-- MARK found: partial application (simplified - just return)
...   | true = ok s
-- Argument found: pop to environment
...   | false with popMaybe (asp s)
...     | nothing = err (StackErr ZAM.Stack.StackUnderflow)  -- Should not happen
...     | just (arg , asp') =
        ok (mkState (pc s) (accu s) asp' (rsp s) (arg ∷ env s) (suc (cacheSize s)) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC _==_ = \ x y -> ZAM.Values.raw x == ZAM.Values.raw y #-}
{-# COMPILE GHC execGrab = 
  \ s ->
    case ZAM.Stack.peekMaybe 0 (ZAM.Interpreter.asp s) of
      Nothing -> Right s  -- Empty stack
      Just v -> 
        if ZAM.Values.raw v == 0  -- MARK value
        then Right s  -- Partial application
        else case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
          Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
          Just (arg, asp') ->
            Right (s {
              ZAM.Interpreter.asp = asp',
              ZAM.Interpreter.env = arg : ZAM.Interpreter.env s,
              ZAM.Interpreter.cacheSize = ZAM.Interpreter.cacheSize s + 1
            })
  #-}

postulate
  splitAt : ℕ → List Value → List Value × List Value
  subCodeAddr : CodeAddr → ℕ → CodeAddr

-- CLOSURE: create closure
execClosure : State → Result State
execClosure s with fetchShort s
... | err e = err e
... | ok (offset , s') =
  let targetAddr = subCodeAddr (addCodeAddr (pc s') offset) 2  -- PC already advanced by fetchShort
      (cacheValues , restEnv) = splitAt (cacheSize s') (env s')
      (closureVal , heap') = makeClosure (heap s') targetAddr (cacheValues ++ restEnv)
  in ok (mkState (pc s') closureVal (asp s') (rsp s') (env s') (cacheSize s') (tp s') heap' (globals s') (code s') (stepCount s'))

{-# COMPILE GHC splitAt = \ n xs -> splitAt n xs #-}
{-# COMPILE GHC addCodeAddr = \ pc offset -> pc + fromIntegral offset #-}
{-# COMPILE GHC subCodeAddr = \ pc n -> pc - fromIntegral n #-}
{-# COMPILE GHC execClosure = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (offset, s') ->
        let targetAddr = ZAM.Interpreter.pc s' + fromIntegral offset - 2
            env = ZAM.Interpreter.env s'
            cacheSize = ZAM.Interpreter.cacheSize s'
            (cacheValues, restEnv) = splitAt cacheSize env
            (closureVal, heap') = ZAM.Heap.makeClosure (ZAM.Interpreter.heap s') targetAddr (cacheValues ++ restEnv)
        in Right (s' { 
          ZAM.Interpreter.accu = closureVal,
          ZAM.Interpreter.heap = heap'
        })
  #-}

-- BRANCH: unconditional jump
execBranch : State → Result State
execBranch s with fetchShort s
... | err e = err e
... | ok (offset , s') =
  let newPc = subCodeAddr (addCodeAddr (pc s') offset) 2
  in ok (mkState newPc (accu s') (asp s') (rsp s') (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))

{-# COMPILE GHC execBranch = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (offset, s') ->
        let newPc = ZAM.Interpreter.pc s' + fromIntegral offset - 2
        in Right (s' { ZAM.Interpreter.pc = newPc })
  #-}

postulate
  _/=_ : ℤ → ℤ → Bool

-- BRANCHIF: conditional jump (if non-zero)
execBranchIf : State → Result State
execBranchIf s with fetchShort s
... | err e = err e
... | ok (offset , s') =
  let taken = longVal (accu s') /= 0ℤ
      newPc = if taken then subCodeAddr (addCodeAddr (pc s') offset) 2 else pc s'
  in ok (mkState newPc (accu s') (asp s') (rsp s') (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))

{-# COMPILE GHC _/=_ = \ x y -> x /= y #-}
{-# COMPILE GHC execBranchIf = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (offset, s') ->
        let taken = ZAM.Values.longVal (ZAM.Interpreter.accu s') /= 0
            newPc = if taken then ZAM.Interpreter.pc s' + fromIntegral offset - 2 else ZAM.Interpreter.pc s'
        in Right (s' { ZAM.Interpreter.pc = newPc })
  #-}

postulate
  _==_ℤ : ℤ → ℤ → Bool

-- BRANCHIFNOT: conditional jump (if zero)
execBranchIfNot : State → Result State
execBranchIfNot s with fetchShort s
... | err e = err e
... | ok (offset , s') =
  let taken = longVal (accu s') == 0ℤ
      newPc = if taken then subCodeAddr (addCodeAddr (pc s') offset) 2 else pc s'
  in ok (mkState newPc (accu s') (asp s') (rsp s') (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))

{-# COMPILE GHC _==_ℤ = \ x y -> x == y #-}
{-# COMPILE GHC execBranchIfNot = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (offset, s') ->
        let taken = ZAM.Values.longVal (ZAM.Interpreter.accu s') == 0
            newPc = if taken then ZAM.Interpreter.pc s' + fromIntegral offset - 2 else ZAM.Interpreter.pc s'
        in Right (s' { ZAM.Interpreter.pc = newPc })
  #-}

-- STOP: halt execution
execStop : State → Result State
execStop s = ok s

{-# COMPILE GHC execStop = \ s -> Right s #-}

-- ============================================================================
-- Arithmetic Operations
-- ============================================================================

execAddInt : State → Result State
execAddInt s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let result = valLong (Data.Integer._+_ (longVal (accu s)) (longVal y))
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execAddInt = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            result = ZAM.Values.valLong (ZAM.Values.longVal x + ZAM.Values.longVal y)
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

execSubInt : State → Result State
execSubInt s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let result = valLong (Data.Integer._-_ (longVal (accu s)) (longVal y))
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execSubInt = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            result = ZAM.Values.valLong (ZAM.Values.longVal x - ZAM.Values.longVal y)
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

execMulInt : State → Result State
execMulInt s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let result = valLong (Data.Integer._*_ (longVal (accu s)) (longVal y))
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execMulInt = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            result = ZAM.Values.valLong (ZAM.Values.longVal x * ZAM.Values.longVal y)
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

-- ============================================================================
-- Comparison Operations
-- ============================================================================

postulate
  ==Value : Value → Value → Bool

execEq : State → Result State
execEq s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let result = if (accu s) ==Value y then valLong 1 else valLong 0
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC ==Value = \ x y -> ZAM.Values.raw x == ZAM.Values.raw y #-}
{-# COMPILE GHC execEq = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            result = if ZAM.Values.raw x == ZAM.Values.raw y then valLong 1 else valLong 0
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

postulate
  _<ℤ_ : ℤ → ℤ → Bool

execLtInt : State → Result State
execLtInt s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let result = if longVal (accu s) <ℤ longVal y then valLong 1 else valLong 0
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC _<ℤ_ = \ x y -> x < y #-}
{-# COMPILE GHC execLtInt = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            result = if ZAM.Values.longVal x < ZAM.Values.longVal y then valLong 1 else valLong 0
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

postulate
  _>ℤ_ : ℤ → ℤ → Bool

execGtInt : State → Result State
execGtInt s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (y , asp') =
    let cmpY = if isBlock y then valLong 0 else y
        result = if longVal (accu s) >ℤ longVal cmpY then valLong 1 else valLong 0
    in ok (mkState (pc s) result asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC _>ℤ_ = \ x y -> x > y #-}
{-# COMPILE GHC execGtInt = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (y, asp') ->
        let x = ZAM.Interpreter.accu s
            cmpY = if ZAM.Values.isBlock y then valLong 0 else y
            result = if ZAM.Values.longVal x > ZAM.Values.longVal cmpY then valLong 1 else valLong 0
        in Right (s { ZAM.Interpreter.accu = result, ZAM.Interpreter.asp = asp' })
  #-}

-- ============================================================================
-- MAKEBLOCK Operations
-- ============================================================================

-- MAKEBLOCK: create block with n elements
execMakeBlock : State → Result State
execMakeBlock s with fetchShort s
... | err e = err e
... | ok (size , s1) with fetchByte s1
...   | err e = err e
...   | ok (tag , s2) =
      ok (mkState (pc s2) (valLong 0) (asp s2) (rsp s2) (env s2) (cacheSize s2) (tp s2) (heap s2) (globals s2) (code s2) (stepCount s2))

{-# COMPILE GHC execMakeBlock = 
  \ s ->
    case fetchShort s of
      Left e -> Left e
      Right (size, s1) ->
        case fetchByte s1 of
          Left e -> Left e
          Right (tag, s2) ->
            Right (s2 { ZAM.Interpreter.accu = valLong 0 })
  #-}

-- MAKEBLOCK1: create block with 1 element
execMakeBlock1 : State → Result State
execMakeBlock1 s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (elem , asp') =
    ok (mkState (pc s) elem asp' (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execMakeBlock1 = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (elem, asp') ->
        Right (s { ZAM.Interpreter.accu = elem, ZAM.Interpreter.asp = asp' })
  #-}

-- MAKEBLOCK2: create block with 2 elements
execMakeBlock2 : State → Result State
execMakeBlock2 s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (e1 , asp1) with popMaybe asp1
...   | nothing = err (StackErr ZAM.Stack.StackUnderflow)
...   | just (e2 , asp2) =
      ok (mkState (pc s) e1 asp2 (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execMakeBlock2 = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (e1, asp1) ->
        case ZAM.Stack.popMaybe asp1 of
          Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
          Just (e2, asp2) ->
            Right (s { ZAM.Interpreter.accu = e1, ZAM.Interpreter.asp = asp2 })
  #-}

-- MAKEBLOCK3: create block with 3 elements
execMakeBlock3 : State → Result State
execMakeBlock3 s with popMaybe (asp s)
... | nothing = err (StackErr ZAM.Stack.StackUnderflow)
... | just (_ , asp1) with popMaybe asp1
...   | nothing = err (StackErr ZAM.Stack.StackUnderflow)
...   | just (_ , asp2) with popMaybe asp2
...     | nothing = err (StackErr ZAM.Stack.StackUnderflow)
...     | just (e3 , asp3) =
        ok (mkState (pc s) e3 asp3 (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))

{-# COMPILE GHC execMakeBlock3 = 
  \ s ->
    case ZAM.Stack.popMaybe (ZAM.Interpreter.asp s) of
      Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
      Just (_, asp1) ->
        case ZAM.Stack.popMaybe asp1 of
          Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
          Just (_, asp2) ->
            case ZAM.Stack.popMaybe asp2 of
              Nothing -> Left (StackErr ZAM.Stack.StackUnderflow)
              Just (e3, asp3) ->
                Right (s { ZAM.Interpreter.accu = e3, ZAM.Interpreter.asp = asp3 })
  #-}

-- ============================================================================
-- C Primitive Calls (Simplified stubs)
-- ============================================================================

execCCall1 : State → Result State
execCCall1 s = ok s

execCCall2 : State → Result State
execCCall2 s = ok s

execCCall3 : State → Result State
execCCall3 s = ok s

execCCallN : State → Result State
execCCallN s = ok s

{-# COMPILE GHC execCCall1 = \ s -> Right s #-}
{-# COMPILE GHC execCCall2 = \ s -> Right s #-}
{-# COMPILE GHC execCCall3 = \ s -> Right s #-}
{-# COMPILE GHC execCCallN = \ s -> Right s #-}

-- ============================================================================
-- Float Operations (Stubs)
-- ============================================================================

execFloatOp : State → Result State
execFloatOp s = ok s

execIntOfFloat : State → Result State
execIntOfFloat s = ok s

execFloatComp : State → Result State
execFloatComp s = ok s

{-# COMPILE GHC execFloatOp = \ s -> Right s #-}
{-# COMPILE GHC execIntOfFloat = \ s -> Right s #-}
{-# COMPILE GHC execFloatComp = \ s -> Right s #-}

postulate
  word8-0 : Word8
  word8-1 : Word8
  word8-2 : Word8
  word8-3 : Word8
  word8-4 : Word8
  word8-5 : Word8
  word8-6 : Word8
  word8-7 : Word8
  word8-8 : Word8
  word8-9 : Word8
  word8-10 : Word8
  word8-11 : Word8
  word8-12 : Word8
  word8-13 : Word8
  word8-14 : Word8
  word8-15 : Word8
  word8-16 : Word8
  word8-18 : Word8
  word8-19 : Word8
  word8-20 : Word8
  word8-21 : Word8
  word8-22 : Word8
  word8-23 : Word8
  word8-24 : Word8
  word8-25 : Word8
  word8-26 : Word8
  word8-27 : Word8
  word8-28 : Word8
  word8-30 : Word8
  word8-31 : Word8
  word8-32 : Word8
  word8-33 : Word8
  word8-34 : Word8
  word8-35 : Word8
  word8-36 : Word8
  word8-58 : Word8
  word8-60 : Word8
  word8-61 : Word8
  word8-62 : Word8
  word8-63 : Word8
  word8-64 : Word8
  word8-65 : Word8
  word8-66 : Word8
  word8-67 : Word8
  word8-68 : Word8
  word8-69 : Word8
  word8-73 : Word8
  word8-75 : Word8
  word8-82 : Word8
  word8-83 : Word8
  word8-84 : Word8
  word8-85 : Word8
  word8-86 : Word8
  word8-93 : Word8
  word8-94 : Word8
  word8-95 : Word8
  word8-96 : Word8
  word8-97 : Word8
  word8-98 : Word8
  word8-101 : Word8
  word8-102 : Word8
  word8-103 : Word8

{-# COMPILE GHC word8-0 = 0 #-}
{-# COMPILE GHC word8-1 = 1 #-}
{-# COMPILE GHC word8-2 = 2 #-}
{-# COMPILE GHC word8-3 = 3 #-}
{-# COMPILE GHC word8-4 = 4 #-}
{-# COMPILE GHC word8-5 = 5 #-}
{-# COMPILE GHC word8-6 = 6 #-}
{-# COMPILE GHC word8-7 = 7 #-}
{-# COMPILE GHC word8-8 = 8 #-}
{-# COMPILE GHC word8-9 = 9 #-}
{-# COMPILE GHC word8-10 = 10 #-}
{-# COMPILE GHC word8-11 = 11 #-}
{-# COMPILE GHC word8-12 = 12 #-}
{-# COMPILE GHC word8-13 = 13 #-}
{-# COMPILE GHC word8-14 = 14 #-}
{-# COMPILE GHC word8-15 = 15 #-}
{-# COMPILE GHC word8-16 = 16 #-}
{-# COMPILE GHC word8-18 = 18 #-}
{-# COMPILE GHC word8-19 = 19 #-}
{-# COMPILE GHC word8-20 = 20 #-}
{-# COMPILE GHC word8-21 = 21 #-}
{-# COMPILE GHC word8-22 = 22 #-}
{-# COMPILE GHC word8-23 = 23 #-}
{-# COMPILE GHC word8-24 = 24 #-}
{-# COMPILE GHC word8-25 = 25 #-}
{-# COMPILE GHC word8-26 = 26 #-}
{-# COMPILE GHC word8-27 = 27 #-}
{-# COMPILE GHC word8-28 = 28 #-}
{-# COMPILE GHC word8-30 = 30 #-}
{-# COMPILE GHC word8-31 = 31 #-}
{-# COMPILE GHC word8-32 = 32 #-}
{-# COMPILE GHC word8-33 = 33 #-}
{-# COMPILE GHC word8-34 = 34 #-}
{-# COMPILE GHC word8-35 = 35 #-}
{-# COMPILE GHC word8-36 = 36 #-}
{-# COMPILE GHC word8-58 = 58 #-}
{-# COMPILE GHC word8-60 = 60 #-}
{-# COMPILE GHC word8-61 = 61 #-}
{-# COMPILE GHC word8-62 = 62 #-}
{-# COMPILE GHC word8-63 = 63 #-}
{-# COMPILE GHC word8-64 = 64 #-}
{-# COMPILE GHC word8-65 = 65 #-}
{-# COMPILE GHC word8-66 = 66 #-}
{-# COMPILE GHC word8-67 = 67 #-}
{-# COMPILE GHC word8-68 = 68 #-}
{-# COMPILE GHC word8-69 = 69 #-}
{-# COMPILE GHC word8-73 = 73 #-}
{-# COMPILE GHC word8-75 = 75 #-}
{-# COMPILE GHC word8-82 = 82 #-}
{-# COMPILE GHC word8-83 = 83 #-}
{-# COMPILE GHC word8-84 = 84 #-}
{-# COMPILE GHC word8-85 = 85 #-}
{-# COMPILE GHC word8-86 = 86 #-}
{-# COMPILE GHC word8-93 = 93 #-}
{-# COMPILE GHC word8-94 = 94 #-}
{-# COMPILE GHC word8-95 = 95 #-}
{-# COMPILE GHC word8-96 = 96 #-}
{-# COMPILE GHC word8-97 = 97 #-}
{-# COMPILE GHC word8-98 = 98 #-}
{-# COMPILE GHC word8-101 = 101 #-}
{-# COMPILE GHC word8-102 = 102 #-}
{-# COMPILE GHC word8-103 = 103 #-}

-- | Execute instruction by opcode
execute : Word8 → State → Result State
execute opcode s =
  if eqWord8 opcode word8-0   then execConstByte s
  else if eqWord8 opcode word8-1   then execConstShort s
  else if eqWord8 opcode word8-30  then execAccess 0 s  -- Would read n from code
  else if eqWord8 opcode word8-31  then execAcc0 s
  else if eqWord8 opcode word8-32  then execAcc1 s
  else if eqWord8 opcode word8-33  then execAcc2 s
  else if eqWord8 opcode word8-34  then execAcc3 s
  else if eqWord8 opcode word8-35  then execAcc4 s
  else if eqWord8 opcode word8-36  then execAcc5 s
  else if eqWord8 opcode word8-73  then execPush s
  else if eqWord8 opcode word8-75  then execPushMark s
  else if eqWord8 opcode word8-64  then execLet s
  else if eqWord8 opcode word8-68  then execEndLet 1 s  -- Would read n from code
  else if eqWord8 opcode word8-69  then execEndLet 1 s
  else if eqWord8 opcode word8-60  then execApply s
  else if eqWord8 opcode word8-62  then execAppTerm s
  else if eqWord8 opcode word8-61  then execReturn s
  else if eqWord8 opcode word8-63  then execGrab s
  else if eqWord8 opcode word8-4   then execClosure s
  else if eqWord8 opcode word8-6   then execBranch s
  else if eqWord8 opcode word8-7   then execBranchIf s
  else if eqWord8 opcode word8-8   then execBranchIfNot s
  else if eqWord8 opcode word8-9   then execBranchIfNot s  -- POPBRANCHIFNOT
  else if eqWord8 opcode word8-11  then execBranchIf s     -- BRANCHIFEQ
  else if eqWord8 opcode word8-12  then execBranchIfNot s  -- BRANCHIFNEQ
  else if eqWord8 opcode word8-13  then execLtInt s        -- BRANCHIFLT
  else if eqWord8 opcode word8-14  then execGtInt s        -- BRANCHIFGT
  else if eqWord8 opcode word8-15  then execLtInt s        -- BRANCHIFLE
  else if eqWord8 opcode word8-16  then execGtInt s        -- BRANCHIFGE
  else if eqWord8 opcode word8-24  then execMakeBlock s
  else if eqWord8 opcode word8-25  then execMakeBlock1 s
  else if eqWord8 opcode word8-26  then execMakeBlock2 s
  else if eqWord8 opcode word8-27  then execMakeBlock3 s
  else if eqWord8 opcode word8-28  then ok s  -- MAKEBLOCK4 (stub)
  else if eqWord8 opcode word8-2   then ok s  -- GETGLOBAL (stub)
  else if eqWord8 opcode word8-3   then ok s  -- SETGLOBAL (stub)
  else if eqWord8 opcode word8-82  then execAddInt s
  else if eqWord8 opcode word8-83  then execSubInt s
  else if eqWord8 opcode word8-84  then execMulInt s
  else if eqWord8 opcode word8-85  then ok s  -- DIV (stub)
  else if eqWord8 opcode word8-86  then ok s  -- MOD (stub)
  else if eqWord8 opcode word8-93  then execEq s
  else if eqWord8 opcode word8-94  then ok s  -- NEQ (stub)
  else if eqWord8 opcode word8-95  then execLtInt s
  else if eqWord8 opcode word8-96  then execGtInt s
  else if eqWord8 opcode word8-97  then execLtInt s
  else if eqWord8 opcode word8-98  then execGtInt s
  else if eqWord8 opcode word8-58  then execStop s
  else if eqWord8 opcode word8-101 then execFloatOp s
  else if eqWord8 opcode word8-102 then execIntOfFloat s
  else if eqWord8 opcode word8-103 then execFloatComp s
  else if eqWord8 opcode word8-18  then execCCall1 s
  else if eqWord8 opcode word8-19  then execCCall2 s
  else if eqWord8 opcode word8-20  then execCCall3 s
  else if eqWord8 opcode word8-21  then execCCallN s
  else if eqWord8 opcode word8-22  then execCCallN s
  else if eqWord8 opcode word8-23  then execCCallN s
  else err (InvalidOpcode opcode)

{-# COMPILE GHC execute = 
  \ opcode s ->
    case opcode of
      0   -> execConstByte s
      1   -> execConstShort s
      30  -> execAccess 0 s
      31  -> execAcc0 s
      32  -> execAcc1 s
      33  -> execAcc2 s
      34  -> execAcc3 s
      35  -> execAcc4 s
      36  -> execAcc5 s
      73  -> execPush s
      75  -> execPushMark s
      64  -> execLet s
      68  -> execEndLet 1 s
      69  -> execEndLet 1 s
      60  -> execApply s
      62  -> execAppTerm s
      61  -> execReturn s
      63  -> execGrab s
      4   -> execClosure s
      6   -> execBranch s
      7   -> execBranchIf s
      8   -> execBranchIfNot s
      24  -> execMakeBlock s
      25  -> execMakeBlock1 s
      26  -> execMakeBlock2 s
      27  -> execMakeBlock3 s
      82  -> execAddInt s
      83  -> execSubInt s
      84  -> execMulInt s
      93  -> execEq s
      95  -> execLtInt s
      96  -> execGtInt s
      58  -> execStop s
      101 -> execFloatOp s
      102 -> execIntOfFloat s
      103 -> execFloatComp s
      18  -> execCCall1 s
      19  -> execCCall2 s
      20  -> execCCall3 s
      23  -> execCCallN s
      _   -> Left (InvalidOpcode opcode)
  #-}

-- ============================================================================
-- Step Function
-- ============================================================================

-- | Execute one instruction step
step : State → Result State
step s =
  let opcode = word8-0  -- Placeholder: would read from bytecode
  in execute opcode s

{-# COMPILE GHC step = 
  \ s -> step s
  #-}

-- ============================================================================
-- Fuel-based Execution (for totality)
-- ============================================================================

-- | Execute with fuel (guaranteed termination)
runWithFuel : ℕ → State → Result State
runWithFuel zero s = err StepLimit
runWithFuel (suc fuel) s with step s
... | err e = err e
... | ok s' = runWithFuel fuel s'

{-# COMPILE GHC runWithFuel = 
  \ fuel s -> 
    let go 0 _ = Left StepLimit
        go n s' = case step s' of
          Left e -> Left e
          Right s'' -> go (n - 1) s''
    in go fuel s
  #-}
