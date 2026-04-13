{-# LANGUAGE DeriveFunctor #-}
module Lexer where

import Data.Char (isDigit, isLetter, isAlphaNum, isSpace)
import Control.Applicative (Alternative(..))

-- Tokens
data Token
    = TokLet | TokRec | TokIn | TokIf | TokThen | TokElse
    | TokFun | TokArrow | TokCCall
    | TokLParen | TokRParen | TokPlus | TokMinus | TokStar | TokSlash
    | TokPlusDot | TokMinusDot | TokStarDot | TokSlashDot
    | TokEq | TokLt | TokGt | TokLe | TokGe
    | TokInt Int | TokFloat Double | TokIdent String | TokEOF
    deriving (Show, Eq)

-- Simple lexer that returns list of tokens
lexer :: String -> [Token]
lexer [] = [TokEOF]
lexer (c:cs)
    | isSpace c = lexer cs
    | c == '(' = TokLParen : lexer cs
    | c == ')' = TokRParen : lexer cs
    | c == '+' = if not (null cs) && head cs == '.'
                 then TokPlusDot : lexer (tail cs)
                 else TokPlus : lexer cs
    | c == '-' = if not (null cs) && head cs == '>' 
                 then TokArrow : lexer (tail cs)
                 else if not (null cs) && head cs == '.'
                 then TokMinusDot : lexer (tail cs)
                 else TokMinus : lexer cs
    | c == '*' = if not (null cs) && head cs == '.'
                 then TokStarDot : lexer (tail cs)
                 else TokStar : lexer cs
    | c == '/' = if not (null cs) && head cs == '.'
                 then TokSlashDot : lexer (tail cs)
                 else TokSlash : lexer cs
    | c == '=' = TokEq : lexer cs
    | c == '<' = if not (null cs) && head cs == '='
                 then TokLe : lexer (tail cs)
                 else TokLt : lexer cs
    | c == '>' = if not (null cs) && head cs == '='
                 then TokGe : lexer (tail cs)
                 else TokGt : lexer cs
    | isDigit c = let (num, rest) = span isDigit (c:cs)
                  in case rest of
                      ('.':rest') ->
                          let (frac, rest'') = span isDigit rest'
                          in if null frac
                             then TokInt (read num) : lexer rest'
                             else TokFloat (read (num ++ "." ++ frac)) : lexer rest''
                      _ -> TokInt (read num) : lexer rest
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
