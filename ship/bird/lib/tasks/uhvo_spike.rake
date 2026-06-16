# frozen_string_literal: true

# sauce-uhvo prompt-spike harness.
#
# Iterate the ClaudeExtractor prompt + tool schema against real demo-corpus
# files (see sauce-h6s.10 — cherry-picked subset of docs/). Run from the
# repo root via the bird Rails app:
#
#   cd ship/bird && bin/rails uhvo:spike[../../docs/adr/001-storage.md]
#   cd ship/bird && bin/rails uhvo:spike_all[../../docs/adr]
#
# Requires ANTHROPIC_API_KEY in the environment. Output is pretty-printed
# JSON to stdout — eyeball it, tweak app/services/claude_extractor.rb,
# repeat. When happy, lock the prompt and move to T1 (RED tests pinning
# prompt structure + tool schema).

namespace :uhvo do
  SPIKE_FILE_CAP = 10

  desc "Run ClaudeExtractor against a single file and print the result"
  task :spike, [ :path ] => :environment do |_, args|
    path = args[:path] or abort "usage: rails uhvo:spike[<path>]"
    abort "no such file: #{path}" unless File.exist?(path)
    abort "ANTHROPIC_API_KEY not set" if ENV["ANTHROPIC_API_KEY"].to_s.empty?

    repo_root    = Rails.root.parent.to_s
    expanded     = File.expand_path(path)
    abort "path escapes repo root: #{expanded}" unless expanded.start_with?(repo_root + "/")

    body = File.read(expanded)
    rel  = expanded.delete_prefix(repo_root + "/")

    puts "-> extracting #{rel} (#{body.bytesize} bytes)"
    started = Time.now
    result = ClaudeExtractor.new.call_with_metadata(body: body, relative_path: rel)
    elapsed = (Time.now - started).round(2)

    puts "<- classification=#{result[:classification]}"
    puts "  reasoning: #{result[:classification_reasoning]}"
    puts "<- #{result[:notes].size} notes in #{elapsed}s\n\n"
    puts JSON.pretty_generate(result[:notes])
  end

  desc "Run ClaudeExtractor against every .md/.txt file in a directory (non-recursive); summary at end"
  task :spike_all, [ :dir ] => :environment do |_, args|
    dir = args[:dir] or abort "usage: rails uhvo:spike_all[<dir>]"
    abort "no such directory: #{dir}" unless Dir.exist?(dir)
    abort "ANTHROPIC_API_KEY not set" if ENV["ANTHROPIC_API_KEY"].to_s.empty?

    repo_root    = Rails.root.parent.to_s
    expanded_dir = File.expand_path(dir)
    abort "dir escapes repo root: #{expanded_dir}" unless expanded_dir.start_with?(repo_root + "/")

    files = Dir.glob(File.join(expanded_dir, "*.{md,txt}")).sort

    if files.size > SPIKE_FILE_CAP && ENV["UHVO_SPIKE_FORCE"] != "1"
      abort "refusing to spike against #{files.size} files; cap is #{SPIKE_FILE_CAP}. " \
            "set UHVO_SPIKE_FORCE=1 to override."
    end

    printf "-> %d file(s) in %s (~%d Anthropic calls). proceed? [y/N] ",
           files.size, expanded_dir, files.size
    $stdout.flush
    response = $stdin.gets.to_s.strip
    abort "aborted." unless response.match?(/\Ay(es)?\z/i)

    puts

    summary = []
    files.each do |path|
      body = File.read(path)
      rel  = path.delete_prefix(repo_root + "/")
      started = Time.now
      notes = ClaudeExtractor.call(body: body, relative_path: rel)
      elapsed = (Time.now - started).round(2)

      titles = notes.map { |n| n[:title] }
      summary << { path: rel, bytes: body.bytesize, count: notes.size, secs: elapsed, titles: titles }
      puts "  #{File.basename(path)}: #{notes.size} notes in #{elapsed}s -- #{titles.join(' . ')}"
    end

    puts "\n=== SUMMARY ==="
    puts JSON.pretty_generate(summary)
  end
end
