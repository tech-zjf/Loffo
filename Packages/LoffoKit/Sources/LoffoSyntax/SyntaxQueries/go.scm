[
  "break" "case" "chan" "const" "continue" "default" "defer" "else"
  "fallthrough" "for" "func" "go" "goto" "if" "import" "interface" "map"
  "package" "range" "return" "select" "struct" "switch" "type" "var"
] @keyword

(type_identifier) @type
(field_declaration name: (field_identifier) @property)
(parameter_declaration name: (identifier) @variable.parameter)

(call_expression function: (identifier) @function.call)
(call_expression
  function: (selector_expression field: (field_identifier) @function.call))

[(interpreted_string_literal) (raw_string_literal) (rune_literal)] @string
[(int_literal) (float_literal) (imaginary_literal)] @number
[(true) (false) (nil) (iota)] @constant
(comment) @comment
