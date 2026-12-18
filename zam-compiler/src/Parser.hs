{-# LANGUAGE TupleSections, LambdaCase #-}
module Parser (parse) where

import Control.Applicative (Alternative(..))
import Control.Monad (zipWithM, replicateM)
import qualified Data.Map as M
import Lexer
import ZAM (Lambda(..), StructConstant(..), AtomicConstant(..), Primitive(..), PrimTest(..), QualifiedIdent(..))

-- Parser with scope
type Scope = M.Map String Int
data ParserState = ParserState { psTokens :: [Token], psScope :: Scope }

newtype Parser a = Parser { runParser :: ParserState -> Either String (a, ParserState) }

instance Functor Parser where
    fmap f p = Parser $ \st -> case runParser p st of
        Left e -> Left e
        Right (x, st') -> Right (f x, st')

instance Applicative Parser where
    pure x = Parser $ \st -> Right (x, st)
    pf <*> px = Parser $ \st -> case runParser pf st of
        Left e -> Left e
        Right (f, st') -> runParser (fmap f px) st'

instance Monad Parser where
    p >>= f = Parser $ \st -> case runParser p st of
        Left e -> Left e
        Right (x, st') -> runParser (f x) st'

instance Alternative Parser where
    empty = Parser $ \_ -> Left "empty"
    p <|> q = Parser $ \st -> case runParser p st of
        Left _ -> runParser q st
        Right x -> Right x

-- Basic parsers
satisfy :: (Token -> Bool) -> Parser Token
satisfy f = Parser $ \st -> case psTokens st of
    [] -> Left "unexpected EOF"
    (t:ts) -> if f t then Right (t, st { psTokens = ts }) else Left $ "unexpected token: " ++ show t

match :: Token -> Parser Token
match t = satisfy (== t)

matchIdent :: Parser String
matchIdent = satisfy isIdent >>= \case
    TokIdent s -> return s
    _ -> error "not an ident"
    where isIdent (TokIdent _) = True
          isIdent _ = False

matchInt :: Parser Int
matchInt = satisfy isInt >>= \case
    TokInt n -> return n
    _ -> error "not an int"
    where isInt (TokInt _) = True
          isInt _ = False

matchFloat :: Parser Double
matchFloat = satisfy isFloat >>= \case
    TokFloat f -> return f
    _ -> error "not a float"
    where isFloat (TokFloat _) = True
          isFloat _ = False

-- Variable scoping
withScope :: Scope -> Parser a -> Parser a
withScope newScope p = Parser $ \st -> 
    case runParser p (st { psScope = newScope }) of
        Left e -> Left e
        Right (x, st') -> Right (x, st' { psScope = psScope st })

addBindings :: [String] -> Scope -> Scope
addBindings names scope = 
    let shifted = M.map (+ length names) scope
    -- Assign indices in reverse order: last arg (innermost) gets 0
    in foldr (\(n, i) m -> M.insert n i m) shifted (zip (reverse names) [0..])

lookupVar :: String -> Parser Int
lookupVar name = Parser $ \st -> 
    case M.lookup name (psScope st) of
        Just idx -> Right (idx, st)
        Nothing -> Left $ "unbound variable: " ++ name

getScope :: Parser Scope
getScope = Parser $ \st -> Right (psScope st, st)

-- Expression parsing
parseExpr :: Parser Lambda
parseExpr = parseLet <|> parseIf <|> parseFun <|> parseOp

parseLet :: Parser Lambda
parseLet = do
    match TokLet
    isRec <- (match TokRec >> return True) <|> return False
    if isRec then parseLetRec else parseLetNonRec

parseLetNonRec :: Parser Lambda
parseLetNonRec = do
    bindings <- parseNonRecBinding `sepBy1` match (TokIdent "and")
    let names = map fst bindings
    scope <- getScope
    let newScope = addBindings names scope
    rhss <- withScope newScope $ sequence (map snd bindings)
    match TokIn
    body <- withScope newScope parseExpr
    return $ LLet rhss body

parseNonRecBinding :: Parser (String, Parser Lambda)
parseNonRecBinding = do
    name <- matchIdent
    args <- many matchIdent
    match TokEq
    return (name, do
        scope <- getScope
        let argScope = addBindings args scope
        e <- withScope argScope parseExpr
        return $ foldr (\_ body -> LFunction body) e args)

parseLetRec :: Parser Lambda
parseLetRec = do
    -- Parse binding heads first
    heads <- parseRecBindingHead `sepBy1` match (TokIdent "and")
    let names = map fst heads
    let argss = map snd heads
    -- Create recursive scope
    scope <- getScope
    let recScope = addBindings names scope
    -- Parse RHSs with recursive scope
    rhss <- withScope recScope $ zipWithM parseRecBody names argss
    match TokIn
    body <- withScope recScope parseExpr
    return $ LLetRec (zip rhss (map length argss)) body

parseRecBindingHead :: Parser (String, [String])
parseRecBindingHead = do
    name <- matchIdent
    args <- many matchIdent
    match TokEq
    return (name, args)

parseRecBody :: String -> [String] -> Parser Lambda
parseRecBody name args = do
    scope <- getScope
    let argScope = addBindings args scope
    e <- withScope argScope parseExpr
    return $ foldr (\_ body -> LFunction body) e args

parseIf :: Parser Lambda
parseIf = do
    match TokIf
    cond <- parseExpr
    match TokThen
    tBranch <- parseExpr
    match TokElse
    fBranch <- parseExpr
    return $ LIfThenElse cond tBranch fBranch

parseFun :: Parser Lambda
parseFun = do
    match TokFun
    args <- some matchIdent
    scope <- getScope
    let argScope = addBindings args scope
    body <- withScope argScope parseExpr
    return $ foldr (\_ e -> LFunction e) body args

-- Operator parsing with precedence
parseOp :: Parser Lambda
parseOp = parseComp

parseComp :: Parser Lambda
parseComp = do
    lhs <- parseAddSub
    (do match TokLt; rhs <- parseAddSub; return $ LPrim (PIntComp PTLt) [lhs, rhs])
     <|> (do match TokLe; rhs <- parseAddSub; return $ LPrim (PIntComp PTLe) [lhs, rhs])
     <|> (do match TokGt; rhs <- parseAddSub; return $ LPrim (PIntComp PTGt) [lhs, rhs])
     <|> (do match TokGe; rhs <- parseAddSub; return $ LPrim (PIntComp PTGe) [lhs, rhs])
     <|> (do match TokEq; rhs <- parseAddSub; return $ LPrim (PIntComp PTeq) [lhs, rhs])
     <|> return lhs

parseAddSub :: Parser Lambda
parseAddSub = chainl parseMulDiv op
    where op = (match TokPlus >> return (\l r -> LPrim PAddInt [l, r]))
           <|> (match TokMinus >> return (\l r -> LPrim PSubInt [l, r]))
           <|> (match TokPlusDot >> return (\l r -> LPrim PAddFloat [l, r]))
           <|> (match TokMinusDot >> return (\l r -> LPrim PSubFloat [l, r]))

parseMulDiv :: Parser Lambda
parseMulDiv = chainl parseApp op
    where op = (match TokStar >> return (\l r -> LPrim PMulInt [l, r]))
           <|> (match TokStarDot >> return (\l r -> LPrim PMulFloat [l, r]))
           <|> (match TokSlashDot >> return (\l r -> LPrim PDivFloat [l, r]))

chainl :: Parser a -> Parser (a -> a -> a) -> Parser a
chainl p op = do x <- p; rest x
    where rest x = (do f <- op; y <- p; rest (f x y)) <|> return x

parseApp :: Parser Lambda
parseApp = do
    atoms <- some parseAtom
    case tail atoms of
        [] -> return (head atoms)
        args -> return $ LApply (head atoms) args

parseAtom :: Parser Lambda
parseAtom = parseParen <|> parseCCallAtom <|> parseVar <|> parseConst

parseCCallAtom :: Parser Lambda
parseCCallAtom = do
    match TokCCall
    name <- matchIdent
    arity <- matchInt
    args <- replicateM arity parseAtom
    return $ LCCall name arity args

parseParen :: Parser Lambda
parseParen = do
    match TokLParen
    e <- parseExpr
    match TokRParen
    return e

parseVar :: Parser Lambda
parseVar = do
    name <- matchIdent
    lookupVar name >>= \idx -> return (LVar idx)

parseConst :: Parser Lambda
parseConst = do
    (do n <- matchInt
        return $ LConst $ SCAtom $ ACInt n)
    <|> (do f <- matchFloat
            return $ LConst $ SCAtom $ ACFloat f)

-- Utility
sepBy1 :: Parser a -> Parser b -> Parser [a]
p `sepBy1` sep = do
    x <- p
    xs <- many (sep >> p)
    return (x:xs)

-- Main parse function
parse :: String -> Either String Lambda
parse s = case runParser parseExpr (ParserState (lexer s) M.empty) of
    Left e -> Left e
    Right (e, st) -> case psTokens st of
        [TokEOF] -> Right e
        ts -> Left $ "trailing tokens: " ++ show ts
