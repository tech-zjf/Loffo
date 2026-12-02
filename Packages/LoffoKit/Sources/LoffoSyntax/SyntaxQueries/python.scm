[
  "and" "as" "assert" "async" "await" "break" "case" "class" "continue"
  "def" "del" "elif" "else" "except" "finally" "for" "from" "global"
  "if" "import" "in" "is" "lambda" "match" "nonlocal" "not" "or"
  "pass" "raise" "return" "try" "while" "with" "yield"
  (false) (none) (true)
] @keyword

(comment) @comment
(string) @string
[(integer) (float)] @number
(type (identifier) @type)
(call function: (identifier) @function.call)
(call function: (attribute attribute: (identifier) @function.call))
