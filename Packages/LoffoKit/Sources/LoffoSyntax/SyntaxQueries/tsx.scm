; JSX tag names and attributes come from the TSX grammar's own fields.
[
  (jsx_opening_element name: (_) @type)
  (jsx_closing_element name: (_) @type)
  (jsx_self_closing_element name: (_) @type)
]

(jsx_attribute [(property_identifier) (jsx_namespace_name)] @property)
