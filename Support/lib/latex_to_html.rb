# frozen_string_literal: true

# LaTeX → HTML fragment converter for the TextMate live preview.
#
# The authoritative specification is `LATEX_PREVIEW_DESIGN.md` §1 (the shared
# fragment contract) and §3 (this converter) in the TextMate repository.
#
# The converter is a line-oriented single pass with a small block stack (list
# nesting, environments). **It is not a TeX engine.** Explicit non-goals:
# general macro expansion, counters and numbering, cross-reference resolution,
# BibTeX, inlining of `\input`/`\include`, TikZ/pgf, float placement.
#
# Unknown constructs degrade gracefully — visible text is never silently
# deleted, it is emitted inert and dimmed instead.
#
# This file performs no IO and reads no environment variables: everything the
# converter cannot know (whether an image file exists) arrives as an injected
# callable, so the whole thing is unit-testable. `Support/bin/latex_preview.rb`
# is the stdin → stdout wrapper the preview pane actually runs.

require 'json'

module LatexToHtml
  # `\begin{env}` → KaTeX wrapper environment (nil = no wrapper needed).
  DISPLAY_ENVS = {
    'equation' => nil, 'displaymath' => nil, 'math' => nil,
    'align' => 'aligned', 'alignat' => 'aligned', 'flalign' => 'aligned',
    'gather' => 'gathered', 'multline' => 'gathered', 'eqnarray' => 'aligned'
  }.freeze
  VERBATIM_ENVS = %w[verbatim Verbatim lstlisting minted alltt].freeze
  # Verbatim environments whose first line may carry an option group.
  OPTION_VERBATIM_ENVS = %w[Verbatim lstlisting minted].freeze
  LIST_ENVS   = { 'itemize' => 'ul', 'enumerate' => 'ol', 'description' => 'dl' }.freeze
  QUOTE_ENVS  = %w[quote quotation verse abstract].freeze
  FIGURE_ENVS = %w[figure figure* table table* wrapfigure sidewaysfigure SCfigure].freeze

  HEADING_LEVELS = {
    'part' => 1, 'chapter' => 1, 'section' => 2, 'subsection' => 3,
    'subsubsection' => 4, 'paragraph' => 5, 'subparagraph' => 6
  }.freeze

  # Text-level commands → [tag, attributes].
  TEXT_CMDS = {
    'emph' => %w[em], 'textit' => %w[em], 'textsl' => %w[em],
    'textbf' => %w[strong], 'texttt' => %w[code], 'underline' => %w[u],
    'textsc' => ['span', ' class="tm-sc"'], 'textsf' => %w[span],
    'textrm' => %w[span], 'textnormal' => %w[span], 'mbox' => %w[span],
    'text' => %w[span]
  }.freeze

  REF_CMDS = %w[ref eqref pageref cref Cref autoref cite citep citet
                citeauthor citeyear].freeze

  # Declarations and spacing that produce no visible text: dropped without a trace.
  NOOP_CMDS = %w[
    centering raggedright raggedleft noindent indent par relax protect
    smallskip medskip bigskip vfill hfill newpage clearpage cleardoublepage
    normalsize small footnotesize scriptsize tiny large Large LARGE huge Huge
    itshape bfseries ttfamily rmfamily sffamily upshape mdseries
    makeatletter makeatother frenchspacing sloppy fussy ignorespaces
    IEEEpeerreviewmaketitle qed leavevmode
  ].freeze
  NOOP_CMDS_1ARG = %w[vspace hspace vspace* hspace* label pagestyle thispagestyle
                      pagenumbering linespread include only hyphenation nocite].freeze
  NOOP_CMDS_2ARG = %w[setlength addtolength setcounter renewcommand providecommand
                      newenvironment renewenvironment].freeze

  # `\<char>` sequences that stand for a literal character.
  ESCAPED_LITERALS = %w[% $ & _ { } #].freeze
  # `\<char>` spacing commands that stand for a space.
  SPACING_LITERALS = [' ', ',', ';', ':'].freeze

  # Extensions tried, in order, for an extensionless \includegraphics path.
  IMAGE_EXTENSIONS = %w[.pdf .png .jpg .jpeg].freeze
  # PDF renders natively inside <img> in WKWebView; PostScript does not render
  # anywhere on modern macOS, so it is the only placeholder case.
  UNRENDERABLE_IMAGE_EXTENSIONS = %w[.eps .ps].freeze

  # Aliases seeded into the KaTeX macros map (§1.3) for commands the vendored
  # KaTeX does not implement but can express through one it does. `\mbox` has
  # no KaTeX implementation at all, so `$I\mbox{--}V$` would degrade to raw
  # source in error color; expanded to `\text` it renders. The map is only an
  # instruction to KaTeX — the math source itself is never rewritten — and a
  # document's own `\newcommand` of the same name overrides the entry.
  DEFAULT_MACROS = { '\mbox' => '\text' }.freeze

  # `\newcommand` bodies KaTeX cannot take: TeX primitives and conditionals.
  # Spelled out rather than matched by prefix so that legitimate math such as
  # `\iff` is not mistaken for a conditional.
  UNSUPPORTED_MACRO_BODY = /\\(?:newcommand|renewcommand|providecommand|def|let|
                              csname|expandafter|noexpand|ifx|ifnum|ifdim|ifcase|
                              ifthenelse|ifdefined|iftrue|iffalse|ifmmode|else|fi)
                            (?![A-Za-z])/x.freeze

  ESCAPES = { '&' => '&amp;', '<' => '&lt;', '>' => '&gt;', '"' => '&quot;' }.freeze
  # §1.3: the macros map lives in a raw-text <script>, so HTML escaping is not
  # enough — a `</script>` inside a macro body would end the element.
  JSON_ESCAPES = { '<' => '\u003c', "\u2028" => '\u2028', "\u2029" => '\u2029' }.freeze

  # Conditional tokens tracked while folding an `\if0 … \fi` region. `\if`
  # followed by letters is one opener (`\if0`, `\ifnum`, `\ifx`, …); `\fi` and
  # `\else` must not match the start of a longer control word (`\fill`).
  CONDITIONAL_SCAN = /\\(?:if[A-Za-z]*|else(?![A-Za-z])|fi(?![A-Za-z]))/.freeze

  # Characters that interrupt a run of plain text in `inline`.
  PLAIN_STOP = /[\\$~`'\-{}]/.freeze
  # A run of text-free commands allowed in front of \begin and \end.
  NOOP_PREFIX = '((?:\\\\[A-Za-z]+\s*)*)'
  ROW_SEPARATOR = /\\\\(?:\[[^\]]*\])?|\\tabularnewline/.freeze
  SCRIPT_URL = %r{\A\s*(?:javascript|data|vbscript):}i.freeze
  RULE_CMDS = /\\(?:hline|toprule|midrule|bottomrule|cline\{[^}]*\})/.freeze

  # Convert +src+ — the full buffer as UTF-8 — into an HTML fragment.
  #
  # image_exists: optional callable receiving a document-relative path and
  #               returning true when that file exists. Used to resolve an
  #               extensionless `\includegraphics{fig}`; the library itself
  #               never touches the file system.
  # diagnostics:  optional array; one human readable note per problem is
  #               appended to it. Diagnostics never suppress the fragment.
  def self.convert(src, image_exists: nil, diagnostics: nil)
    converter = Converter.new(src, image_exists: image_exists)
    html = converter.run
    diagnostics.concat(converter.diagnostics) if diagnostics
    html
  end

  class Converter
    attr_reader :diagnostics

    def initialize(src, image_exists: nil)
      @src = src
      @image_exists = image_exists
      @diagnostics = []
      @bufs = [+'']        # output stack; a container writes into its own buffer
      @meta = {}           # \title, \author, \date
      @macros = {}         # simple \newcommand definitions, forwarded to KaTeX
      @stack = []          # open containers
      @para = nil          # {line:, text:} of the paragraph being accumulated
      @mode = nil          # :verbatim | :dispmath | :tabular | :metacmd | :iffold
      @acc = nil           # accumulator state for @mode
      @pending_fi = 0      # \fi tokens closing an \if0 whose \else branch shows
    end

    def run
      lines = @src.split("\n", -1)
      body_start = harvest_preamble(lines)
      # The document's own definitions win over the seeded aliases. An empty
      # buffer still produces an empty fragment, macros map included.
      @macros = DEFAULT_MACROS.merge(@macros)
      emit_macros unless @src.empty?

      index = body_start
      while index < lines.size
        process_line(lines[index], index + 1)
        index += 1
      end
      finish(lines.size)
      @bufs.first
    end

    private

    # The buffer the converter is currently writing into.
    def out
      @bufs.last
    end

    def diagnostic(line, message)
      @diagnostics << (line ? "line #{line}: #{message}" : message)
    end

    # Flush whatever is still open at end of file: an unterminated construct
    # still shows its content, with a diagnostic.
    def finish(last_line)
      case @mode
      when :verbatim
        diagnostic(@acc[:line], "\\begin{#{@acc[:env]}} was not closed before the end of the file")
        emit_verbatim(last_line)
      when :dispmath
        diagnostic(@acc[:line], 'display math was not closed before the end of the file')
        emit_display(@acc[:buf].join("\n"), @acc[:line], last_line, wrapper: @acc[:wrapper])
      when :tabular
        diagnostic(@acc[:line], '\\begin{tabular} was not closed before the end of the file')
        emit_tabular(last_line)
      when :metacmd
        diagnostic(@acc[:line], "\\#{@acc[:key]} braces are unbalanced")
        buffered = @acc[:buf]
        @mode = @acc = nil
        add_para(buffered, last_line)
      when :iffold
        diagnostic(@acc[:line], '\\if0 was not closed before the end of the file')
        emit_iffold(last_line)
      end
      @mode = @acc = nil
      flush_para(last_line)
      close_all(last_line)
      # Insurance against a container leaking a buffer: never lose output.
      while @bufs.size > 1
        inner = @bufs.pop
        out << inner
      end
    end

    # ---------- preamble ----------

    # Everything before \begin{document} produces no output; harvest \title,
    # \author, \date and simple \newcommand definitions with the same balanced
    # brace reader the body uses, so \newcommand{\R}{\mathbb{R}} survives.
    # Returns the 0-based index of the first body line.
    def harvest_preamble(lines)
      doc = lines.index { |line| strip_comment(line).include?('\begin{document}') }
      return 0 unless doc

      # Comment stripping keeps the line count, so preamble string offsets map
      # straight onto source line numbers for diagnostics.
      pre = lines[0...doc].map { |line| strip_comment(line) }.join("\n")
      harvest_meta(pre)
      harvest_macros(pre)
      doc + 1
    end

    def harvest_meta(pre)
      %w[title author date].each do |key|
        i = pre.index("\\#{key}{")
        next unless i

        body, = read_braced(pre, i + key.length + 1)
        @meta[key] = body if body
      end
    end

    # \newcommand{\x}{body} and \newcommand{\x}[n]{body} only. Optional
    # argument defaults, conditionals, primitives and redefinitions are ignored
    # with a diagnostic (§3.2). KaTeX infers the arity from #1…#9 in the body,
    # so [n] is parsed but not stored.
    def harvest_macros(pre)
      pos = 0
      while (i = pre.index('\newcommand', pos))
        pos = i + '\newcommand'.length
        pos += 1 if pre[pos] == '*'
        name, pos = read_macro_name(pre, pos)
        unless name
          diagnostic(line_of(pre, i), '\newcommand name could not be read, ignored')
          next
        end
        if (m = pre.match(/\G\[\s*(\d)\s*\]/, pos))
          pos += m[0].length
        end
        if pre[pos] == '['
          diagnostic(line_of(pre, i), "\\newcommand #{name} has an optional argument default, ignored")
          next
        end
        body, after = read_braced(pre, pos)
        unless body
          diagnostic(line_of(pre, i), "\\newcommand #{name} has no readable body, ignored")
          next
        end
        pos = after
        if UNSUPPORTED_MACRO_BODY =~ body
          diagnostic(line_of(pre, i), "\\newcommand #{name} body is not a KaTeX macro, ignored")
        elsif @macros.key?(name)
          diagnostic(line_of(pre, i), "\\newcommand #{name} redefined, later definition ignored")
        else
          @macros[name] = body
        end
      end
    end

    # \newcommand{\x} and \newcommand\x are both allowed.
    def read_macro_name(text, pos)
      if text[pos] == '{'
        name, after = read_braced(text, pos)
        name = name.strip if name
        return [nil, after] unless name && name.length > 1 && name.start_with?('\\')

        [name, after]
      elsif text[pos] == '\\' && (m = text.match(/\G\\[A-Za-z]+/, pos))
        [m[0], pos + m[0].length]
      else
        [nil, pos]
      end
    end

    def emit_macros
      json = JSON.generate(@macros).gsub(/[<\u2028\u2029]/) { |c| JSON_ESCAPES[c] }
      out << %(<script type="application/json" id="tm-katex-macros">#{json}</script>\n)
    end

    def line_of(text, index)
      text[0...index].count("\n") + 1
    end

    # ---------- main loop ----------

    def process_line(line, n)
      case @mode
      when :verbatim then return verbatim_line(line, n)
      when :dispmath then return dispmath_line(line, n)
      when :tabular  then return tabular_line(line, n)
      when :metacmd  then return metacmd_line(line, n)
      when :iffold   then return iffold_line(line, n)
      end

      line = strip_comment(line)
      s = line.strip
      return flush_para(n - 1) if s.empty?

      return if block_math(s, n) || block_command(s, n)

      add_para(line, n)
    end

    # Display math in block position: $$…$$ and \[…\].
    def block_math(s, n)
      if s.start_with?('$$')
        rest = s[2..-1].to_s
        if rest.strip.empty?
          begin_dispmath('$$', '', n)
        elsif rest.end_with?('$$')
          emit_display(rest[0...-2], n, n)
        else
          begin_dispmath('$$', rest, n)
        end
        return true
      end
      if s.start_with?('\[')
        rest = s[2..-1].to_s
        if (e = rest.index('\]'))
          emit_display(rest[0...e], n, n)
        else
          begin_dispmath('\]', rest, n)
        end
        return true
      end
      false
    end

    # Line-leading commands with block semantics. Returns true when handled.
    def block_command(s, n)
      if (m = s.match(/\A#{NOOP_PREFIX}\\begin\{([^}]+)\}(.*)\z/om)) && noop_prefix?(m[1])
        begin_env(m[2], m[3], n)
      elsif (m = s.match(/\A#{NOOP_PREFIX}\\end\{([^}]+)\}(.*)\z/om)) && noop_prefix?(m[1])
        end_env(m[2], n)
        tail = m[3].strip
        process_line(tail, n) unless tail.empty?
      elsif s.start_with?('\if0')
        begin_iffold(s, n)
      elsif (m = s.match(/\A\\(#{HEADING_LEVELS.keys.join('|')})\*?\s*(?=\{)/o))
        heading(m, s, n)
      elsif caption(s, n)
        nil # emitted by #caption
      elsif s.start_with?('\maketitle')
        flush_para(n - 1)
        emit_maketitle(n)
      elsif (m = s.match(/\A\\(title|author|date)\s*(?=\{)/))
        # IEEE and Springer styles put these after \begin{document}; the
        # argument routinely spans lines, so accumulate until it balances.
        flush_para(n - 1)
        @mode = :metacmd
        @acc = { key: m[1], line: n, buf: s[m[0].length..-1].to_s }
        metacmd_line(nil, n)
      elsif (m = s.match(/\A\\item(?![A-Za-z])(?:\[([^\]]*)\])?\s*(.*)\z/m))
        item(m[1], m[2], n)
      elsif (m = s.match(/\A\\(input|include)\{([^}]*)\}/))
        flush_para(n - 1)
        marker(%(⋯ \\#{m[1]}{#{esc(m[2])}} — not inlined), n)
      elsif s.start_with?('\tableofcontents', '\listoffigures', '\listoftables',
                          '\printbibliography') || s.start_with?('\bibliography')
        flush_para(n - 1)
        marker("⋯ #{esc(s.split('{').first)}", n)
      elsif (m = s.match(/\A\\bibitem(?:\[[^\]]*\])?\{([^}]*)\}\s*(.*)\z/m))
        item(nil, m[2], n, html_prefix: %(<span class="tm-ref">[#{esc(m[1])}]</span> ))
      elsif s.start_with?('\appendix', '\frontmatter', '\mainmatter', '\backmatter')
        nil # structural, no output
      else
        return false
      end
      true
    end

    # `\par\end{centering}` and `\centering\begin{tabular}` are common in
    # generated documents; a run of commands that produce no text may precede
    # \begin and \end without hiding them.
    def noop_prefix?(prefix)
      prefix.empty? || prefix.scan(/\\([A-Za-z]+)/).flatten.all? { |c| NOOP_CMDS.include?(c) }
    end

    def heading(match, s, n)
      flush_para(n - 1)
      title, after = read_braced(s, match[0].length)
      level = HEADING_LEVELS[match[1]]
      out << %(<h#{level} data-sourcepos="#{n}:1-#{n}:1">#{inline(title.to_s, n)}</h#{level}>\n)
      tail = after ? s[after..-1].to_s.strip : ''
      add_para(tail, n) unless tail.empty?
    end

    # A \caption on its own line becomes a block level <figcaption>. One that
    # spans lines falls back to paragraph accumulation (the inline handler
    # renders it), so the text is never lost.
    def caption(s, n)
      m = s.match(/\A\\caption(?:\[[^\]]*\])?\s*(?=\{)/)
      return false unless m

      arg, after = read_braced(s, m[0].length)
      return false unless arg

      flush_para(n - 1)
      out << %(<figcaption data-sourcepos="#{n}:1-#{n}:1">#{inline(arg, n)}</figcaption>\n)
      tail = s[after..-1].to_s.strip
      process_line(tail, n) unless tail.empty?
      true
    end

    def marker(html, from, to = from)
      out << %(<p class="tm-marker" data-sourcepos="#{from}:1-#{[to, from].max}:1">#{html}</p>\n)
    end

    # ---------- paragraphs ----------

    # +prefix+ is ready made HTML placed in front of the paragraph text (the
    # \bibitem key), so that it ends up inside the <p> rather than beside it.
    def add_para(text, n, prefix: nil)
      if @para
        @para[:text] << "\n" << text
      else
        @para = { line: n, text: text.dup, prefix: prefix }
      end
    end

    def flush_para(endline)
      return unless @para

      html = inline(@para[:text], @para[:line])
      prefix = @para[:prefix]
      unless html.strip.empty? && prefix.nil?
        from = @para[:line]
        out << %(<p data-sourcepos="#{from}:1-#{[endline, from].max}:1">#{prefix}#{html}</p>\n)
      end
      @para = nil
    end

    # ---------- environments ----------

    def begin_env(env, rest, n)
      flush_para(n - 1)
      base = env.sub(/\*\z/, '')

      if VERBATIM_ENVS.include?(base)
        @mode = :verbatim
        @acc = { env: env, line: n, buf: [] }
      elsif DISPLAY_ENVS.key?(base)
        begin_dispmath("\\end{#{env}}", rest, n, wrapper: DISPLAY_ENVS[base])
      elsif LIST_ENVS.key?(base)
        open_env(:list, env, LIST_ENVS[base], n, rest, strip_optional: true)
      elsif QUOTE_ENVS.include?(base)
        attrs = base == 'abstract' ? ' class="tm-abstract"' : ''
        open_env(:quote, env, 'blockquote', n, rest, attrs: attrs, strip_optional: true)
      elsif FIGURE_ENVS.include?(base)
        open_env(:figure, env, 'figure', n, rest, strip_optional: true)
      elsif base == 'center' || base == 'centering'
        open_env(:center, env, 'div', n, rest, attrs: ' class="tm-center"', strip_optional: true)
      elsif base == 'minipage'
        begin_minipage(env, rest, n)
      elsif base == 'tabular'
        begin_tabular(env, rest, n)
      elsif base == 'thebibliography'
        out << %(<h2 data-sourcepos="#{n}:1-#{n}:1">References</h2>\n)
        open_env(:list, env, 'ol', n, '', attrs: ' class="tm-bib"')
      elsif base == 'document' || base == 'titlepage'
        @stack.push(kind: :transparent, env: env, tag: nil, line: n)
      else
        # Graceful degradation: keep the contents, label the container.
        open_env(:unknown, env, 'div', n, rest,
                 attrs: %( class="tm-unknown" data-env="#{esc(env)}"))
      end
    end

    def open_env(kind, env, tag, n, rest, attrs: '', strip_optional: false)
      @stack.push(kind: kind, env: env, tag: tag, attrs: attrs, line: n,
                  li_open: false, li_line: nil)
      @bufs.push(+'')
      rest = rest.sub(/\A\s*\[[^\]]*\]/, '') if strip_optional
      process_env_tail(rest, n)
    end

    # Content that follows `\begin{env}…` on the same line. `\end{…}` closing an
    # environment that is open at that point ends it right there instead of
    # degrading to a dimmed `\end`, so that a one line
    # `\begin{minipage}{.5\hsize}…\end{minipage}` behaves like the spread out
    # form. Everything else is an ordinary line.
    def process_env_tail(rest, n)
      return if rest.nil? || rest.strip.empty?

      m = rest.match(/\A(.*?)\\end\{([^}]+)\}(.*)\z/m)
      return process_line(rest, n) unless m && @stack.any? { |f| f[:env] == m[2] }

      process_line(m[1], n) unless m[1].strip.empty?
      end_env(m[2], n)
      process_env_tail(m[3], n)
    end

    # `\begin{minipage}[pos][height][inner-pos]{width}` is pure page layout: the
    # arguments carry no text, so they are swallowed and the contents render in
    # place — no wrapper, no label. The frame is transparent, like `document`.
    #
    # The arguments practically always sit on the `\begin` line. When the width
    # group is not there (split over lines, say) nothing is consumed: the frame
    # still opens and the leftover argument text degrades to prose rather than
    # being lost.
    def begin_minipage(env, rest, n)
      rest = rest[skip_minipage_arguments(rest, 0)..-1].to_s
      @stack.push(kind: :minipage, env: env, tag: nil, line: n)
      process_env_tail(rest, n)
    end

    # Step over `[pos][height][inner-pos]{width}` at +pos+ and return the index
    # just past it. An argument that is not there — the width group may sit on
    # the next line — is simply not consumed. Shared with the inline renderer,
    # which meets the same arguments inside a table cell.
    def skip_minipage_arguments(text, pos)
      3.times do
        m = text.match(/\G\s*\[[^\]]*\]/, pos)
        break unless m

        pos = m.end(0)
      end
      pos = text.match(/\G\s*(?=\{)/, pos)&.end(0) || pos
      _width, after = read_braced(text, pos)
      after && after > pos ? after : pos
    end

    def end_env(env, n)
      flush_para(n - 1)
      return if env == 'document' # body scanning starts after \begin{document}

      # Pop through anything left open inside; a stray \end degrades to text.
      idx = @stack.rindex { |f| f[:env] == env }
      unless idx
        # The inline renderer drops environment names, so the stray \end is
        # kept visible here, ready made, rather than through paragraph text.
        diagnostic(n, "\\end{#{env}} without a matching \\begin")
        add_para('', n, prefix: %(<span class="tm-unknown">\\end{#{esc(env)}}</span>))
        return
      end
      while @stack.size > idx
        frame = @stack.pop
        diagnostic(frame[:line], "\\begin{#{frame[:env]}} was closed by \\end{#{env}}") if frame[:env] != env
        close_frame(frame, n)
      end
    end

    def close_frame(frame, n)
      close_item(frame, n) if frame[:li_open]
      return unless frame[:tag]

      inner = @bufs.pop
      from = frame[:line]
      out << %(<#{frame[:tag]}#{frame[:attrs]} data-sourcepos="#{from}:1-#{[n, from].max}:1">\n)
      out << inner << %(</#{frame[:tag]}>\n)
    end

    def close_all(n)
      while (frame = @stack.pop)
        unless frame[:kind] == :transparent
          diagnostic(frame[:line], "\\begin{#{frame[:env]}} was not closed before the end of the file")
        end
        close_frame(frame, n)
      end
    end

    # ---------- list items ----------

    def item(opt, rest, n, html_prefix: nil)
      flush_para(n - 1)
      list = @stack.last
      unless list && list[:kind] == :list
        # \item outside a list: inline() renders it as a bullet.
        add_para("\\item{}#{opt ? "[#{opt}] " : ''}#{rest}", n)
        return
      end

      close_item(list, n - 1) if list[:li_open]
      if list[:tag] == 'dl'
        out << %(<dt data-sourcepos="#{n}:1-#{n}:1">#{inline(opt.to_s, n)}</dt>\n)
      elsif opt && !opt.strip.empty?
        # \item[label] outside a description list replaces the bullet; keep the
        # label as leading text rather than dropping it.
        html_prefix = "#{html_prefix}#{inline(opt, n)} "
      end
      list[:li_open] = true
      list[:li_line] = n
      @bufs.push(+'')
      add_para(rest, n, prefix: html_prefix) unless rest.strip.empty? && html_prefix.nil?
    end

    def close_item(list, n)
      inner = @bufs.pop
      tag = list[:tag] == 'dl' ? 'dd' : 'li'
      from = list[:li_line]
      out << %(<#{tag} data-sourcepos="#{from}:1-#{[n, from].max}:1">\n)
      out << inner << %(</#{tag}>\n)
      list[:li_open] = false
      list[:li_line] = nil
    end

    # ---------- \title{…} accumulation ----------

    # Append lines until the braces balance. Bail out after 60 lines so that a
    # missing closing brace cannot swallow the rest of the document.
    def metacmd_line(line, n)
      @acc[:buf] << "\n" << strip_comment(line) if line
      body, = read_braced(@acc[:buf], 0)
      if body
        @meta[@acc[:key]] = body
        @mode = @acc = nil
      elsif @acc[:buf].count("\n") > 60
        diagnostic(@acc[:line], "\\#{@acc[:key]} braces are unbalanced")
        buffered = @acc[:buf]
        @mode = @acc = nil
        add_para(buffered, n)
      end
    end

    # ---------- verbatim ----------

    def verbatim_line(line, n)
      if line.strip == "\\end{#{@acc[:env]}}"
        emit_verbatim(n)
      elsif @acc[:buf].empty? && verbatim_options?(line)
        nil # lstlisting/minted options on the line after \begin — skip
      else
        @acc[:buf] << line
      end
    end

    def verbatim_options?(line)
      return false unless OPTION_VERBATIM_ENVS.include?(@acc[:env].sub(/\*\z/, ''))

      s = line.strip
      (s.start_with?('[') && s.end_with?(']')) || (s.start_with?('{') && s.end_with?('}'))
    end

    def emit_verbatim(endline)
      from = @acc[:line]
      out << %(<pre data-sourcepos="#{from}:1-#{[endline, from].max}:1">) <<
        %(<code>#{esc(@acc[:buf].join("\n"))}</code></pre>\n)
      @mode = @acc = nil
    end

    # ---------- \if0 … \fi folding ----------

    # `\if0 … \fi` is the common idiom for commenting out a whole block: TeX
    # typesets none of it, so rendering the contents is pure noise. In block
    # position the region is folded into a single marker line — the treatment
    # `\input` gets — while an inline `\if0` keeps the dimmed literal any
    # unknown command degrades to.
    def begin_iffold(s, n)
      flush_para(n - 1)
      @mode = :iffold
      @acc = { line: n, depth: 1 }
      resume_after_iffold(scan_conditionals(s['\if0'.length..-1].to_s, n), n)
    end

    def iffold_line(line, n)
      resume_after_iffold(scan_conditionals(strip_comment(line), n), n)
    end

    def resume_after_iffold(tail, n)
      process_line(tail, n) if tail && !tail.strip.empty?
    end

    # Track conditional nesting through +text+, wherever the tokens sit on the
    # line. Returns the text following the token that ended the region, or nil
    # while the region stays open. The matching `\fi` ends the fold; an `\else`
    # at the outermost level ends it too, because from there on TeX typesets
    # the visible branch — whose `\fi` is then dropped rather than shown.
    def scan_conditionals(text, n)
      pos = 0
      while (m = text.match(CONDITIONAL_SCAN, pos))
        pos = m.end(0)
        case m[0]
        when '\fi'
          @acc[:depth] -= 1
          next if @acc[:depth].positive?
        when '\else'
          next unless @acc[:depth] == 1

          @pending_fi += 1
        else # a nested \ifsomething
          @acc[:depth] += 1
          next
        end
        emit_iffold(n)
        return text[pos..-1].to_s
      end
      nil
    end

    # The marker stands for every folded line, the `\if0` and its terminator
    # included, which is exactly the span its source position covers.
    def emit_iffold(endline)
      from = @acc[:line]
      to = [endline, from].max
      hidden = to - from + 1
      marker("⋯ \\if0 — #{hidden} line#{'s' unless hidden == 1} hidden", from, to)
      @mode = @acc = nil
    end

    # ---------- display math ----------

    def begin_dispmath(terminator, first, n, wrapper: nil)
      flush_para(n - 1)
      @mode = :dispmath
      @acc = { term: terminator, line: n, buf: [], wrapper: wrapper }
      @acc[:buf] << first unless first.strip.empty?
    end

    def dispmath_line(line, n)
      s = strip_comment(line).strip
      term = @acc[:term]
      if s == term || s.end_with?(term)
        body = s == term ? '' : s[0...-term.length]
        @acc[:buf] << body unless body.strip.empty?
        emit_display(@acc[:buf].join("\n"), @acc[:line], n, wrapper: @acc[:wrapper])
        @mode = @acc = nil
      else
        @acc[:buf] << line
      end
    end

    def emit_display(tex, from, to, wrapper: nil)
      tex = tex.gsub(/\\label\{[^}]*\}/, '').gsub('\nonumber', '').strip
      return if tex.empty?

      tex = "\\begin{#{wrapper}}\n#{tex}\n\\end{#{wrapper}}" if wrapper
      out << %(<div data-tm-math="display" data-sourcepos="#{from}:1-#{[to, from].max}:1">#{esc(tex)}</div>\n)
    end

    # ---------- tabular ----------

    def begin_tabular(env, rest, n)
      @mode = :tabular
      r = rest.strip
      r = r.sub(/\A\{[^}]*\}/, '') if env.end_with?('*') # tabular* width argument
      r = r.sub(/\A\[[^\]]*\]/, '')                      # vertical position
      spec, after = read_braced(r, 0)
      remainder = after ? r[after..-1].to_s : ''
      @acc = { line: n, spec: spec.to_s, buf: [[n, remainder.gsub(RULE_CMDS, '')]] }
    end

    def tabular_line(line, n)
      line = strip_comment(line).gsub(RULE_CMDS, '')
      if (i = line.index(/\\end\{tabular\*?\}/))
        @acc[:buf] << [n, line[0...i]]
        emit_tabular(n)
      else
        @acc[:buf] << [n, line]
      end
    end

    def emit_tabular(endline)
      aligns = column_alignments(@acc[:spec])
      from = @acc[:line]
      out << %(<table data-sourcepos="#{from}:1-#{[endline, from].max}:1"><tbody>\n)
      split_rows(@acc[:buf]).each { |row| emit_row(row, aligns) }
      out << "</tbody></table>\n"
      @mode = @acc = nil
    end

    def emit_row(row, aligns)
      row_from, row_to, text = row
      text = text.strip
      return if text.empty?

      out << %(<tr data-sourcepos="#{row_from}:1-#{[row_to, row_from].max}:1">)
      text.split(/(?<!\\)&/).each_with_index do |cell, i|
        cell = cell.strip
        colspan = ''
        if (m = cell.match(/\A\\multicolumn\{(\d+)\}\s*(?=\{)/))
          _spec, after = read_braced(cell, m[0].length)
          content, = read_braced(cell[after..-1].to_s.strip, 0) if after
          cell = content if content
          colspan = %( colspan="#{m[1]}")
        end
        align = aligns[i] ? %( style="text-align:#{aligns[i]}") : ''
        out << "<td#{colspan}#{align}>#{inline(cell, row_from)}</td>"
      end
      out << "</tr>\n"
    end

    # Group the accumulated [line, text] pairs into [start, end, text] rows,
    # splitting on \\ and \tabularnewline while keeping track of source lines.
    def split_rows(buf)
      rows = []
      current = nil
      buf.each do |(n, text)|
        text.split(ROW_SEPARATOR, -1).each_with_index do |part, index|
          if index.positive? || current.nil?
            rows << current if index.positive? && current
            current = [n, n, +'']
          end
          unless part.strip.empty?
            current[0] = n if current[2].strip.empty?
            current[1] = n
          end
          current[2] << "\n" unless current[2].empty?
          current[2] << part
        end
      end
      rows << current if current
      rows
    end

    # Column spec → per-column CSS alignment. Expands *{n}{spec} repetition,
    # drops @{…}/!{…}/>{…}/<{…} separator and modifier groups (balanced, so
    # @{\extracolsep{\fill}} nests), then reads l/c/r and p/m/b{…} columns.
    def column_alignments(spec)
      spec = spec.gsub(/\*\{(\d+)\}\{([^{}]*)\}/) { Regexp.last_match(2) * Regexp.last_match(1).to_i }
      clean = +''
      i = 0
      while i < spec.length
        if '@!><'.include?(spec[i]) && spec[i + 1] == '{'
          _, after = read_braced(spec, i + 1)
          i = after && after > i ? after : i + 1
        else
          clean << spec[i]
          i += 1
        end
      end
      clean.scan(/[lcr]|[pmb]\{[^}]*\}/).map do |c|
        { 'l' => 'left', 'c' => 'center', 'r' => 'right' }[c] || 'left'
      end
    end

    # ---------- title block ----------

    def emit_maketitle(n)
      return if @meta.empty?

      pos = %( data-sourcepos="#{n}:1-#{n}:1")
      out << %(<header class="tm-title"#{pos}>\n)
      out << %(<h1#{pos}>#{inline(@meta['title'], n)}</h1>\n) if @meta['title']
      out << %(<p class="tm-authors"#{pos}>#{inline(@meta['author'], n)}</p>\n) if @meta['author']
      if @meta['date'] && !@meta['date'].include?('\today')
        out << %(<p class="tm-date"#{pos}>#{inline(@meta['date'], n)}</p>\n)
      end
      out << "</header>\n"
    end

    # ---------- inline rendering ----------

    def inline(text, lineno)
      return '' if text.nil?

      result = +''
      i = 0
      len = text.length
      while i < len
        case text[i]
        when '\\' then i = inline_command(text, i, result, lineno)
        when '$'  then i = inline_math(text, i, result)
        when '~'
          result << '&nbsp;'
          i += 1
        when '`'
          double = text[i + 1] == '`'
          result << (double ? '“' : '‘')
          i += double ? 2 : 1
        when "'"
          double = text[i + 1] == "'"
          result << (double ? '”' : '’')
          i += double ? 2 : 1
        when '-'
          if text[i, 3] == '---'
            result << '—'
            i += 3
          elsif text[i, 2] == '--'
            result << '–'
            i += 2
          else
            result << '-'
            i += 1
          end
        when '{', '}' then i += 1 # bare groups vanish
        else
          # Copy a whole run of ordinary text at once; per-character escaping
          # dominates the profile otherwise.
          j = text.index(PLAIN_STOP, i) || len
          j = i + 1 if j <= i
          result << esc(text[i...j])
          i = j
        end
      end
      result
    end

    def inline_math(text, i, out)
      if text[i + 1] == '$' # embedded $$…$$ display
        e = text.index('$$', i + 2)
        if e
          out << %(<span data-tm-math="display">#{esc(text[(i + 2)...e])}</span>)
          return e + 2
        end
      else
        e = find_math_end(text, i + 1)
        if e && e > i + 1
          out << %(<span data-tm-math="inline">#{esc(text[(i + 1)...e])}</span>)
          return e + 1
        end
      end
      out << '$'
      i + 1
    end

    def find_math_end(text, from)
      i = from
      while i < text.length
        return i if text[i] == '$' && text[i - 1] != '\\'

        i += 1
      end
      nil
    end

    def inline_command(text, i, out, lineno)
      nxt = text[i + 1]
      case nxt
      when '\\'
        out << '<br>'
        m = text.match(/\G\[[^\]]*\]/, i + 2)
        return i + 2 + (m ? m[0].length : 0)
      when '(' then return inline_delimited_math(text, i, out, '\)', 'inline')
      when '[' then return inline_delimited_math(text, i, out, '\]', 'display')
      end
      if nxt && nxt !~ /[A-Za-z]/
        out << esc(nxt) if ESCAPED_LITERALS.include?(nxt)
        out << ' ' if SPACING_LITERALS.include?(nxt)
        return i + 2
      end

      m = text.match(/\G\\([A-Za-z]+)\*?/, i)
      unless m
        out << esc('\\')
        return i + 1
      end
      command(m[1], text, i + m[0].length, out, lineno)
    end

    def inline_delimited_math(text, i, out, terminator, mode)
      e = text.index(terminator, i + 2)
      return i + 2 unless e

      out << %(<span data-tm-math="#{mode}">#{esc(text[(i + 2)...e])}</span>)
      e + 2
    end

    # Render one known or unknown command; returns the index just past it.
    def command(name, text, pos, out, lineno)
      if name == 'verb'
        return verb(text, pos, out)
      elsif TEXT_CMDS.key?(name)
        tag, attrs = TEXT_CMDS[name]
        arg, after = read_braced(text, pos)
        out << "<#{tag}#{attrs}>#{inline(arg, lineno)}</#{tag}>"
        return after || pos
      elsif name == 'url'
        arg, after = read_braced(text, pos)
        link(arg.to_s, esc(arg), out)
        return after || pos
      elsif name == 'href'
        url, p1 = read_braced(text, pos)
        label, p2 = read_braced(text, p1 || pos)
        link(url.to_s, inline(label, lineno), out)
        return p2 || pos
      elsif name == 'begin'
        return begin_inline(text, pos)
      elsif name == 'end'
        # An environment name is not typeset text, so it is not what graceful
        # degradation is there to preserve: drop the group, keep the contents.
        _env, after = read_braced(text, pos)
        return after && after > pos ? after : pos
      elsif name == 'includegraphics'
        return includegraphics(text, pos, out)
      elsif name == 'caption'
        arg, after = read_braced(text, pos)
        out << %(<figcaption data-sourcepos="#{lineno}:1-#{lineno}:1">#{inline(arg, lineno)}</figcaption>)
        return after || pos
      elsif name == 'footnote'
        arg, after = read_braced(text, pos)
        out << %(<sup class="tm-ref" title="#{esc(plain(arg.to_s))}">†</sup>)
        return after || pos
      elsif REF_CMDS.include?(name)
        return reference(name, text, pos, out)
      end

      simple_command(name, text, pos, out, lineno)
    end

    # `\begin{env}` reached through the inline renderer — inside a table cell,
    # where the block machinery never runs. Only the noise goes: the name, and
    # minipage's layout arguments. The contents keep rendering inline; block
    # semantics inside a cell are out of scope (§3, non-goals).
    def begin_inline(text, pos)
      env, after = read_braced(text, pos)
      return pos unless after && after > pos
      return after unless env.to_s.strip.sub(/\*\z/, '') == 'minipage'

      skip_minipage_arguments(text, after)
    end

    def simple_command(name, text, pos, out, lineno)
      case name
      when 'item' then out << ' • '
      when 'and'  then out << ' · '
      when 'LaTeX', 'TeX' then out << name
      when 'ldots', 'dots', 'textellipsis' then out << '…'
      when 'today' then out << '<span class="tm-ref">(today)</span>'
      when 'fi'
        # The `\fi` closing an `\if0` whose `\else` branch is being rendered:
        # it stands for no text at all. Any other `\fi` stays visible.
        return unknown_command(name, text, pos, out, lineno) unless @pending_fi.positive?

        @pending_fi -= 1
      else
        return pos if NOOP_CMDS.include?(name)

        if NOOP_CMDS_1ARG.include?(name)
          _, after = read_braced(text, pos)
          return after || pos
        end
        if NOOP_CMDS_2ARG.include?(name)
          _, p1 = read_braced(text, pos)
          _, p2 = read_braced(text, p1 || pos)
          return p2 || p1 || pos
        end
        return unknown_command(name, text, pos, out, lineno)
      end
      pos
    end

    # Graceful degradation: keep the visible argument text, drop the command
    # name; consume every consecutive brace group so that \textcolor{red}{text}
    # shows the text.
    def unknown_command(name, text, pos, out, lineno)
      m = text.match(/\G\[[^\]]*\]/, pos)
      pos += m[0].length if m
      unless text[pos] == '{'
        out << %(<span class="tm-unknown">\\#{esc(name)}</span>)
        return pos
      end

      parts = []
      while text[pos] == '{'
        arg, after = read_braced(text, pos)
        break unless after && after > pos

        parts << arg.to_s
        pos = after
      end
      rendered = parts.map { |a| inline(a, lineno) }.join(' ')
      out << %(<span class="tm-unknown" title="\\#{esc(name)}">#{rendered}</span>)
      pos
    end

    # Scripting schemes never become clickable links in the preview; the label
    # still shows, inert.
    def link(url, label_html, out)
      if url =~ SCRIPT_URL
        out << %(<span class="tm-unknown">#{label_html}</span>)
      else
        out << %(<a href="#{esc(url)}">#{label_html}</a>)
      end
    end

    def verb(text, pos, out)
      delim = text[pos]
      return pos unless delim && delim !~ /[A-Za-z]/

      e = text.index(delim, pos + 1) || text.length
      out << "<code>#{esc(text[(pos + 1)...e])}</code>"
      e + 1
    end

    def reference(name, text, pos, out)
      m = text.match(/\G\[[^\]]*\]/, pos)
      pos += m[0].length if m
      arg, after = read_braced(text, pos)
      label = name.start_with?('cite') ? "[#{arg}]" : "(#{name}: #{arg})"
      out << %(<span class="tm-ref">#{esc(label)}</span>)
      after || pos
    end

    # PDF and raster formats go straight into <img> — WKWebView renders a
    # single page PDF natively. PostScript has no renderer on modern macOS and
    # degrades to a dimmed placeholder. An extensionless path is resolved
    # against the document directory through the injected callable (§3.2).
    def includegraphics(text, pos, out)
      m = text.match(/\G\[[^\]]*\]/, pos)
      pos += m[0].length if m
      path, after = read_braced(text, pos)
      path = path.to_s.strip
      ext = File.extname(path).downcase
      if UNRENDERABLE_IMAGE_EXTENSIONS.include?(ext)
        out << %(<span class="tm-image-placeholder">🖼 #{esc(File.basename(path))} ) <<
          %[(#{ext[1..-1].upcase} — not previewable)</span>]
      else
        out << %(<img src="#{esc(resolve_image(path, ext))}" alt="#{esc(path)}">)
      end
      after || pos
    end

    def resolve_image(path, ext)
      return path unless ext.empty?

      candidates = IMAGE_EXTENSIONS.map { |e| path + e }
      hit = candidates.find { |c| @image_exists.call(c) } if @image_exists
      # Without a resolver, or with nothing on disk, guess the most likely
      # raster candidate rather than dropping the figure.
      hit || (path + '.png')
    end

    # ---------- helpers ----------

    # Comments are stripped, `\%` is literal, and \verb…… is immune.
    def strip_comment(line)
      return line unless line.include?('%')

      result = +''
      i = 0
      len = line.length
      while i < len
        c = line[i]
        if c == '\\'
          if (m = line.match(/\G\\verb\*?([^A-Za-z])/, i)) &&
             (e = line.index(m[1], i + m[0].length))
            result << line[i..e]
            i = e + 1
            next
          end
          result << c
          result << line[i + 1] if line[i + 1]
          i += 2
        elsif c == '%'
          break
        else
          result << c
          i += 1
        end
      end
      result
    end

    # Read a {balanced} group starting at the index of '{'; returns
    # [content, index_after] or [nil, index] when the braces do not balance.
    def read_braced(text, i)
      return [nil, i] unless text && text[i] == '{'

      depth = 0
      j = i
      while j < text.length
        case text[j]
        when '\\' then j += 1
        when '{' then depth += 1
        when '}'
          depth -= 1
          return [text[(i + 1)...j], j + 1] if depth.zero?
        end
        j += 1
      end
      [nil, i]
    end

    def esc(s)
      s.to_s.gsub(/[&<>"]/, ESCAPES)
    end

    # Strip markup down to bare text, for attribute values.
    def plain(s)
      s.gsub(/\\[A-Za-z]+\*?/, '').gsub(/[{}]/, '')
    end
  end
  private_constant :Converter
end
