; PHP tags
(php_tag) @open.php
(php_end_tag) @close.php
(program) @scope.php

; if
(if_statement
  "if" @open.if) @scope.if

(if_statement
  "if" @open.if
  "endif" @close.if) @scope.if

(if_statement
  alternative: (else_if_clause "elseif" @mid.if.1))

(if_statement
  alternative: (else_clause "else" @mid.if.2))

; alternative while loops
(while_statement
  "while" @open.while
  "endwhile" @close.while) @scope.while

; alternative for loops
(for_statement
  "for" @open.for
  "endfor" @close.for) @scope.for

; alternative foreach
(foreach_statement
  "foreach" @open.foreach
  "endforeach" @close.foreach) @scope.foreach

; switch
(switch_statement
  "switch" @open.switch) @scope.switch

(switch_statement
  "switch" @open.switch
  body: (switch_block
    "endswitch" @close.switch)) @scope.switch

(case_statement "case" @mid.switch.1)
(default_statement "default" @mid.switch.2)

; match
(match_expression
  "match" @open.match
  body: (match_block
    "}" @close.match)) @scope.match
(match_conditional_expression
  conditional_expressions: (match_condition_list) @mid.match.1)
(match_default_expression "default" @mid.match.1)

; try
(try_statement
  "try" @open.try) @scope.try

(try_statement
  (catch_clause "catch" @mid.try.1))

(try_statement
  (finally_clause "finally" @mid.try.2))

(method_declaration
  "function" @open.function) @scope.function

(return_statement
  "return" @mid.function.1)
