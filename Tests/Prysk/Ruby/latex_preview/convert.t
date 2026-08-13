-- Setup -----------------------------------------------------------------------

  $ source "${TESTDIR}/setup.sh"

-- Test ------------------------------------------------------------------------

The converter reads the whole buffer from standard input and writes an HTML
fragment to standard output

  $ printf '%s\n' '\documentclass{article}' '\begin{document}' \
  > '\section{Heading}' 'Prose with $x^2$ math.' '\end{document}' |
  > latex_preview.rb
  <h2 data-sourcepos="3:1-3:1">Heading</h2>
  <p data-sourcepos="4:1-4:1">Prose with <span data-tm-math="inline">x^2</span> math.</p>

Preamble macros are forwarded to KaTeX in an HTML safe JSON element

  $ printf '%s\n' '\newcommand{\R}{\mathbb{R}}' '\begin{document}' '$\R$' |
  > latex_preview.rb
  <script type="application/json" id="tm-katex-macros">{"\\R":"\\mathbb{R}"}</script>
  <p data-sourcepos="3:1-3:1"><span data-tm-math="inline">\R</span></p>

Diagnostics go to standard error and the fragment is still written. The exit
status stays zero: a failure would show up as a “[1]” line below the command

  $ printf '%s\n' '\begin{document}' '\begin{itemize}' '\item Kept' |
  > latex_preview.rb > fragment.html
  line 2: \begin{itemize} was not closed before the end of the file
  $ grep -c 'Kept' fragment.html
  1

The showcase fixture converts to the recorded fragment. The working directory
is the document directory, which is how an extensionless \includegraphics
resolves against the file system

  $ cd "${TEX_DIRECTORY}"
  $ latex_preview.rb < showcase.tex | diff - "${GOLDEN_FRAGMENT}"
