; Adapted by Loffo from the tree-sitter-markdown v0.5.1 highlight query, credited upstream
; to nvim-treesitter. Loffo maps headings, markers and code to its own syntax roles.
; Runtime grammar and third-party license texts are listed in ThirdPartyGrammars.txt.
(atx_heading (inline) @heading)
(setext_heading (paragraph) @heading)
[
  (atx_h1_marker) (atx_h2_marker) (atx_h3_marker)
  (atx_h4_marker) (atx_h5_marker) (atx_h6_marker)
  (setext_h1_underline) (setext_h2_underline)
  (list_marker_plus) (list_marker_minus) (list_marker_star)
  (list_marker_dot) (list_marker_parenthesis)
  (thematic_break) (block_quote_marker)
] @markup
(fenced_code_block) @code
(indented_code_block) @code
