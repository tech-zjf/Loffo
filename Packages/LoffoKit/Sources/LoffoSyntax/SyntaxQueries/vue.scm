; The pinned Vue grammar names colon/shorthand arguments directive_value.
; Keep embedded expression ranges unclaimed so their parser can color the tokens.
(comment) @comment
(tag_name) @type
(attribute_name) @property
(attribute (attribute_value) @string)
(attribute (quoted_attribute_value) @string)
(directive_name) @keyword
(directive_value) @property
(directive_modifiers (directive_modifier) @property)

(interpolation ["{{" "}}"] @markup)
(dynamic_directive_value ["[" "]"] @markup)
