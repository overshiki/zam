{-# LANGUAGE DeriveFunctor #-}
module Lexer where

import Data.Char (isDigit, isLetter, isAlphaNum, isSpace)
import Control.Applicative (Alternative(..))

-- Tokens
data Token
    = TokLet | TokRec | TokIn | TokIf | TokThen | TokElse
    | TokFun | TokArrow | TokCCall
    | TokLParen | TokRParen | TokPlus | TokMinus | TokStar | TokSlash
    | TokEq | TokLt | TokGt | TokLe | TokGe
    | TokInt Int | TokIdent String | TokEOF
    deriving (Show, Eq)

-- Simple lexer that returns list of tokens
lexer :: String -> [Token]
lexer [] = [TokEOF]
lexer (c:cs)
    | isSpace c = lexer cs
    | c == '(' = TokLParen : lexer cs
    | c == ')' = TokRParen : lexer cs
    | c == '+' = TokPlus : lexer cs
    | c == '-' = if not (null cs) && head cs == '>' 
                 then TokArrow : lexer (tail cs)
                 else TokMinus : lexer cs
    | c == '*' = TokStar : lexer cs
    | c == '/' = TokSlash : lexer cs
    | c == '=' = TokEq : lexer cs
    | c == '<' = if not (null cs) && head cs == '='
                 then TokLe : lexer (tail cs)
                 else TokLt : lexer cs
    | c == '>' = if not (null cs) && head cs == '='
                 then TokGe : lexer (tail cs)
                 else TokGt : lexer cs
    | isDigit c = let (num, rest) = span isDigit (c:cs)
                  in TokInt (read num) : lexer rest
    | isLetter c || c == '_' = let (ident, rest) = span isIdentChar (c:cs)
                               in keyword ident : lexer rest
    | otherwise = lexer cs  -- Skip unknown characters
    where
        isIdentChar x = isAlphaNum x || x == '_'
        
        keyword :: String -> Token
        keyword s = case s of
            "let" -> TokLet
            "rec" -> TokRec
            "in" -> TokIn
            "if" -> TokIf
            "then" -> TokThen
            "else" -> TokElse
            "fun" -> TokFun
            "ccall" -> TokCCall
            _ -> TokIdent s
