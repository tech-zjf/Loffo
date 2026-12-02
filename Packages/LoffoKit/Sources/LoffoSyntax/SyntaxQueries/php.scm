[
  "and" "as" "break" "case" "catch" "class" "clone" "const" "continue"
  "declare" "default" "do" "echo" "else" "elseif" "enddeclare"
  "endfor" "endforeach" "endif" "endswitch" "endwhile" "enum" "exit"
  "extends" "finally" "fn" "for" "foreach" "function" "global" "goto"
  "if" "implements" "include" "include_once" "instanceof" "insteadof"
  "interface" "match" "namespace" "new" "or" "print" "require"
  "require_once" "return" "switch" "throw" "trait" "try" "use" "while"
  "xor" "yield" "yield from"
  (abstract_modifier) (final_modifier) (readonly_modifier)
  (static_modifier) (visibility_modifier)
] @keyword

[(php_tag) (php_end_tag)] @markup
[(primitive_type) (cast_type) (named_type)] @type
(class_declaration name: (name) @type)
[(string) (encapsed_string) (heredoc) (nowdoc)] @string
[(integer) (float)] @number
[(boolean) (null)] @constant
(comment) @comment
(function_call_expression function: (name) @function.call)
(member_call_expression name: (name) @function.call)
(scoped_call_expression name: (name) @function.call)
