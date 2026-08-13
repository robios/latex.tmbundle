#!/usr/bin/env ruby

# frozen_string_literal: true

# Live preview converter for LaTeX documents, declared through the
# `previewCommand` setting in `Preferences/Live Preview.tmPreferences`.
#
# The preview pane runs this command with the full buffer on standard input
# and the document directory (or $HOME) as the working directory. It expects a
# UTF-8 HTML fragment on standard output and treats a nonzero exit status as a
# render failure, so diagnostics go to standard error and the exit status stays
# 0 as long as a fragment could be produced.
#
# The conversion itself lives in `Support/lib/latex_to_html.rb`; this wrapper
# only owns the IO boundary.

require_relative '../lib/latex_to_html'

# The buffer is UTF-8 by contract, whatever the locale says. Read bytes and
# label them, rather than letting Ruby transcode from the environment.
$stdin.binmode
source = $stdin.read.to_s
source.force_encoding(Encoding::UTF_8)
source = source.scrub('�') unless source.valid_encoding?

diagnostics = []
begin
  # cwd is the document directory, so extensionless \includegraphics paths
  # resolve against it.
  fragment = LatexToHtml.convert(
    source,
    image_exists: ->(path) { File.file?(path) },
    diagnostics: diagnostics
  )
rescue StandardError, SystemStackError => e
  $stderr.binmode
  $stderr.write("latex_preview: #{e.class}: #{e.message}\n")
  $stderr.write("#{e.backtrace.first(5).join("\n")}\n") if e.backtrace
  exit 1
end

$stdout.binmode
$stdout.write(fragment)
$stderr.binmode
diagnostics.each { |diagnostic| $stderr.write("#{diagnostic}\n") }
