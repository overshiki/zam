{-# LANGUAGE GADTs #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE TupleSections #-}

module ZAM where

import Control.Monad.State
import Control.Monad.Writer
import Data.List (sortBy)
import Data.Map (Map)
import qualified Data.Map as M
import Data.Vector (Vector)
import qualified Data.Vector as V

-- ============================================================================
-- 1. 常量与基础类型 (对应 const.ml)
-- ============================================================================

data AtomicConstant
    = ACInt Int
    | ACChar Char
    | ACFloat Double
    | ACString String
    deriving (Eq, Ord, Show)

data StructConstant
    = SCAtom AtomicConstant
    | SCBlock ConstrTag [StructConstant]
    deriving (Eq, Ord, Show)

data ConstrTag
    = ConstrRegular Int Int    -- tag, arity
    | ConstrExtensible String String  -- 模块名, 构造器名
    deriving (Eq, Ord, Show)

intOfAtom :: AtomicConstant -> Int
intOfAtom (ACInt n) = n
intOfAtom (ACChar c) = fromEnum c
intOfAtom _ = error "intOfAtom: not an int/char"

-- ============================================================================
-- 2. 原语操作 (对应 prim.ml)
-- ============================================================================

data Primitive
    -- 虚拟原语
    = PDummy Int              -- 创建未初始化块
    | PUpdate                 -- 更新块字段
    
    -- 访问原语
    | PField Int              -- 读取字段
    | PSetField Int           -- 设置字段
    
    -- 构造原语
    | PMakeBlock ConstrTag Int
    
    -- 全局原语
    | PGetGlobal QualifiedIdent
    | PSetGlobal QualifiedIdent
    
    -- 算术原语
    | PNegInt | PAddInt | PSubInt | PMulInt | PDivInt | PModInt
    | PAddFloat | PSubFloat | PMulFloat | PDivFloat | PNegFloat
    
    -- 转换
    | PIntOfFloat | PFloatOfInt
    
    -- 比较原语
    | PIntComp PrimTest
    | PFloatComp PrimTest
    | PStringComp PrimTest
    
    -- 特殊
    | PNot | PSequand | PSequor | PRaise
    | PTagOf                  -- 获取构造器tag
    | PIncr | PDecr           -- 自增/自减（用于for循环）
    deriving (Eq, Show)

data PrimTest
    = PTeq | PTNoteq | PTNoteqImm AtomicConstant
    | PTLt | PTLe | PTGt | PTGe
    deriving (Eq, Show)

data BoolTest
    = PeqTest | PNoteqTest
    | PIntTest PrimTest
    | PFloatTest PrimTest
    | PStringTest PrimTest
    | PNoteqTagTest ConstrTag
    deriving (Eq, Show)

invertBoolTest :: BoolTest -> BoolTest
invertBoolTest PeqTest = PNoteqTest
invertBoolTest PNoteqTest = PeqTest
invertBoolTest (PIntTest t) = PIntTest (invertPrimTest t)
invertBoolTest (PFloatTest t) = PFloatTest (invertPrimTest t)
invertBoolTest (PStringTest t) = PStringTest (invertPrimTest t)
invertBoolTest (PNoteqTagTest t) = error "invertBoolTest: PNoteqTagTest"

invertPrimTest :: PrimTest -> PrimTest
invertPrimTest PTeq = PTNoteq
invertPrimTest PTNoteq = PTeq
invertPrimTest (PTNoteqImm x) = error "invertPrimTest: PTNoteqImm"
invertPrimTest PTLt = PTGe
invertPrimTest PTLe = PTGt
invertPrimTest PTGt = PTLe
invertPrimTest PTGe = PTLt

testForAtom :: AtomicConstant -> BoolTest
testForAtom (ACInt x) = PIntTest (PTNoteqImm (ACInt x))
testForAtom (ACChar x) = PIntTest (PTNoteqImm (ACInt (fromEnum x)))
testForAtom (ACFloat x) = PFloatTest (PTNoteqImm (ACFloat x))
testForAtom (ACString x) = PStringTest (PTNoteqImm (ACString x))

type QualifiedIdent = String

-- ============================================================================
-- 3. Lambda IR (对应 lambda.ml)
-- ============================================================================

data Lambda
    = LVar Int                          -- de Bruijn 索引
    | LConst StructConstant
    | LApply Lambda [Lambda]            -- 函数应用
    | LFunction Lambda                  -- 函数抽象
    | LLet [Lambda] Lambda              -- 多参数let
    | LLetRec [(Lambda, Int)] Lambda    -- (定义, 大小), 主体
    | LPrim Primitive [Lambda]
    | LCCall String Int [Lambda]            -- C primitive name, arity, arguments
    | LCond Lambda [(AtomicConstant, Lambda)]  -- 常量分支
    | LSwitch Int Lambda [(ConstrTag, Lambda)] -- size, 参数, 分支
    | LStaticFail Int                   -- 跳转标签，弹出n个环境
    | LStaticHandle Lambda Lambda       -- body, handler
    | LHandle Lambda Lambda             -- body, handler (动态异常)
    | LIfThenElse Lambda Lambda Lambda
    | LSequence Lambda Lambda
    | LWhile Lambda Lambda              -- cond, body
    | LFor Lambda Lambda Bool Lambda    -- start, stop, up_flag, body
    | LShared Lambda (IORef Label)      -- 可共享代码
    | LEvent Event Lambda
    deriving (Show)

data Event = Event
    { evKind :: EventKind
    , evFile :: String
    , evChar :: Int
    -- 简化：省略 evEnv 和 evPos
    } deriving (Show)

data EventKind
    = LBefore
    | LAfter Type
    deriving (Show)

type Type = String  -- 简化
type Label = Int
type IORef = StateRef  -- 用 State 模拟 IORef

data StateRef a = StateRef { unStateRef :: Int }  -- 简化实现

instance Show (StateRef a) where
    show (StateRef n) = "StateRef " ++ show n

-- ============================================================================
-- 4. ZAM 指令 (对应 instruct.ml)
-- ============================================================================

data ZAMInstruction
    -- 常量与全局
    = KQuote StructConstant
    | KGetGlobal QualifiedIdent
    | KSetGlobal QualifiedIdent
    
    -- 变量访问
    | KAccess Int                       -- 栈/环境访问
    
    -- 函数与闭包
    | KGrab                             -- 捕获参数（处理部分应用）
    | KPush                             -- 累加器压栈
    | KPushMark                         -- 应用边界标记
    | KLet                              -- 创建let绑定（扩展环境）
    | KEndLet Int                       -- 结束n个let绑定
    | KApply
    | KTermApply                        -- 尾调用优化版本
    | KCheckSignals
    | KReturn
    | KClosure Label                    -- 创建闭包（代码标签）
    | KLetRec1 Label                    -- 单递归函数
    
    -- 数据构造
    | KMakeBlock ConstrTag Int          -- tag, 字段数
    
    -- 原语
    | KPrim Primitive
    
    -- C primitive calls
    | KCCall String Int                 -- primitive name, arity
    
    -- 异常
    | KPushTrap Label
    | KPopTrap
    
    -- 控制流
    | KLabel Label
    | KBranch Label
    | KBranchIf Label
    | KBranchIfNot Label
    | KStrictBranchIf Label             -- 严格版本（优化）
    | KStrictBranchIfNot Label
    | KTest BoolTest Label              -- 条件测试跳转
    | KBranchInterval Int Int Label Label  -- lo, hi, lblLo, lblHi
    | KSwitch (Vector Label)            -- 跳转表
    
    -- 调试
    | KEvent Event
    deriving (Show)

-- 指令序列
type Code = [ZAMInstruction]

-- ZAM 短语（编译单元）
data ZAMPhrase = ZAMPhrase
    { kphRec :: Bool                    -- 是否递归let
    , kphInit :: Code                   -- 初始化代码
    , kphFcts :: Code                   -- 函数代码
    } deriving (Show)

noLabel :: Label
noLabel = -1

-- ============================================================================
-- 5. 编译器状态 (对应 back.ml 中的全局状态)
-- ============================================================================

data CompileState = CompileState
    { labelCounter :: Int
    , stillToCompile :: [(Lambda, Label)]  -- 待编译的函数
    , sharedLabels :: Map (IORef Label) Label  -- 已分配的共享标签
    } deriving (Show)

type CompileM = State CompileState

-- 标签生成
newLabel :: CompileM Label
newLabel = do
    s <- get
    let lbl = labelCounter s + 1
    put s { labelCounter = lbl }
    return lbl

resetLabel :: CompileM ()
resetLabel = modify $ \s -> s { labelCounter = 0 }

-- 待编译函数管理
pushToCompile :: Lambda -> Label -> CompileM ()
pushToCompile lam lbl = modify $ \s -> 
    s { stillToCompile = (lam, lbl) : stillToCompile s }

popToCompile :: CompileM (Maybe (Lambda, Label))
popToCompile = do
    s <- get
    case stillToCompile s of
        [] -> return Nothing
        (x:xs) -> do
            put s { stillToCompile = xs }
            return (Just x)

clearToCompile :: CompileM ()
clearToCompile = modify $ \s -> s { stillToCompile = [] }

-- ============================================================================
-- 6. 核心编译函数 (对应 back.ml 中的 compile_expr)
-- ============================================================================

-- 检查是否在返回位置（尾调用优化）
isReturn :: Code -> Bool
isReturn (KReturn : _) = True
isReturn (KLabel _ : c) = isReturn c
isReturn (KEvent _ : c) = isReturn c
isReturn _ = False

-- 添加标签到代码
labelCode :: Code -> CompileM (Label, Code)
labelCode code@(KBranch _ : _) = do
    let KBranch lbl = head code
    return (lbl, code)
labelCode code@(KLabel lbl : _) = return (lbl, code)
labelCode code = do
    lbl <- newLabel
    return (lbl, KLabel lbl : code)

-- 创建分支
makeBranch :: Code -> CompileM (ZAMInstruction, Code)
makeBranch code@(KReturn : _) = return (KReturn, code)
makeBranch code@(KBranch _ : _) = 
    let (b@(KBranch _), rest) = (head code, tail code) in return (b, rest)
makeBranch code = do
    lbl <- newLabel
    return (KBranch lbl, KLabel lbl : code)

-- 丢弃死代码（直到下一个标签或全局设置）
discardDeadCode :: Code -> Code
discardDeadCode [] = []
discardDeadCode code@(KLabel _ : _) = code
discardDeadCode code@(KSetGlobal _ : _) = code
discardDeadCode (_ : rest) = discardDeadCode rest

-- 添加switch表（优化单目标情况）
addSwitchTable :: Vector Label -> Code -> Code
addSwitchTable switchTable code =
    if V.all (== V.head switchTable) switchTable
    then case code of
        KLabel lbl : code1 | lbl == V.head switchTable -> code
        _ -> KBranch (V.head switchTable) : code
    else KSwitch switchTable : code

-- ============================================================================
-- 7. 表达式编译 (核心函数 compExpr)
-- ============================================================================

compExpr :: Label -> Lambda -> Code -> CompileM Code

-- 变量访问
compExpr staticFail (LVar n) code = 
    return $ KAccess n : code

-- 常量
compExpr staticFail (LConst cst) code =
    case code of
        (KQuote _ : _) -> return code  -- 常量折叠优化
        (KGetGlobal _ : _) -> return code
        (KAccess _ : _) -> return code
        (KPushMark : _) -> return code
        _ -> return $ KQuote cst : code

-- 函数应用
compExpr staticFail (LApply body args) code = do
    if isReturn code
    then do
        -- 尾调用优化
        bodyCode <- compExpr staticFail body (KTermApply : discardDeadCode code)
        argsCode <- compExpList args (KPush : bodyCode)
        return argsCode
    else do
        -- 普通调用
        bodyCode <- compExpr staticFail body (KApply : code)
        argsCode <- compExpList args (KPush : bodyCode)
        return $ KPushMark : argsCode

-- 函数抽象
compExpr staticFail (LFunction body) code = do
    if isReturn code
    then do
        bodyCode <- compExpr staticFail body code
        return $ KGrab : bodyCode
    else do
        lbl <- newLabel
        pushToCompile body lbl
        return $ KClosure lbl : code

-- Let 绑定（多参数）
compExpr staticFail (LLet args body) code = do
    let code1 = if isReturn code then code else KEndLet (length args) : code
    let go [] = compExpr staticFail body code1
        go (exp:rest) = do
            restCode <- go rest
            -- Adjust variable indices: RHS expressions should not see the
            -- current let binding as active yet (it hasn't been pushed)
            let adjustedExp = adjustVars exp (KLet : restCode)
            compExpr staticFail adjustedExp (KLet : restCode)
    go args

-- 单递归 let
-- 使用 DUMMY; LET; CLOSURE; UPDATE 序列确保闭包捕获自己
compExpr staticFail (LLetRec [(LFunction f, _)] body) code = do
    let code1 = if isReturn code then code else KEndLet 1 : code
    lbl <- newLabel
    pushToCompile f lbl
    bodyCode <- compExpr staticFail body code1
    -- 正确顺序: DUMMY创建占位符 -> LET绑定到环境 -> CLOSURE创建闭包 -> UPDATE更新占位符
    return $ KPrim (PDummy 1) : KLet : KClosure lbl : KPush : KAccess 0 : KPrim PUpdate : bodyCode

-- 多递归 let
compExpr staticFail (LLetRec args body) code = do
    let size = length args
    let code1 = if isReturn code then code else KEndLet size : code
    let go i [] = compExpr staticFail body code1
        go i ((exp, sz):rest) = do
            restCode <- go (i-1) rest
            compExpr staticFail exp (
                KPush : KAccess i : KPrim PUpdate : restCode)
    initCode <- go (size-1) args
    -- 为每个递归绑定创建dummy和let
    let addDummy (e, sz) c = KPrim (PDummy sz) : KLet : c
    return $ foldr addDummy initCode args

-- 全局变量
compExpr staticFail (LPrim (PGetGlobal qualid) []) code =
    return $ KGetGlobal qualid : code
compExpr staticFail (LPrim (PSetGlobal qualid) [exp]) code = do
    expCode <- compExpr staticFail exp (KSetGlobal qualid : code)
    return expCode

-- 构造块
compExpr staticFail (LPrim (PMakeBlock tag n) explist) code = do
    listCode <- compExpList explist (KMakeBlock tag (length explist) : code)
    return listCode

-- 逻辑非（优化分支）
compExpr staticFail (LPrim PNot [exp]) code =
    case code of
        KBranchIf lbl : code' -> 
            compExpr staticFail exp (KBranchIfNot lbl : code')
        KBranchIfNot lbl : code' ->
            compExpr staticFail exp (KBranchIf lbl : code')
        _ -> 
            compExpr staticFail exp (KPrim PNot : code)

-- 短路求值：sequand (&&)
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

-- 短路求值：sequor (||)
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

-- 测试原语（优化分支）
compExpr staticFail (LPrim (PIntComp tst) explist) code =
    case code of
        KBranchIf lbl : code' ->
            compExpList explist (KTest (PIntTest tst) lbl : code')
        KBranchIfNot lbl : code' ->
            compExpList explist (KTest (PIntTest (invertPrimTest tst)) lbl : code')
        _ ->
            compExpList explist (KPrim (PIntComp tst) : code)
compExpr staticFail (LPrim (PFloatComp tst) explist) code =
    case code of
        KBranchIf lbl : code' ->
            compExpList explist (KTest (PFloatTest tst) lbl : code')
        KBranchIfNot lbl : code' ->
            compExpList explist (KTest (PFloatTest (invertPrimTest tst)) lbl : code')
        _ ->
            compExpList explist (KPrim (PFloatComp tst) : code)

-- 其他原语
compExpr staticFail (LPrim PRaise explist) code = do
    listCode <- compExpList explist (KPrim PRaise : discardDeadCode code)
    return listCode
compExpr staticFail (LPrim p explist) code = do
    listCode <- compExpList explist (KPrim p : code)
    return listCode

-- C primitive call
-- C_CALLn expects: accu = first arg, asp[0..] = remaining args in order
compExpr staticFail (LCCall name arity explist) code = do
    listCode <- compExpListCCall explist (KCCall name arity : code)
    return listCode

-- 静态异常处理（优化）
compExpr staticFail (LStaticHandle body (LStaticFail 0)) code =
    compExpr staticFail body code
compExpr staticFail (LStaticHandle body handler) code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    handlerCode <- compExpr staticFail handler code1
    bodyCode <- compExpr lbl2 body (branch1 : KLabel lbl2 : handlerCode)
    return bodyCode

-- 静态失败
compExpr staticFail (LStaticFail n) code = do
    let c = KBranch staticFail : discardDeadCode code
    return $ if n == 0 then c else KEndLet n : c

-- 动态异常处理
compExpr staticFail (LHandle body handler) code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    let code2 = if isReturn code1 then code1 else KEndLet 1 : code1
    handlerCode <- compExpr staticFail handler code2
    bodyCode <- compExpr staticFail body (
        KPopTrap : branch1 : KLabel lbl2 : handlerCode)
    return $ KPushTrap lbl2 : bodyCode

-- 条件分支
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

-- 序列
compExpr staticFail (LSequence exp1 exp2) code = do
    c2 <- compExpr staticFail exp2 code
    c1 <- compExpr staticFail exp1 c2
    return c1

-- While 循环
compExpr staticFail (LWhile cond body) code = do
    lbl1 <- newLabel
    lbl2 <- newLabel
    condCode <- compExpr staticFail cond (
        KBranchIf lbl2 : KQuote (SCAtom (ACInt 0)) : code)
    bodyCode <- compExpr staticFail body (KLabel lbl1 : KCheckSignals : condCode)
    return $ KBranch lbl1 : KLabel lbl2 : KCheckSignals : bodyCode

-- For 循环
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

-- 常量条件（cond）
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

-- Switch（简化版本，完整实现需扩展）
compExpr staticFail (LSwitch 1 arg [(tag, exp)]) code =
    -- 单分支优化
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
    -- 完整switch实现（简化）
    let code1 = if any isExtensible casel 
                then compTests staticFail (map (\(t, a) -> (PNoteqTagTest t, a)) casel) code
                else do
                    switchCode <- compDirectSwitch size casel code
                    compExpr staticFail arg (KPrim PTagOf : switchCode)
    code1
  where
    isExtensible (ConstrExtensible _ _, _) = True
    isExtensible _ = False

-- 共享代码
compExpr staticFail (LShared expr ref) code = do
    -- 简化：省略IORef处理，直接编译
    lbl <- newLabel
    exprCode <- compExpr staticFail expr code
    return $ KLabel lbl : exprCode

-- 调试事件
compExpr staticFail (LEvent event expr) code =
    case evKind event of
        LBefore -> do
            exprCode <- compExpr staticFail expr code
            return $ KEvent event : exprCode
        LAfter _ -> 
            if isReturn code
            then compExpr staticFail expr code  -- 不破坏尾调用优化
            else compExpr staticFail expr (KEvent event : code)

-- 默认情况
compExpr staticFail expr code = error $ "Unsupported expression: " ++ show expr

-- ============================================================================
-- 8. 辅助编译函数
-- ============================================================================

-- 表达式列表编译（用于多参数原语/应用）
compExpList :: [Lambda] -> Code -> CompileM Code
compExpList [] code = return code
compExpList [exp] code = compExpr noLabel exp code
compExpList (exp:rest) code = do
    expCode <- compExpr noLabel exp code
    restCode <- compExpList rest (KPush : expCode)
    return restCode

-- Compile expressions for C calls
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
compExpListCCall [exp] code = compExpr noLabel (adjustVars exp code) code
compExpListCCall [arg1, arg2] code = do
    -- We want: arg2_code, PUSH, arg1_code, KCCall, code
    -- Since compExpr prepends, we need to build backwards
    -- Build arg1's code separately and prepend it
    arg1Instrs <- compileArg arg1
    arg2Instrs <- compileArg arg2
    return $ arg2Instrs ++ [KPush] ++ arg1Instrs ++ code
  where
    compileArg (LConst sc) = return [KQuote sc]
    -- For LVar n: we need to adjust the index because when this C call runs,
    -- only outer bindings are active. The variable index from the parser
    -- assumes all enclosing lets are active, but we're evaluating a let RHS
    -- where the current let binding hasn't been pushed yet.
    -- We detect this by checking if the continuation has a KLet - if so,
    -- we decrement the index to account for the not-yet-active binding.
    compileArg (LVar n) = return [KAccess (adjustIndex n code)]
    compileArg _ = error "CCall arg must be constant or variable"
    
    -- Adjust variable index based on how many KLet instructions will follow
    -- the C call (these represent bindings that aren't active yet)
    adjustIndex n c = max 0 (n - countPendingLets c)
-- For now, only support up to 2 args
compExpListCCall _ _ = error "CCall with >2 args not fully supported"

-- Count KLet instructions in the continuation (these are pending bindings)
countPendingLets :: Code -> Int
countPendingLets [] = 0
countPendingLets (KLet : rest) = 1 + countPendingLets rest
countPendingLets (_ : rest) = countPendingLets rest

-- Adjust variable indices in an expression based on pending lets
adjustVars :: Lambda -> Code -> Lambda
adjustVars exp code =
    let pending = countPendingLets code
    in if pending == 0 then exp else adjust pending exp
  where
    adjust :: Int -> Lambda -> Lambda
    adjust p (LVar n) = LVar (max 0 (n - p))
    adjust _ e@(LConst _) = e
    adjust p (LApply f args) = LApply (adjust p f) (map (adjust p) args)
    adjust p (LFunction body) = LFunction (adjust p body)
    adjust p (LLet rhss body) = LLet (map (adjust p) rhss) (adjust p body)
    adjust p (LLetRec defs body) = LLetRec (map (\(e, sz) -> (adjust p e, sz)) defs) (adjust p body)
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

-- 双分支测试编译
compTest2 :: Label -> Lambda -> Lambda -> Lambda -> Code -> CompileM Code
compTest2 staticFail cond ifso ifnot code = do
    (branch1, code1) <- makeBranch code
    lbl2 <- newLabel
    ifnotCode <- compExpr staticFail ifnot code1
    ifsoCode <- compExpr staticFail ifso (branch1 : KLabel lbl2 : ifnotCode)
    condCode <- compExpr staticFail cond (KBranchIfNot lbl2 : ifsoCode)
    return condCode

-- 多测试编译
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

-- 直接switch编译
compDirectSwitch :: Int -> [(ConstrTag, Lambda)] -> Code -> CompileM Code
compDirectSwitch size casel code = do
    (branch1, code1) <- makeBranch code
    let switchTable = V.replicate size noLabel
    let compCase [] = error "compDirectSwitch: empty"
        compCase [(tag, exp)] = do
            let (lbl, code2) = undefined  -- 需要labelCode
            -- 简化：省略完整实现
            return code2
        compCase ((tag, exp):rest) = do
            -- 递归处理
            compCase rest
    -- 简化版本
    return code

-- 决策树编译（用于整数/字符分支）
data DecisionTree
    = DTFail
    | DTInterval DecisionTree Decision DecisionTree

data Decision = Decision
    { low :: Int
    , act :: Vector Lambda
    , high :: Int
    }

compileNBranch :: (AtomicConstant -> Int) -> [(AtomicConstant, Lambda)] -> DecisionTree
compileNBranch intOfKey casel = 
    let cases = sortBy (\(k1, _) (k2, _) -> compare (intOfKey k1) (intOfKey k2)) casel
        keyv = V.fromList $ map (intOfKey . fst) cases
        actv = V.fromList $ map snd cases
        n = V.length keyv
        
        extractAct start stop = 
            V.generate (keyv V.! stop - keyv V.! start + 1) $ \i ->
                actv V.! (start + i)
        
        -- 分区为密集区间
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
        
        findStop start stop 
            | stop <= start = start
            | keyv V.! stop - keyv V.! start > 4 * (stop - start) = findStop start (stop - 1)
            | otherwise = stop
        
        part = V.fromList $ partition 0
        
        makeTree start stop
            | start > stop = DTFail
            | otherwise = 
                let mid = (start + stop) `div` 2
                in DTInterval (makeTree start (mid-1)) (part V.! mid) (makeTree (mid+1) stop)
    in makeTree 0 (V.length part - 1)

compDecision :: Label -> DecisionTree -> Code -> CompileM Code
compDecision staticFail tree code = do
    (branch1, code1) <- makeBranch code
    let compDec DTFail c = 
            return $ KBranch staticFail : discardDeadCode c
        compDec (DTInterval left dec right) c = do
            let (lblRight, codeRight) = case right of
                    DTFail -> (staticFail, c)
                    _ -> undefined  -- 需要labelCode
            let (lblLeft, codeLeft) = case left of
                    DTFail -> (staticFail, codeRight)
                    _ -> undefined
            -- 简化：省略完整实现
            return $ KBranchInterval (low dec) (high dec) lblLeft lblRight : c
    compDec tree code1

-- ============================================================================
-- 9. 顶层编译函数
-- ============================================================================

compileRest :: Code -> CompileM Code
compileRest code = do
    m <- popToCompile
    case m of
        Nothing -> return code
        Just (exp, lbl) -> do
            -- For function bodies, we need to add KGrab to capture the argument
            -- The exp here is the raw body, not wrapped in LFunction, so we add GRAB manually
            expCode <- compExpr noLabel exp (KReturn : code)
            -- First argument is passed in cache by APPLY, no GRAB needed for single-arg functions
            let funcCode = expCode
            restCode <- compileRest (KLabel lbl : funcCode)
            return restCode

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
-- 10. 示例与测试
-- ============================================================================

-- 示例：编译 let x = 1 in x + 2
example1 :: Lambda
example1 = LLet [LConst (SCAtom (ACInt 1))] $
    LPrim PAddInt [LVar 0, LConst (SCAtom (ACInt 2))]

-- 示例：编译 if true then 1 else 2
example2 :: Lambda
example2 = LIfThenElse (LConst (SCAtom (ACInt 1))) 
    (LConst (SCAtom (ACInt 1)))
    (LConst (SCAtom (ACInt 2)))

-- 示例：阶乘函数（伪代码）
factorial :: Lambda
factorial = LLetRec 
    [(LFunction (LIfThenElse 
        (LPrim (PIntComp PTLe) [LVar 0, LConst (SCAtom (ACInt 0))])
        (LConst (SCAtom (ACInt 1)))
        (LPrim PMulInt [LVar 0, LApply (LVar 1) [LPrim PSubInt [LVar 0, LConst (SCAtom (ACInt 1))]]])
    ), 1)]
    (LApply (LVar 0) [LConst (SCAtom (ACInt 5))])

-- 运行编译
runCompile :: CompileM a -> a
runCompile m = evalState m (CompileState 0 [] M.empty)

testCompile :: Lambda -> ZAMPhrase
testCompile lam = runCompile $ compileLambda False lam

-- 打印示例
main :: IO ()
main = do
    putStrLn "Example 1 (let x = 1 in x + 2):"
    print $ testCompile example1
    
    putStrLn "\nExample 2 (if true then 1 else 2):"
    print $ testCompile example2
