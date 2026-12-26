#!/usr/bin/env ruby
# frozen_string_literal: true

# Run in the Mini GUI session. The sandboxed test host records the loaded images.
# The parent records the clean checkout that built those images.
require 'json'
require 'open3'
require 'time'

Dir.chdir(File.expand_path('..', __dir__))
def revision
  abort 'Dirty checkout' unless `git status --porcelain`.empty? && $?.success?
  head = `git rev-parse HEAD`.strip
  abort 'Missing source revision' unless head.match?(/\A[0-9a-f]{40}\z/)
  head
end

commit = revision
start = Time.now.to_f
log = nil
receipt = nil
command = %w[./scripts/SaneMaster.rb verify --ui-only --signed-tests --no-grant-permissions --timeout 900]
Open3.popen2e(*command) do |input, stream, wait|
  input.close
  stream.each_line do |line|
    print line
    log = Regexp.last_match(1) if line =~ %r{Full logs: (.+/01-test\.log)}
    receipt = Regexp.last_match(1) if line =~ /SANEMASTER_WORKFLOW_RECEIPT=([a-f0-9]{32})/
  end
  abort 'UI verification failed' unless wait.value.success?
end
abort 'Changed source or no verify receipt' unless commit == revision && receipt && log
result = File.realpath(log.sub(/\.log\z/, '.xcresult'))
abort 'Unexpected result' unless result.start_with?(File.realpath('outputs/verify') + '/')
path = File.join(File.dirname(result), 'trial-run.json')
File.open(path, 'wx', 0o600) do |file|
  file.write(JSON.pretty_generate(commit: commit, result: result, receipt: receipt, started: start, finished: Time.now.to_f))
end
puts path

