# frozen_string_literal: true

# Unit tests for the live preview converter, `Support/lib/latex_to_html.rb`.
#
#   ruby Tests/Ruby/test_latex_to_html.rb          # run from the bundle root
#   UPDATE_GOLDEN=1 ruby Tests/Ruby/test_latex_to_html.rb
#
# The cases follow §3.4 of `LATEX_PREVIEW_DESIGN.md` in the TextMate
# repository; the golden fixture is `Tests/TeX/showcase.tex` rendered into
# `Tests/Ruby/fixtures/showcase.html`.

require 'minitest/autorun'
require_relative '../../Support/lib/latex_to_html'

class LatexToHtmlTest < Minitest::Test
  BUNDLE_DIR = File.expand_path('../..', __dir__)
  TEX_DIR = File.join(BUNDLE_DIR, 'Tests', 'TeX')
  GOLDEN = File.join(__dir__, 'fixtures', 'showcase.html')

  # -- Helpers -----------------------------------------------------------------

  # Wrap +body+ in a minimal document. The body starts on line 3.
  def document(body, preamble = nil)
    "\\documentclass{article}\n#{preamble}\\begin{document}\n#{body}\n\\end{document}\n"
  end

  def convert(source, **options)
    LatexToHtml.convert(source, **options)
  end

  def convert_body(body, preamble = nil, **options)
    convert(document(body, preamble), **options)
  end

  # Start lines of every data-sourcepos attribute, in document order.
  def source_positions(html)
    html.scan(/data-sourcepos="(\d+):(\d+)-(\d+):(\d+)"/).map { |m| m.map(&:to_i) }
  end

  # -- Math --------------------------------------------------------------------

  def test_inline_math_becomes_a_math_span
    html = convert_body('The value $x^2 + 1$ is positive.')
    assert_includes html, '<span data-tm-math="inline">x^2 + 1</span>'
  end

  def test_inline_math_delimited_by_backslash_parentheses
    html = convert_body('Euler wrote \\(e^{i\\pi}\\) here.')
    assert_includes html, '<span data-tm-math="inline">e^{i\\pi}</span>'
  end

  def test_escaped_dollar_is_a_literal_and_does_not_open_math
    html = convert_body('It costs \\$5 and \\$10, not math.')
    assert_includes html, 'It costs $5 and $10, not math.'
    refute_includes html, 'data-tm-math'
  end

  def test_dollar_pair_containing_an_escaped_dollar_still_closes
    html = convert_body('Prices $a \\$ b$ end here.')
    assert_includes html, '<span data-tm-math="inline">a \\$ b</span>'
  end

  def test_verbatim_is_immune_to_math_extraction
    html = convert_body("\\begin{verbatim}\n$ echo \\$HOME % literal\n\\end{verbatim}")
    refute_includes html, 'data-tm-math'
    assert_includes html, '<code>$ echo \\$HOME % literal</code>'
  end

  def test_verb_is_immune_to_math_and_comment_stripping
    html = convert_body('Run \\verb|make $HOME 50% off| now.')
    assert_includes html, '<code>make $HOME 50% off</code>'
    refute_includes html, 'data-tm-math'
  end

  def test_display_math_from_bracket_delimiters
    html = convert_body("Before\n\n\\[\n  a = b\n\\]\n\nAfter")
    assert_includes html, '<div data-tm-math="display" data-sourcepos="5:1-7:1">a = b</div>'
  end

  def test_display_math_from_double_dollars_on_one_line
    html = convert_body('$$ a = b $$')
    assert_includes html, '<div data-tm-math="display" data-sourcepos="3:1-3:1">a = b</div>'
  end

  def test_equation_environment_is_display_math_without_a_wrapper
    html = convert_body("\\begin{equation}\n  e^{i\\pi} + 1 = 0\n  \\label{eq:euler}\n\\end{equation}")
    assert_includes html, '<div data-tm-math="display" data-sourcepos="3:1-6:1">e^{i\\pi} + 1 = 0</div>'
  end

  def test_align_is_wrapped_in_aligned
    html = convert_body("\\begin{align}\n  a &= b \\\\\n  c &= d\n\\end{align}")
    assert_includes html, "\\begin{aligned}\na &amp;= b \\\\\n  c &amp;= d\n\\end{aligned}"
  end

  def test_gather_is_wrapped_in_gathered
    html = convert_body("\\begin{gather*}\n  a = b\n\\end{gather*}")
    assert_includes html, "\\begin{gathered}\na = b\n\\end{gathered}"
  end

  # -- Lists -------------------------------------------------------------------

  def test_itemize_becomes_an_unordered_list
    html = convert_body("\\begin{itemize}\n\\item One\n\\item Two\n\\end{itemize}")
    assert_includes html, '<ul data-sourcepos="3:1-6:1">'
    assert_equal 2, html.scan('<li ').size
    assert_includes html, 'One</p>'
  end

  def test_enumerate_becomes_an_ordered_list
    html = convert_body("\\begin{enumerate}\n\\item One\n\\end{enumerate}")
    assert_includes html, '<ol data-sourcepos="3:1-5:1">'
  end

  def test_description_becomes_a_definition_list
    html = convert_body("\\begin{description}\n\\item[SQUID] A sensor.\n\\end{description}")
    assert_includes html, '<dl data-sourcepos="3:1-5:1">'
    assert_includes html, '<dt data-sourcepos="4:1-4:1">SQUID</dt>'
    assert_includes html, '<dd data-sourcepos="4:1-5:1">'
    assert_includes html, 'A sensor.</p>'
  end

  def test_nested_lists_nest_in_the_output
    html = convert_body(<<~LATEX.chomp)
      \\begin{itemize}
      \\item Outer
      \\begin{enumerate}
      \\item Inner
      \\end{enumerate}
      \\item Last
      \\end{itemize}
    LATEX
    assert_match(%r{<ul[^>]*>.*<li[^>]*>.*<ol[^>]*>.*<li[^>]*>.*Inner.*</li>.*</ol>.*</li>.*<li[^>]*>.*Last}m, html)
    assert_equal 1, html.scan('</ul>').size
    assert_equal 1, html.scan('</ol>').size
    assert_equal 3, html.scan('</li>').size
  end

  def test_list_environment_with_content_on_the_begin_line
    html = convert_body("\\begin{itemize}\\item Only\n\\end{itemize}")
    assert_includes html, '<li data-sourcepos="3:1-4:1">'
    assert_includes html, 'Only</p>'
  end

  def test_item_label_outside_a_description_list_is_kept
    html = convert_body("\\begin{itemize}\n\\item[$\\star$] Starred\n\\end{itemize}")
    assert_includes html, '<span data-tm-math="inline">\\star</span> Starred'
  end

  def test_command_starting_with_item_is_not_an_item
    html = convert_body('\\itemize is not an item')
    assert_includes html, '<span class="tm-unknown">\\itemize</span> is not an item'
  end

  def test_item_outside_a_list_degrades_to_a_bullet
    html = convert_body('\\item Orphan')
    assert_includes html, ' • Orphan'
  end

  # -- Source positions --------------------------------------------------------

  def test_source_positions_never_decrease_over_a_document
    source = File.read(File.join(TEX_DIR, 'showcase.tex'), encoding: 'UTF-8')
    positions = source_positions(convert(source))
    assert_operator positions.size, :>, 40
    starts = positions.map(&:first)
    starts.each_cons(2) do |a, b|
      assert_operator b, :>=, a, "start line #{b} follows #{a} in the fragment"
    end
    line_count = source.count("\n") + 1
    assert_operator positions.flatten.max, :<=, line_count
  end

  def test_every_block_element_carries_a_source_position
    html = convert_body(<<~LATEX.chomp)
      \\section{Head}
      Prose.

      \\begin{quote}
      Quoted.
      \\end{quote}
    LATEX
    html.scan(%r{<(h2|p|blockquote|ul|ol|dl|li|dd|table|tr|pre|div|figure|figcaption)\b[^>]*>}) do
      assert_includes Regexp.last_match(0), 'data-sourcepos=',
                      "block element without a source position: #{Regexp.last_match(0)}"
    end
  end

  def test_paragraph_position_spans_its_source_lines
    html = convert_body("One\ntwo\nthree")
    assert_includes html, '<p data-sourcepos="3:1-5:1">'
  end

  # -- Macros ------------------------------------------------------------------

  def test_macros_with_nested_braces_are_harvested
    html = convert_body('$\\R$', "\\newcommand{\\R}{\\mathbb{R}}\n")
    assert_includes html, '<script type="application/json" id="tm-katex-macros">' \
                          '{"\\\\mbox":"\\\\text","\\\\R":"\\\\mathbb{R}"}</script>'
  end

  def test_macros_with_arguments_are_harvested
    html = convert_body('$\\norm{x}$', "\\newcommand{\\norm}[1]{\\lVert #1 \\rVert}\n")
    assert_includes html, '"\\\\norm":"\\\\lVert #1 \\\\rVert"'
  end

  def test_macro_defined_without_braces_around_the_name_is_harvested
    html = convert_body('$\\Z$', "\\newcommand\\Z{\\mathbb{Z}}\n")
    assert_includes html, '"\\\\Z":"\\\\mathbb{Z}"'
  end

  def test_macro_body_with_a_script_end_tag_is_escaped_for_html
    diagnostics = []
    html = convert_body('$\\bad$', "\\newcommand{\\bad}{\\text{</script>}}\n",
                        diagnostics: diagnostics)
    assert_includes html, '\\u003c/script>'
    refute_includes html, '</script>}'
    assert_empty diagnostics
    script = html[%r{<script[^>]*>(.*)</script>}, 1]
    assert_equal({ '\\mbox' => '\\text', '\\bad' => '\\text{</script>}' }, JSON.parse(script))
  end

  def test_optional_argument_default_is_ignored_with_a_diagnostic
    diagnostics = []
    html = convert_body('text', "\\newcommand{\\pair}[2][1]{#1+#2}\n", diagnostics: diagnostics)
    refute_includes html, 'pair'
    assert_equal 1, diagnostics.size
    assert_match(/\Aline 2: .*optional argument default/, diagnostics.first)
  end

  def test_conditional_macro_body_is_ignored_with_a_diagnostic
    diagnostics = []
    html = convert_body('text', "\\newcommand{\\q}{\\ifx a b c \\fi}\n", diagnostics: diagnostics)
    refute_includes html, 'ifx'
    assert_match(/\Aline 2: .*not a KaTeX macro/, diagnostics.first)
  end

  def test_macro_body_containing_iff_is_not_mistaken_for_a_conditional
    html = convert_body('$\\eq$', "\\newcommand{\\eq}{\\iff}\n")
    assert_includes html, '"\\\\eq":"\\\\iff"'
  end

  def test_redefinition_keeps_the_first_definition_and_reports
    diagnostics = []
    html = convert_body('$\\R$', "\\newcommand{\\R}{\\mathbb{R}}\n\\newcommand{\\R}{\\mathrm{R}}\n",
                        diagnostics: diagnostics)
    assert_includes html, '"\\\\R":"\\\\mathbb{R}"'
    assert_match(/\Aline 3: .*redefined/, diagnostics.first)
  end

  def test_commented_out_macro_is_not_harvested
    html = convert_body('text', "% \\newcommand{\\R}{\\mathbb{R}}\n")
    refute_includes html, 'mathbb'
  end

  # KaTeX has no \mbox of its own, so the map aliases it to \text; without the
  # alias a formula containing \mbox degrades to raw source in error color.
  def test_macros_element_carries_the_default_aliases_without_any_definitions
    assert_includes convert_body('text'),
                    '<script type="application/json" id="tm-katex-macros">' \
                    '{"\\\\mbox":"\\\\text"}</script>'
  end

  def test_document_definition_overrides_a_default_alias
    html = convert_body('$\\mbox{x}$', "\\newcommand{\\mbox}{\\mathrm}\n")
    assert_includes html, '{"\\\\mbox":"\\\\mathrm"}</script>'
    refute_includes html, '"\\\\text"'
  end

  def test_math_containing_mbox_is_passed_through_unrewritten
    html = convert_body('The $I\\mbox{--}V$ curve.')
    assert_includes html, '<span data-tm-math="inline">I\\mbox{--}V</span>'
  end

  # -- Preamble metadata -------------------------------------------------------

  def test_maketitle_uses_the_preamble_metadata
    html = convert_body('\\maketitle', "\\title{The Title}\n\\author{A. Author}\n\\date{2026}\n")
    assert_includes html, '<header class="tm-title" data-sourcepos="6:1-6:1">'
    assert_includes html, '<h1 data-sourcepos="6:1-6:1">The Title</h1>'
    assert_includes html, '<p class="tm-authors" data-sourcepos="6:1-6:1">A. Author</p>'
    assert_includes html, '<p class="tm-date" data-sourcepos="6:1-6:1">2026</p>'
  end

  def test_preamble_produces_no_output_of_its_own
    html = convert_body('Body.', "\\usepackage{amsmath}\n\\title{Hidden}\n")
    refute_includes html, 'Hidden'
    refute_includes html, 'amsmath'
  end

  def test_title_declared_in_the_body_over_several_lines
    html = convert_body("\\title{A Long\nTitle}\n\\maketitle")
    assert_includes html, '<h1 data-sourcepos="5:1-5:1">A Long'
  end

  # -- Graceful degradation ----------------------------------------------------

  def test_unknown_environment_keeps_its_contents_in_a_labelled_block
    html = convert_body("\\begin{theorem}\nFor every $x$ there is a $y$.\n\\end{theorem}")
    assert_includes html, '<div class="tm-unknown" data-env="theorem" data-sourcepos="3:1-5:1">'
    assert_includes html, '<span data-tm-math="inline">x</span>'
  end

  def test_unknown_command_with_an_argument_keeps_the_argument
    html = convert_body('A \\textcolor{red}{bright idea} here.')
    assert_includes html, '<span class="tm-unknown" title="\\textcolor">red bright idea</span>'
  end

  def test_unknown_command_without_an_argument_stays_visible
    html = convert_body('A bare \\IEEEpubid command.')
    assert_includes html, '<span class="tm-unknown">\\IEEEpubid</span>'
  end

  def test_unknown_environment_name_is_escaped
    html = convert_body("\\begin{a<b}\ntext\n\\end{a<b}")
    assert_includes html, 'data-env="a&lt;b"'
  end

  # -- Tabular -----------------------------------------------------------------

  def test_tabular_column_alignment_follows_the_column_spec
    html = convert_body(<<~LATEX.chomp)
      \\begin{tabular}{lcr}
      \\hline
      a & b & c \\\\
      \\hline
      \\end{tabular}
    LATEX
    assert_includes html, '<table data-sourcepos="3:1-7:1"><tbody>'
    assert_includes html, '<tr data-sourcepos="5:1-5:1">'
    assert_includes html, '<td style="text-align:left">a</td>'
    assert_includes html, '<td style="text-align:center">b</td>'
    assert_includes html, '<td style="text-align:right">c</td>'
    assert_equal 1, html.scan('<tr ').size
  end

  def test_tabular_column_spec_with_modifiers_and_repetition
    html = convert_body(<<~LATEX.chomp)
      \\begin{tabular}{@{}>{\\raggedright}p{2cm}*{2}{c}@{\\extracolsep{\\fill}}r}
      a & b & c & d \\\\
      \\end{tabular}
    LATEX
    assert_includes html, '<td style="text-align:left">a</td>'
    assert_includes html, '<td style="text-align:center">b</td>'
    assert_includes html, '<td style="text-align:center">c</td>'
    assert_includes html, '<td style="text-align:right">d</td>'
  end

  def test_tabular_escaped_ampersand_does_not_split_cells
    html = convert_body("\\begin{tabular}{ll}\nAT\\&T & Bell \\\\\n\\end{tabular}")
    assert_includes html, '<td style="text-align:left">AT&amp;T</td>'
    assert_equal 2, html.scan('<td').size
  end

  def test_tabular_row_spanning_two_source_lines
    html = convert_body("\\begin{tabular}{ll}\na &\nb \\\\\n\\end{tabular}")
    assert_includes html, '<tr data-sourcepos="4:1-5:1">'
  end

  # -- Text level markup -------------------------------------------------------

  def test_font_commands
    html = convert_body('\\emph{a} \\textbf{b} \\texttt{c} \\textsc{d}')
    assert_includes html, '<em>a</em>'
    assert_includes html, '<strong>b</strong>'
    assert_includes html, '<code>c</code>'
    assert_includes html, '<span class="tm-sc">d</span>'
  end

  def test_tex_escapes_resolve_to_literals
    html = convert_body('50\\% of AT\\&T, \\$5, a\\_b, \\{x\\}, tie~here, break\\\\next')
    assert_includes html, '50% of AT&amp;T, $5, a_b, {x}, tie&nbsp;here, break<br>next'
  end

  def test_quotes_and_dashes
    html = convert_body("``double'' and `single', en--dash, em---dash")
    assert_includes html, '“double” and ‘single’, en–dash, em—dash'
  end

  def test_html_metacharacters_are_escaped
    html = convert_body('a < b & c > d "quoted"')
    assert_includes html, 'a &lt; b &amp; c &gt; d &quot;quoted&quot;'
  end

  def test_url_and_href
    html = convert_body('\\url{https://example.com} and \\href{https://katex.org}{KaTeX}')
    assert_includes html, '<a href="https://example.com">https://example.com</a>'
    assert_includes html, '<a href="https://katex.org">KaTeX</a>'
  end

  def test_scripting_urls_do_not_become_links
    html = convert_body('\\href{javascript:alert(1)}{Click me}')
    assert_includes html, '<span class="tm-unknown">Click me</span>'
    refute_includes html, '<a href'
  end

  def test_references_and_citations_are_inert_placeholders
    html = convert_body('See~\\ref{sec:x}, \\eqref{eq:y} and \\cite{knuth1984}.')
    assert_includes html, '<span class="tm-ref">(ref: sec:x)</span>'
    assert_includes html, '<span class="tm-ref">(eqref: eq:y)</span>'
    assert_includes html, '<span class="tm-ref">[knuth1984]</span>'
  end

  def test_label_is_dropped
    html = convert_body("\\section{Head}\n\\label{sec:head}\nText.")
    refute_includes html, 'sec:head'
    assert_includes html, '<h2 data-sourcepos="3:1-3:1">Head</h2>'
  end

  def test_input_becomes_a_marker_line
    html = convert_body('\\input{chapters/one}')
    assert_includes html, '<p class="tm-marker" data-sourcepos="3:1-3:1">' \
                          '⋯ \\input{chapters/one} — not inlined</p>'
  end

  def test_comments_are_stripped_and_escaped_percent_survives
    html = convert_body('Keep 100\\% of this % drop this')
    assert_includes html, 'Keep 100% of this'
    refute_includes html, 'drop this'
  end

  def test_headings_map_to_levels
    html = convert_body("\\part{P}\n\\section{S}\n\\subsection{SS}\n\\subsubsection*{SSS}\n" \
                        "\\paragraph{P4}\n\\subparagraph{P5}")
    %w[h1 h2 h3 h4 h5 h6].each_with_index do |tag, i|
      assert_includes html, "<#{tag} data-sourcepos=\"#{i + 3}:1-#{i + 3}:1\">"
    end
  end

  def test_quote_and_abstract_become_blockquotes
    html = convert_body("\\begin{abstract}\nSummary.\n\\end{abstract}\n\n" \
                        "\\begin{quote}\nQuoted.\n\\end{quote}")
    assert_includes html, '<blockquote class="tm-abstract" data-sourcepos="3:1-5:1">'
    assert_includes html, '<blockquote data-sourcepos="7:1-9:1">'
  end

  def test_verbatim_becomes_a_preformatted_block
    html = convert_body("\\begin{verbatim}\nline one\nline two\n\\end{verbatim}")
    assert_includes html, "<pre data-sourcepos=\"3:1-6:1\"><code>line one\nline two</code></pre>"
  end

  def test_lstlisting_options_on_the_following_line_are_skipped
    html = convert_body("\\begin{lstlisting}\n[language=C]\nint main() { }\n\\end{lstlisting}")
    assert_includes html, '<code>int main() { }</code>'
    refute_includes html, 'language=C'
  end

  def test_verbatim_content_starting_with_a_bracket_is_kept
    html = convert_body("\\begin{verbatim}\n[not an option]\n\\end{verbatim}")
    assert_includes html, '<code>[not an option]</code>'
  end

  # -- Figures -----------------------------------------------------------------

  def test_raster_and_pdf_figures_become_images
    html = convert_body("\\begin{figure}\n\\includegraphics[width=2cm]{a.png}\n" \
                        "\\includegraphics{b.PDF}\n\\caption{Two.}\n\\end{figure}")
    assert_includes html, '<img src="a.png" alt="a.png">'
    assert_includes html, '<img src="b.PDF" alt="b.PDF">'
    assert_includes html, '<figcaption data-sourcepos="6:1-6:1">Two.</figcaption>'
    assert_includes html, '<figure data-sourcepos="3:1-7:1">'
  end

  def test_postscript_figures_degrade_to_a_placeholder
    html = convert_body('\\includegraphics{dir/plot.eps}')
    assert_includes html, '<span class="tm-image-placeholder">🖼 plot.eps (EPS — not previewable)</span>'
    refute_includes html, '<img'
  end

  def test_extensionless_path_resolves_through_the_injected_callable
    asked = []
    exists = lambda do |path|
      asked << path
      path == 'figures/plot.jpg'
    end
    html = convert_body('\\includegraphics{figures/plot}', image_exists: exists)
    assert_includes html, '<img src="figures/plot.jpg" alt="figures/plot">'
    assert_equal %w[figures/plot.pdf figures/plot.png figures/plot.jpg], asked
  end

  def test_extensionless_path_prefers_pdf_when_several_candidates_exist
    html = convert_body('\\includegraphics{plot}', image_exists: ->(_) { true })
    assert_includes html, '<img src="plot.pdf" alt="plot">'
  end

  def test_extensionless_path_without_a_resolver_falls_back_to_png
    html = convert_body('\\includegraphics{plot}')
    assert_includes html, '<img src="plot.png" alt="plot">'
  end

  def test_extensionless_path_with_a_dotted_directory_is_still_extensionless
    html = convert_body('\\includegraphics{v1.2/plot}', image_exists: ->(_) { false })
    assert_includes html, '<img src="v1.2/plot.png" alt="v1.2/plot">'
  end

  # -- minipage ----------------------------------------------------------------

  def test_minipage_renders_its_contents_without_a_wrapper
    html = convert_body('\\begin{minipage}[t]{0.5\\hsize}text\\end{minipage}')
    assert_includes html, '<p data-sourcepos="3:1-3:1">text</p>'
    refute_includes html, 'tm-unknown'
    refute_includes html, 'hsize'
    refute_includes html, '0.5'
  end

  def test_minipages_inside_a_figure_keep_their_graphics
    html = convert_body(<<~LATEX.chomp)
      \\begin{figure}
      \\begin{minipage}[t]{0.5\\hsize}
      \\includegraphics{left.png}
      \\end{minipage}
      \\begin{minipage}[b]{0.5\\hsize}
      \\includegraphics{right.eps}
      \\end{minipage}
      \\caption{Two panels.}
      \\end{figure}
    LATEX
    assert_includes html, '<figure data-sourcepos="3:1-11:1">'
    assert_includes html, '<img src="left.png" alt="left.png">'
    assert_includes html, '🖼 right.eps (EPS — not previewable)'
    assert_includes html, '<figcaption data-sourcepos="10:1-10:1">Two panels.</figcaption>'
    refute_includes html, 'tm-unknown'
    refute_includes html, 'hsize'
    assert_equal 1, html.scan('<figure ').size
  end

  def test_minipage_width_argument_with_nested_braces_is_swallowed
    html = convert_body("\\begin{minipage}{\\myhalf{\\columnwidth}}\nBody.\n\\end{minipage}")
    assert_includes html, '<p data-sourcepos="4:1-4:1">Body.</p>'
    refute_includes html, 'myhalf'
    refute_includes html, 'columnwidth'
  end

  def test_minipage_width_on_a_later_line_degrades_without_losing_content
    html = convert_body("\\begin{minipage}\n{0.5\\hsize}\nBody.\n\\end{minipage}")
    assert_includes html, 'Body.'
    refute_includes html, 'data-env="minipage"'
  end

  # A table cell is rendered by the inline path, where the block machinery
  # never runs: the environment names must not leak into the cell text.
  def test_minipages_inside_a_tabular_cell_keep_only_their_contents
    html = convert_body(<<~LATEX.chomp)
      \\begin{tabular}{lr}
      \\begin{minipage}{0.5\\hsize}
      \\includegraphics{left.eps}
      \\end{minipage} &
      \\begin{minipage}{0.5\\hsize}
      \\includegraphics{right.eps}
      \\end{minipage} \\\\
      \\end{tabular}
    LATEX
    assert_includes html, '🖼 left.eps (EPS — not previewable)'
    assert_includes html, '🖼 right.eps (EPS — not previewable)'
    refute_includes html, 'tm-unknown'
    refute_includes html, 'hsize'
    refute_includes html, 'minipage'
    assert_equal 1, html.scan('<tr ').size
    assert_equal 2, html.scan('<td').size
  end

  def test_center_inside_a_tabular_cell_keeps_only_its_contents
    html = convert_body("\\begin{tabular}{c}\n\\begin{center}Centered\\end{center} \\\\\n\\end{tabular}")
    assert_includes html, '<td style="text-align:center">Centered</td>'
    refute_includes html, 'center<'
    refute_includes html, '>center'
    refute_includes html, 'tm-unknown'
  end

  def test_inline_minipage_arguments_are_swallowed_inside_a_cell
    html = convert_body("\\begin{tabular}{l}\n" \
                        "\\begin{minipage}[t]{0.3\\linewidth}text\\end{minipage} \\\\\n" \
                        '\\end{tabular}')
    assert_includes html, '<td style="text-align:left">text</td>'
    refute_includes html, 'tm-unknown'
    refute_includes html, 'linewidth'
  end

  def test_unknown_command_with_an_argument_still_shows_it_inside_a_cell
    html = convert_body("\\begin{tabular}{l}\n\\textcolor{red}{bright} \\\\\n\\end{tabular}")
    assert_includes html, '<span class="tm-unknown" title="\\textcolor">red bright</span>'
  end

  # -- \if0 folding ------------------------------------------------------------

  def test_if0_block_is_folded_into_a_marker
    html = convert_body("Before.\n\n\\if0\ndropped one\ndropped two\n\\fi\n\nAfter.")
    refute_includes html, 'dropped'
    assert_includes html, '<p class="tm-marker" data-sourcepos="5:1-8:1">⋯ \\if0 — 4 lines hidden</p>'
    assert_includes html, '<p data-sourcepos="10:1-10:1">After.</p>'
  end

  def test_if0_else_hides_the_first_branch_and_renders_the_second
    html = convert_body("\\if0\ndropped\n\\else\nvisible\n\\fi\n\nAfter.")
    refute_includes html, 'dropped'
    assert_includes html, '<p class="tm-marker" data-sourcepos="3:1-5:1">⋯ \\if0 — 3 lines hidden</p>'
    assert_includes html, '<p data-sourcepos="6:1-7:1">visible'
    refute_includes html, '\\fi'
    refute_includes html, 'tm-unknown'
  end

  def test_nested_conditional_does_not_end_the_hidden_region_early
    html = convert_body("\\if0\n\\ifnum\\value{page}>1 dropped one\\fi\ndropped two\n\\fi\nAfter.")
    refute_includes html, 'dropped'
    assert_includes html, '⋯ \\if0 — 4 lines hidden'
    assert_includes html, '<p data-sourcepos="7:1-7:1">After.</p>'
  end

  def test_if0_closed_on_its_own_line_folds_a_single_line
    html = convert_body('\\if0 dropped \\fi visible')
    assert_includes html, '<p class="tm-marker" data-sourcepos="3:1-3:1">⋯ \\if0 — 1 line hidden</p>'
    refute_includes html, 'dropped'
    assert_includes html, 'visible'
  end

  def test_unterminated_if0_folds_to_the_end_of_the_file_with_a_diagnostic
    diagnostics = []
    html = convert("\\begin{document}\n\\if0\ndropped\n", diagnostics: diagnostics)
    refute_includes html, 'dropped'
    assert_includes html, '<p class="tm-marker" data-sourcepos="2:1-4:1">⋯ \\if0 — 3 lines hidden</p>'
    assert_equal ['line 2: \\if0 was not closed before the end of the file'], diagnostics
  end

  def test_inline_if0_stays_a_dimmed_literal
    html = convert_body('Some \\if0 text stays inline.')
    assert_includes html, 'Some <span class="tm-unknown">\\if</span>0 text stays inline.'
    refute_includes html, 'tm-marker'
  end

  # -- Diagnostics -------------------------------------------------------------

  def test_unterminated_environment_reports_and_still_renders
    diagnostics = []
    html = convert("\\begin{document}\n\\begin{itemize}\n\\item Kept\n", diagnostics: diagnostics)
    assert_includes html, 'Kept'
    assert_includes html, '</ul>'
    assert_equal ['line 2: \\begin{itemize} was not closed before the end of the file'], diagnostics
  end

  def test_unterminated_verbatim_reports_and_still_renders
    diagnostics = []
    html = convert("\\begin{document}\n\\begin{verbatim}\nkept\n", diagnostics: diagnostics)
    assert_includes html, '<code>kept'
    assert_equal 1, diagnostics.size
  end

  def test_stray_end_reports_and_degrades_to_text
    diagnostics = []
    html = convert_body('\\end{itemize}', diagnostics: diagnostics)
    assert_equal ['line 3: \\end{itemize} without a matching \\begin'], diagnostics
    assert_includes html, 'itemize'
  end

  def test_diagnostics_are_optional
    assert_includes convert_body('\\end{itemize}'), 'itemize'
  end

  # -- Whole document ----------------------------------------------------------

  def test_document_without_begin_document_is_treated_as_body
    html = convert("Just prose.\n")
    assert_includes html, '<p data-sourcepos="1:1-1:1">Just prose.</p>'
  end

  def test_empty_input
    assert_equal '', convert('')
  end

  def test_golden_showcase_fragment
    source = File.read(File.join(TEX_DIR, 'showcase.tex'), encoding: 'UTF-8')
    exists = ->(path) { File.file?(File.join(TEX_DIR, path)) }
    html = convert(source, image_exists: exists)

    if ENV['UPDATE_GOLDEN']
      File.write(GOLDEN, html, encoding: 'UTF-8')
      skip "regenerated #{GOLDEN}"
    end

    expected = File.read(GOLDEN, encoding: 'UTF-8')
    assert_equal expected, html, 'run with UPDATE_GOLDEN=1 to accept the new output'
  end

  # -- Performance (§3.3) ------------------------------------------------------

  def test_converts_five_thousand_lines_in_under_a_hundred_milliseconds
    source = synthetic_document(5000)
    assert_operator source.count("\n"), :>=, 5000
    convert(source) # warm up the interpreter caches
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    html = convert(source)
    elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
    refute_empty html
    assert_operator elapsed, :<, 100, format('conversion took %.1f ms', elapsed)
  end

  def synthetic_document(lines)
    source = +"\\documentclass{article}\n\\newcommand{\\R}{\\mathbb{R}}\n\\begin{document}\n"
    section = <<~LATEX
      \\section{Section with $\\R$ and \\emph{markup}}

      A paragraph of prose with inline math $\\int_0^1 f(x)\\,dx$, a
      citation~\\cite{knuth1984}, an escape 50\\%, and ``quotes''.

      \\begin{itemize}
      \\item First item with \\textbf{bold} text.
      \\item Second item.
      \\end{itemize}

      \\begin{equation}
        E = mc^2
      \\end{equation}

      \\begin{tabular}{lcr}
      \\hline
      a & b & c \\\\
      d & e & f \\\\
      \\hline
      \\end{tabular}

      \\begin{verbatim}
      literal $text$ % here
      \\end{verbatim}

    LATEX
    source << section while source.count("\n") < lines
    source << "\\end{document}\n"
  end
end
