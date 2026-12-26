(if_statement
  "if" @open.if) @scope.if

(if_statement
  alternative: (elif_clause
    "elif" @mid.if.1))

(if_statement
  alternative: (else_clause
    "else" @mid.if.2))

(function_definition
  "def" @open.function) @scope.function

(return_statement
  "return" @mid.function.1)

(yield
  "yield" @mid.function.2)

(for_statement
  "for" @open.loop) @scope.loop

(for_statement
  alternative: (else_clause
    "else" @mid.loop.1))

(while_statement
  "while" @open.loop) @scope.loop

(while_statement
  alternative: (else_clause
    "else" @mid.loop.1))

(break_statement
  "break" @mid.loop.2)

(continue_statement
  "continue" @mid.loop.3)

(try_statement
  "try" @open.try) @scope.try

(try_statement
  (finally_clause
    "finally" @mid.try.1))

(try_statement
  (except_clause
    "except" @mid.try.2))

(try_statement
  (else_clause
    "else" @mid.try.3))

(string
  (string_start) @open.quote_all
  (string_end) @close.quote_all) @scope.quote_all
