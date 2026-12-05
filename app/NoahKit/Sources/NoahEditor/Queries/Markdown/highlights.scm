; Adapted from tree-sitter-markdown's bundled highlights (originally
; nvim-treesitter). Headings are captured per level — text.title.1 through
; text.title.6 — so themes can style each level individually; levels a theme
; doesn't name fall back to text.title through the theme's
; most-specific-wins resolution.
(atx_heading (atx_h1_marker) (inline) @text.title.1)
(atx_heading (atx_h2_marker) (inline) @text.title.2)
(atx_heading (atx_h3_marker) (inline) @text.title.3)
(atx_heading (atx_h4_marker) (inline) @text.title.4)
(atx_heading (atx_h5_marker) (inline) @text.title.5)
(atx_heading (atx_h6_marker) (inline) @text.title.6)

(setext_heading (paragraph) @text.title.1 (setext_h1_underline))
(setext_heading (paragraph) @text.title.2 (setext_h2_underline))

[
  (atx_h1_marker)
  (atx_h2_marker)
  (atx_h3_marker)
  (atx_h4_marker)
  (atx_h5_marker)
  (atx_h6_marker)
  (setext_h1_underline)
  (setext_h2_underline)
] @punctuation.special

[
  (link_title)
  (indented_code_block)
] @text.literal

; A fence's chrome (the backticks and info string) is quiet; its content is
; left uncaptured so it keeps the theme's foreground and the injected
; grammar's colors. Capturing the whole block would tint every token the
; injected grammar doesn't name.
[
  (fenced_code_block_delimiter)
  (info_string)
] @punctuation.special

(link_destination) @text.uri

(link_label) @text.reference

[
  (list_marker_plus)
  (list_marker_minus)
  (list_marker_star)
  (list_marker_dot)
  (list_marker_parenthesis)
  (thematic_break)
] @punctuation.special

[
  (block_continuation)
  (block_quote_marker)
] @punctuation.special

(backslash_escape) @string.escape
