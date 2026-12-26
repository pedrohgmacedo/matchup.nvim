(method
  "def" @open.def
  "end" @close.def) @scope.def

(singleton_method
  "def" @open.def
  "end" @close.def) @scope.def

(return
  "return" @mid.def.1)

(yield
  "yield" @mid.def.2)

(body_statement
  (rescue
    "rescue" @mid.def.1))

(body_statement
  (ensure
    "ensure" @mid.def.2))

(class
  "class" @open.class
  "end" @close.class) @scope.class

(singleton_class
  "class" @open.class
  "end" @close.class) @scope.class

(if
  "if" @open.if
  "end" @close.if) @scope.if

(if
  (else
    "else" @mid.if.2))

(elsif
  (else
    "else" @mid.if.2))

(elsif
  "elsif" @mid.if.1)

(unless
  "unless" @open.unless
  "end" @close.unless) @scope.unless

(unless
  (else
    "else" @mid.unless.2))

(while
  "while" @open.loop
  body: (do
    "end" @close.loop)) @scope.loop

(for
  "for" @open.loop
  body: (do
    "end" @close.loop)) @scope.loop

(next
  "next" @mid.loop.1)

(break
  "break" @mid.loop.2)

(case
  "case" @open.case
  "end" @close.case) @scope.case

(case
  (when
    "when" @mid.case.1))

(case
  (else
    "else" @mid.case.2))

(case_match
  "case" @open.case_match
  "end" @close.case_match) @scope.case_match

(case_match
  clauses: (in_clause
    "in" @mid.case_match.1))

(case_match
  else: (else
    "else" @mid.case_match.2))

(begin
  "begin" @open.begin
  "end" @close.begin) @scope.begin

(begin
  (rescue
    "rescue" @mid.begin.1))

(begin
  (ensure
    "ensure" @mid.begin.2))

(module
  "module" @open.module
  "end" @close.module) @scope.module

(do_block
  "do" @open.do
  "end" @close.do) @scope.do

(if_modifier) @skip

(unless_modifier) @skip

(while_modifier) @skip

(until_modifier) @skip

(block_parameters
  "|" @open.block_param
  (_)
  "|" @close.block_param) @scope.block_param
