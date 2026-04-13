-- ZAM Interpreter Core - Extractable Version
-- Uses postulates with FOREIGN GHC for Haskell extraction

{-# OPTIONS --guardedness #-}

module ZAM.InterpreterExtractable where

open import Data.Nat using (ℕ; zero; suc; _+_; _∸_)
open import Data.Integer using (ℤ; 0ℤ)
open import Data.Bool using (Bool; true; false; not; if_then_else_)
open import Data.Unit using (⊤; tt)
open import Data.Empty using (⊥)
open import Data.Maybe using (Maybe; just; nothing)
open import Data.List using (List; []; _∷_; length; _++_; take; drop; replicate)
open import Data.Word64 using (Word64)
open import Data.Product using (_×_; _,_; ∃; ∃-syntax)
open import Data.Sum using (_⊎_; inj₁; inj₂)
open import Data.String using (String)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym; trans)
open import Relation.Nullary using (Dec; yes; no)

-- FFI imports for extraction
import Foreign.Haskell as FFI
open import Foreign.Haskell.Pair using (Pair; _,_)
open import Foreign.Haskell.Either using (Either; left; right)
open import Foreign.Haskell.Coerce

open import ZAM.Values
  using (Value; Addr; Block; Header; Closure; Color; mkValue; mkAddr; mkBlock; mkHeader'; mkClosure'
       ; raw; unAddr; hWosize; hColor; hTag; bHeader; bFields; cCode; cEnv; valLong; longVal; isInt; isBlock; markValue)

-- Heap is postulated for extraction
postulate
  Heap : Set
  emptyHeap : Heap
  
{-# COMPILE GHC Heap = type [(Addr, Block)] #-}
{-# COMPILE GHC emptyHeap = [] #-}

-- ============================================================================
-- Haskell Type Definitions (for GHC extraction)
-- ============================================================================

{-# FOREIGN GHC
  import qualified Data.Word
  import qualified Data.Int
  import qualified Data.Bits
  import Data.Maybe (Maybe(..))
  import qualified Data.Text
  -- Types from ZAM.Values
  import MAlonzo.Code.Z90ZAM.Values (Value(..), Addr(..), Block(..), Header(..), Closure(..), Color(..))
  
  -- Error types
  data StackError = StackUnderflow | StackOverflow | InvalidOffset
    deriving (Show)
  
  data Error = 
      InvalidOpcode Data.Word.Word8
    | StackErr StackError
    | HeapErr Data.Text.Text
    | InvalidPC Integer
    | StepLimit
    | NotImplemented Data.Text.Text
    deriving (Show)
  
  -- Frame types
  data ReturnFrame = ReturnFrame {
    rfPc :: Int,
    rfEnv :: [Value],
    rfCacheSize :: Integer
  } deriving (Show)
  
  data TrapFrame = TrapFrame {
    tfPc :: Integer,
    tfEnv :: [Value],
    tfCacheSize :: Integer,
    tfAsp :: Integer,
    tfTp :: Integer
  } deriving (Show)
  
  data Frame = FReturn ReturnFrame | FTrap TrapFrame
    deriving (Show)
  
  -- State record
  data State = State {
    zamPc :: Int,
    zamAccu :: Value,
    zamAsp :: [Value],
    zamRsp :: [Frame],
    zamEnv :: [Value],
    zamCacheSize :: Integer,
    zamTp :: Maybe Integer,
    zamHeap :: [(Addr, Block)],
    zamGlobals :: [Value],
    zamCode :: [Data.Word.Word8],
    zamStepCount :: Integer
  }
    deriving (Show)
  
  -- Smart constructor for initial state
  initialState' :: [Data.Word.Word8] -> State
  initialState' code = State {
    zamPc = 0,
    zamAccu = Value 1,
    zamAsp = [],
    zamRsp = [],
    zamEnv = [],
    zamCacheSize = 0,
    zamTp = Nothing,
    zamHeap = [],
    zamGlobals = replicate 32 (Value 1),
    zamCode = code,
    zamStepCount = 0
  }
  
  -- Helper: fetch a byte from code
  hsFetchByte :: State -> Maybe (Data.Word.Word8, State)
  hsFetchByte s = 
    let pc = zamPc s; code = zamCode s
    in if pc >= 0 && pc < length code
       then Just (code !! pc, s { zamPc = pc + 1 })
       else Nothing
  
  -- Helper: fetch a short from code
  hsFetchShort :: State -> Maybe (Integer, State)
  hsFetchShort s =
    let pc = zamPc s; code = zamCode s
    in if pc >= 0 && pc + 1 < length code
       then let lo = fromIntegral (code !! pc); hi = fromIntegral (code !! (pc + 1))
            in Just (lo + (hi * 256), s { zamPc = pc + 2 })
       else Nothing
  
  -- Helper: get environment value
  hsGetEnvValue :: Integer -> [Value] -> Maybe Value
  hsGetEnvValue n env = let n' = fromIntegral n; len = length env in if n' >= 0 && n' < len then Just (env !! n') else Nothing
  
  -- Helper: value conversions (for arithmetic)
  hsLongVal :: Value -> Data.Int.Int64
  hsLongVal (Value w) = fromIntegral (w `Data.Bits.shiftR` 1)
  
  hsValLong :: Data.Int.Int64 -> Value
  hsValLong n = Value (fromIntegral (n `Data.Bits.shiftL` 1) Data.Bits..|. 1)
  
  -- Helper: raw value
  hsRaw :: Value -> Data.Word.Word64
  hsRaw (Value w) = w
  
  -- Helper: check if value is a MARK
  hsIsMark :: Value -> Bool
  hsIsMark (Value w) = w == 0
  
  -- Instruction implementations
  hsExecConstByte :: State -> Either Error State
  hsExecConstByte s = case hsFetchByte s of { Nothing -> Left (HeapErr "fetchByte failed"); Just (b, s') -> Right (s' { zamAccu = Value (fromIntegral b) }) }
  
  hsExecConstShort :: State -> Either Error State
  hsExecConstShort s = case hsFetchShort s of { Nothing -> Left (HeapErr "fetchShort failed"); Just (w, s') -> Right (s' { zamAccu = Value (fromIntegral w) }) }
  
  hsExecAccess :: Integer -> State -> Either Error State
  hsExecAccess n s = case hsGetEnvValue n (zamEnv s) of { Nothing -> Left (HeapErr "env index out of bounds"); Just v -> Right (s { zamAccu = v }) }
  
  hsExecAcc0 :: State -> Either Error State
  hsExecAcc0 s = hsExecAccess 0 s
  
  hsExecAcc1 :: State -> Either Error State
  hsExecAcc1 s = hsExecAccess 1 s
  
  hsExecAcc2 :: State -> Either Error State
  hsExecAcc2 s = hsExecAccess 2 s
  
  hsExecAcc3 :: State -> Either Error State
  hsExecAcc3 s = hsExecAccess 3 s
  
  hsExecAcc4 :: State -> Either Error State
  hsExecAcc4 s = hsExecAccess 4 s
  
  hsExecAcc5 :: State -> Either Error State
  hsExecAcc5 s = hsExecAccess 5 s
  
  hsExecPush :: State -> Either Error State
  hsExecPush s = Right (s { zamAsp = zamAccu s : zamAsp s })
  
  hsExecPushMark :: State -> Either Error State
  hsExecPushMark s = Right (s { zamAsp = Value 0 : zamAsp s, zamTp = Just (fromIntegral (length (zamAsp s)) + 1) })
  
  hsExecLet :: State -> Either Error State
  hsExecLet s = case zamAsp s of { [] -> Left (StackErr StackUnderflow); (v:asp') -> Right (s { zamEnv = v : zamEnv s, zamCacheSize = zamCacheSize s + 1, zamAsp = asp' }) }
  
  hsExecEndLet :: Integer -> State -> Either Error State
  hsExecEndLet n s = let n' = fromIntegral n in Right (s { zamEnv = drop n' (zamEnv s), zamCacheSize = max 0 (zamCacheSize s - n') })
  
  hsExecApply :: State -> Either Error State
  hsExecApply s = case zamAsp s of { (arg:asp') -> Right (s { zamPc = 0, zamEnv = arg : [], zamCacheSize = 1, zamRsp = FReturn (ReturnFrame (zamPc s) (zamEnv s) (zamCacheSize s)) : zamRsp s, zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecAppTerm :: State -> Either Error State
  hsExecAppTerm s = case zamAsp s of { (arg:asp') -> Right (s { zamPc = 0, zamEnv = arg : [], zamCacheSize = 1, zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecReturn :: State -> Either Error State
  hsExecReturn s = case zamRsp s of { (FReturn rf : rsp') -> Right (s { zamPc = rfPc rf, zamEnv = rfEnv rf, zamCacheSize = rfCacheSize rf, zamRsp = rsp' }); _ -> Left (StackErr StackUnderflow) }
  
  hsExecGrab :: State -> Either Error State
  hsExecGrab s = case zamAsp s of { [] -> Right s; (v:_) | hsIsMark v -> Right s; (arg:asp') -> Right (s { zamAsp = asp', zamEnv = arg : zamEnv s, zamCacheSize = zamCacheSize s + 1 }) }
  
  hsExecStop :: State -> Either Error State
  hsExecStop s = Right s
  
  hsExecAddInt :: State -> Either Error State
  hsExecAddInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) + hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecSubInt :: State -> Either Error State
  hsExecSubInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) - hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecMulInt :: State -> Either Error State
  hsExecMulInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) * hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecEq :: State -> Either Error State
  hsExecEq s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsRaw (zamAccu s) == hsRaw y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecLtInt :: State -> Either Error State
  hsExecLtInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsLongVal (zamAccu s) < hsLongVal y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  hsExecGtInt :: State -> Either Error State
  hsExecGtInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsLongVal (zamAccu s) > hsLongVal y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }
  
  -- Main dispatcher
  hsExecute :: Data.Word.Word8 -> State -> Either Error State
  hsExecute op s = case op of {
    0   -> hsExecConstByte s;
    1   -> hsExecConstShort s;
    31  -> hsExecAcc0 s;
    32  -> hsExecAcc1 s;
    33  -> hsExecAcc2 s;
    34  -> hsExecAcc3 s;
    35  -> hsExecAcc4 s;
    36  -> hsExecAcc5 s;
    73  -> hsExecPush s;
    75  -> hsExecPushMark s;
    64  -> hsExecLet s;
    68  -> hsExecEndLet 1 s;
    69  -> hsExecEndLet 1 s;
    60  -> hsExecApply s;
    62  -> hsExecAppTerm s;
    61  -> hsExecReturn s;
    63  -> hsExecGrab s;
    82  -> hsExecAddInt s;
    83  -> hsExecSubInt s;
    84  -> hsExecMulInt s;
    93  -> hsExecEq s;
    95  -> hsExecLtInt s;
    96  -> hsExecGtInt s;
    58  -> hsExecStop s;
    _   -> Left (InvalidOpcode op) }
  
  -- Step function
  hsStep :: State -> Either Error State
  hsStep s = case hsFetchByte s of { Nothing -> Left (HeapErr "step: fetchByte failed"); Just (op, s') -> hsExecute op s' }
  
  -- Run with fuel
  hsRunWithFuel :: Integer -> State -> Either Error State
  hsRunWithFuel fuel s = let go 0 _ = Left StepLimit; go n s' = case hsStep s' of { Left e -> Left e; Right s'' -> go (n - 1) s'' } in go fuel s
  #-}

-- ============================================================================
-- Abstract Types
-- ============================================================================

postulate
  State : Set
  Frame : Set
  ReturnFrame : Set
  TrapFrame : Set
  
  -- Frame constructors
  FReturn : ReturnFrame → Frame
  FTrap : TrapFrame → Frame
  ArgStack : Set
  RetStack : Set
  Bytecode : Set
  Word8 : Set
  CodeAddr : Set
  Error : Set
  StackError : Set

{-# COMPILE GHC State = type State #-}
{-# COMPILE GHC Frame = type Frame #-}
{-# COMPILE GHC ReturnFrame = type ReturnFrame #-}
{-# COMPILE GHC TrapFrame = type TrapFrame #-}
-- Constructors defined in FOREIGN GHC block
{-# COMPILE GHC ArgStack = type [Value] #-}
{-# COMPILE GHC RetStack = type [Frame] #-}
{-# COMPILE GHC Bytecode = type [Data.Word.Word8] #-}
{-# COMPILE GHC Word8 = type Data.Word.Word8 #-}
{-# COMPILE GHC CodeAddr = type Int #-}
{-# COMPILE GHC Error = type Error #-}
{-# COMPILE GHC StackError = type StackError #-}

-- ============================================================================
-- Result Type
-- ============================================================================

Result : Set → Set
Result A = Either Error A

pattern ok x = right x
pattern err e = left e

{-# COMPILE GHC Result = type Either Error #-}

-- ============================================================================
-- State Getters and Setters
-- ============================================================================

postulate
  -- Getters
  getPc : State → CodeAddr
  getAccu : State → Value
  getAsp : State → ArgStack
  getRsp : State → RetStack
  getEnv : State → List Value
  getCacheSize : State → ℕ
  getTp : State → Maybe ℕ
  getHeap : State → Heap
  getGlobals : State → List Value
  getCode : State → Bytecode
  getStepCount : State → ℕ
  
  -- Setters
  setPc : CodeAddr → State → State
  setAccu : Value → State → State
  setAsp : ArgStack → State → State
  setRsp : RetStack → State → State
  setEnv : List Value → State → State
  setCacheSize : ℕ → State → State
  setTp : Maybe ℕ → State → State
  setHeap : Heap → State → State
  setGlobals : List Value → State → State
  setStepCount : ℕ → State → State
  
  -- Initial state
  initialState : Bytecode → State

{-# COMPILE GHC getPc = zamPc #-}
{-# COMPILE GHC getAccu = zamAccu #-}
{-# COMPILE GHC getAsp = zamAsp #-}
{-# COMPILE GHC getRsp = zamRsp #-}
{-# COMPILE GHC getEnv = zamEnv #-}
{-# COMPILE GHC getCacheSize = zamCacheSize #-}
{-# COMPILE GHC getTp = zamTp #-}
{-# COMPILE GHC getHeap = zamHeap #-}
{-# COMPILE GHC getGlobals = zamGlobals #-}
{-# COMPILE GHC getCode = zamCode #-}
{-# COMPILE GHC getStepCount = zamStepCount #-}

{-# COMPILE GHC setPc = \pc s -> s { zamPc = pc } #-}
{-# COMPILE GHC setAccu = \v s -> s { zamAccu = v } #-}
{-# COMPILE GHC setAsp = \xs s -> s { zamAsp = xs } #-}
{-# COMPILE GHC setRsp = \xs s -> s { zamRsp = xs } #-}
{-# COMPILE GHC setEnv = \env s -> s { zamEnv = env } #-}
{-# COMPILE GHC setCacheSize = \n s -> s { zamCacheSize = n } #-}
{-# COMPILE GHC setTp = \tp s -> s { zamTp = tp } #-}
{-# COMPILE GHC setHeap = \h s -> s { zamHeap = h } #-}
{-# COMPILE GHC setGlobals = \gs s -> s { zamGlobals = gs } #-}
{-# COMPILE GHC setStepCount = \n s -> s { zamStepCount = n } #-}

{-# COMPILE GHC initialState = initialState' #-}

-- ============================================================================
-- Stack Operations
-- ============================================================================

postulate
  -- Argument stack operations
  pushArg : Value → ArgStack → ArgStack
  popArg : ArgStack → Maybe (FFI.Pair Value ArgStack)
  peekArg : ℕ → ArgStack → Maybe Value
  
  -- Return stack operations
  pushRet : Frame → RetStack → RetStack
  popRet : RetStack → Maybe (FFI.Pair Frame RetStack)
  
  -- List conversions
  argStackToList : ArgStack → List Value
  listToArgStack : List Value → ArgStack

{-# COMPILE GHC popArg = 
  \xs -> case xs of { (x:xs') -> Just (x, xs'); [] -> Nothing } #-}
{-# COMPILE GHC peekArg = \n xs -> let n' = fromIntegral n; len = length xs in if n' >= 0 && n' < len then Just (xs !! n') else Nothing #-}

{-# COMPILE GHC pushRet = (:) #-}
{-# COMPILE GHC popRet = 
  \xs -> case xs of { (x:xs') -> Just (x, xs'); [] -> Nothing } #-}

{-# COMPILE GHC argStackToList = id #-}
{-# COMPILE GHC listToArgStack = id #-}

-- ============================================================================
-- Bytecode Access
-- ============================================================================

postulate
  fetchByte' : State → Maybe (Pair Word8 State)
  fetchShort' : State → Maybe (Pair ℤ State)

{-# COMPILE GHC fetchByte' = hsFetchByte #-}

{-# COMPILE GHC fetchShort' = hsFetchShort #-}

-- ============================================================================
-- Error Handling
-- ============================================================================

postulate
  stackUnderflowError : Error
  heapError : String → Error
  invalidOpcodeError : Word8 → Error
  stepLimitError : Error

{-# COMPILE GHC stackUnderflowError = StackErr StackUnderflow #-}
{-# COMPILE GHC heapError = HeapErr #-}
{-# COMPILE GHC invalidOpcodeError = InvalidOpcode #-}
{-# COMPILE GHC stepLimitError = StepLimit #-}

-- ============================================================================
-- Primitive Conversions (postulated for extraction)
-- ============================================================================

postulate
  word64FromByte : Word8 → Word64
  word64Fromℤ : ℤ → Word64
  _+ℤ_ : ℤ → ℤ → ℤ
  _-ℤ_ : ℤ → ℤ → ℤ
  _*ℤ_ : ℤ → ℤ → ℤ
  _==ℤ_ : ℤ → ℤ → Bool
  _<ℤ_ : ℤ → ℤ → Bool
  _>ℤ_ : ℤ → ℤ → Bool
  isMarkValue : Value → Bool
  rfPc' : ReturnFrame → CodeAddr
  rfEnv' : ReturnFrame → List Value
  rfCacheSize' : ReturnFrame → ℕ
  mkReturnFrame' : CodeAddr → List Value → ℕ → ReturnFrame
  getEnvValue : ℕ → List Value → Maybe Value
  _==Byte_ : Word8 → Word8 → Bool
  codeAddrZero : CodeAddr

{-# COMPILE GHC word64FromByte = fromIntegral #-}
{-# COMPILE GHC codeAddrZero = 0 #-}
{-# COMPILE GHC word64Fromℤ = fromIntegral #-}
{-# COMPILE GHC _+ℤ_ = (+) #-}
{-# COMPILE GHC _-ℤ_ = (-) #-}
{-# COMPILE GHC _*ℤ_ = (*) #-}
{-# COMPILE GHC _==ℤ_ = (==) #-}
{-# COMPILE GHC _<ℤ_ = (<) #-}
{-# COMPILE GHC _>ℤ_ = (>) #-}
{-# COMPILE GHC isMarkValue = hsIsMark #-}
{-# COMPILE GHC rfPc' = rfPc #-}
{-# COMPILE GHC rfEnv' = rfEnv #-}
{-# COMPILE GHC rfCacheSize' = rfCacheSize #-}
{-# COMPILE GHC mkReturnFrame' = ReturnFrame #-}
{-# COMPILE GHC getEnvValue = hsGetEnvValue #-}
{-# COMPILE GHC _==Byte_ = (==) #-}

-- ============================================================================
-- Core Instructions
-- ============================================================================

-- CONSTBYTE: load raw byte into accu
execConstByte : State → Result State
execConstByte s with fetchByte' s
... | nothing = err (heapError "fetchByte failed")
... | just (b , s') = ok (setAccu (mkValue (word64FromByte b)) s')
{-# COMPILE GHC execConstByte = hsExecConstByte #-}

-- CONSTSHORT: load raw 16-bit value into accu
execConstShort : State → Result State
execConstShort s with fetchShort' s
... | nothing = err (heapError "fetchShort failed")
... | just (w , s') = ok (setAccu (mkValue (word64Fromℤ w)) s')

{-# COMPILE GHC execConstShort = hsExecConstShort #-}

-- ACCESS n: load variable at index n
execAccess : ℕ → State → Result State
execAccess n s with getEnvValue n (getEnv s)
... | nothing = err (heapError "env index out of bounds")
... | just val = ok (setAccu val s)

{-# COMPILE GHC execAccess = hsExecAccess #-}

-- ACC0-ACC5: fast path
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

-- PUSH: push accumulator to argument stack
execPush : State → Result State
execPush s = 
  let accu = getAccu s
      asp = getAsp s
  in ok (setAsp (pushArg accu asp) s)

{-# COMPILE GHC execPush = 
  \s -> Right (s { zamAsp = zamAccu s : zamAsp s })
  #-}

-- PUSHMARK: push MARK sentinel
execPushMark : State → Result State
execPushMark s =
  ok (setAsp (pushArg markValue (getAsp s)) s)

{-# COMPILE GHC execPushMark = 
  \s -> Right (s { zamAsp = Value 0 : zamAsp s })
  #-}

-- LET: push accumulator to environment
execLet : State → Result State
execLet s =
  let accu = getAccu s
      env = getEnv s
      cacheSize = getCacheSize s
  in ok (setEnv (accu ∷ env) (setCacheSize (suc cacheSize) s))

{-# COMPILE GHC execLet = 
  \s -> Right (s { 
    zamEnv = zamAccu s : zamEnv s,
    zamCacheSize = zamCacheSize s + 1
  })
  #-}

-- ENDLET n: pop n values from environment
execEndLet : ℕ → State → Result State
execEndLet n s =
  let env = getEnv s
      cacheSize = getCacheSize s
  in ok (setEnv (drop n env) (setCacheSize (cacheSize ∸ n) s))

{-# COMPILE GHC execEndLet = hsExecEndLet #-}

-- APPLY: function application
execApply : State → Result State
execApply s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (arg , asp') =
  let retFrame = FReturn (mkReturnFrame' (getPc s) (getEnv s) (getCacheSize s))
      s1 = setRsp (pushRet retFrame (getRsp s)) s
      s2 = setEnv (arg ∷ []) s1
      s3 = setCacheSize 1 s2
      s4 = setAsp asp' s3
      s5 = setPc codeAddrZero s4
  in ok s5

{-# COMPILE GHC execApply = hsExecApply #-}

-- APPTERM: tail call
execAppTerm : State → Result State
execAppTerm s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (arg , asp') =
  let s1 = setEnv (arg ∷ []) s
      s2 = setCacheSize 1 s1
      s3 = setPc codeAddrZero s2
      s4 = setAsp asp' s3
  in ok s4

{-# COMPILE GHC execAppTerm = hsExecAppTerm #-}

postulate
  caseFrame : Frame → (ReturnFrame → Result State) → (TrapFrame → Result State) → Result State

{-# COMPILE GHC caseFrame = 
  \fr onRet onTrap -> 
    case fr of {
      FReturn rf -> onRet rf;
      FTrap tf -> onTrap tf }
  #-}

-- Helper for RETURN
handleReturnFrame : Frame → RetStack → State → Result State
handleReturnFrame fr rsp' s = 
  caseFrame fr (λ rf → 
    let s1 = setPc (rfPc' rf) s
        s2 = setEnv (rfEnv' rf) s1
        s3 = setCacheSize (rfCacheSize' rf) s2
        s4 = setRsp rsp' s3
    in ok s4) (λ _ → err stackUnderflowError)

{-# COMPILE GHC handleReturnFrame = 
  \fr rsp' s ->
    case fr of {
      FReturn rf ->
        Right (s {
          zamPc = rfPc rf,
          zamEnv = rfEnv rf,
          zamCacheSize = rfCacheSize rf,
          zamRsp = rsp'
        });
      FTrap _ -> Left (StackErr StackUnderflow) }
  #-}

-- RETURN: return from function
execReturn : State → Result State
execReturn s with popRet (getRsp s)
... | nothing = err stackUnderflowError
... | just (fr , rsp') = handleReturnFrame fr rsp' s

{-# COMPILE GHC execReturn = hsExecReturn #-}

-- GRAB: grab argument from stack
execGrab : State → Result State
execGrab s with peekArg 0 (getAsp s)
... | nothing = ok s  -- No argument available
... | just v with isMarkValue v
...   | true = ok s   -- MARK found, partial application
...   | false with popArg (getAsp s)
...     | nothing = err stackUnderflowError
...     | just (arg , asp') =
          let env = getEnv s
              cacheSize = getCacheSize s
          in ok (setEnv (arg ∷ env) (setCacheSize (suc cacheSize) (setAsp asp' s)))

{-# COMPILE GHC execGrab = hsExecGrab #-}

-- STOP: halt execution
execStop : State → Result State
execStop s = ok s

{-# COMPILE GHC execStop = hsExecStop #-}

-- ============================================================================
-- Arithmetic Operations
-- ============================================================================

execAddInt : State → Result State
execAddInt s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = longVal (getAccu s)
      y' = longVal y
      result = valLong (x +ℤ y')
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execAddInt = hsExecAddInt #-}

execSubInt : State → Result State
execSubInt s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = longVal (getAccu s)
      y' = longVal y
      result = valLong (x -ℤ y')
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execSubInt = hsExecSubInt #-}

execMulInt : State → Result State
execMulInt s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = longVal (getAccu s)
      y' = longVal y
      result = valLong (x *ℤ y')
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execMulInt = hsExecMulInt #-}

-- ============================================================================
-- Comparison Operations
-- ============================================================================

execEq : State → Result State
execEq s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = getAccu s
      result = if (longVal x) ==ℤ (longVal y) then valLong (Data.Integer.+ 1) else valLong (Data.Integer.+ 0)
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execEq = hsExecEq #-}

execLtInt : State → Result State
execLtInt s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = longVal (getAccu s)
      y' = longVal y
      result = if x <ℤ y' then valLong (Data.Integer.+ 1) else valLong (Data.Integer.+ 0)
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execLtInt = hsExecLtInt #-}

execGtInt : State → Result State
execGtInt s with popArg (getAsp s)
... | nothing = err stackUnderflowError
... | just (y , asp') =
  let x = longVal (getAccu s)
      y' = longVal y
      result = if x >ℤ y' then valLong (Data.Integer.+ 1) else valLong (Data.Integer.+ 0)
  in ok (setAccu result (setAsp asp' s))

{-# COMPILE GHC execGtInt = hsExecGtInt #-}

-- ============================================================================
-- Opcode Constants
-- ============================================================================

postulate
  word8-0 : Word8
  word8-1 : Word8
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
  word8-68 : Word8
  word8-69 : Word8
  word8-73 : Word8
  word8-75 : Word8
  word8-82 : Word8
  word8-83 : Word8
  word8-84 : Word8
  word8-93 : Word8
  word8-95 : Word8
  word8-96 : Word8

{-# COMPILE GHC word8-0 = 0 #-}
{-# COMPILE GHC word8-1 = 1 #-}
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
{-# COMPILE GHC word8-68 = 68 #-}
{-# COMPILE GHC word8-69 = 69 #-}
{-# COMPILE GHC word8-73 = 73 #-}
{-# COMPILE GHC word8-75 = 75 #-}
{-# COMPILE GHC word8-82 = 82 #-}
{-# COMPILE GHC word8-83 = 83 #-}
{-# COMPILE GHC word8-84 = 84 #-}
{-# COMPILE GHC word8-93 = 93 #-}
{-# COMPILE GHC word8-95 = 95 #-}
{-# COMPILE GHC word8-96 = 96 #-}

-- ============================================================================
-- Dispatcher
-- ============================================================================

-- Opcode dispatch
execute : Word8 → State → Result State
execute op s = 
  if op ==Byte word8-0   then execConstByte s
  else if op ==Byte word8-1   then execConstShort s
  else if op ==Byte word8-31  then execAcc0 s
  else if op ==Byte word8-32  then execAcc1 s
  else if op ==Byte word8-33  then execAcc2 s
  else if op ==Byte word8-34  then execAcc3 s
  else if op ==Byte word8-35  then execAcc4 s
  else if op ==Byte word8-36  then execAcc5 s
  else if op ==Byte word8-73  then execPush s
  else if op ==Byte word8-75  then execPushMark s
  else if op ==Byte word8-64  then execLet s
  else if op ==Byte word8-68  then execEndLet 1 s
  else if op ==Byte word8-69  then execEndLet 1 s
  else if op ==Byte word8-60  then execApply s
  else if op ==Byte word8-62  then execAppTerm s
  else if op ==Byte word8-61  then execReturn s
  else if op ==Byte word8-63  then execGrab s
  else if op ==Byte word8-82  then execAddInt s
  else if op ==Byte word8-83  then execSubInt s
  else if op ==Byte word8-84  then execMulInt s
  else if op ==Byte word8-93  then execEq s
  else if op ==Byte word8-95  then execLtInt s
  else if op ==Byte word8-96  then execGtInt s
  else if op ==Byte word8-58  then execStop s
  else err (invalidOpcodeError op)

{-# COMPILE GHC execute = hsExecute #-}

-- ============================================================================
-- Step and Run
-- ============================================================================

step : State → Result State
step s with fetchByte' s
... | nothing = err (heapError "step: fetchByte failed")
... | just (op , s') = execute op s'

{-# COMPILE GHC step = hsStep #-}

-- Fuel-based execution
-- Fuel-based execution
runWithFuel : ℕ → State → Result State
runWithFuel zero s = err stepLimitError
runWithFuel (suc fuel) s with step s
... | err e = err e
... | ok s' = runWithFuel fuel s'

{-# COMPILE GHC runWithFuel = hsRunWithFuel #-}

-- ============================================================================
-- Main Entry Point
-- ============================================================================

-- Run with default fuel
run : State → Result State
run s = runWithFuel 1000000 s

{-# COMPILE GHC run = hsRunWithFuel 1000000 #-}

-- Get final accumulator value
getResult : State → Value
getResult = getAccu

{-# COMPILE GHC getResult = zamAccu #-}
