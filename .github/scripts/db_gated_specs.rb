#!/usr/bin/env ruby
# frozen_string_literal: true

# T-05. Two slow specs only matter when a change can affect the database layer. On pull_request runs of rspec.yml they are dropped from
# the shard's file list unless the PR diff touches the paths below. Anything that is not a pull request (push to main = deploy gate,
# nightly, workflow_dispatch) never calls this script, so those runs execute them. Fail closed: no diff, empty diff or unreadable diff
# => they run.
#
#   ruby .github/scripts/db_gated_specs.rb list
#   ruby .github/scripts/db_gated_specs.rb changed <base_sha> [<pr_head_sha>]   (git diff base..HEAD, rename aware, one path per line)
#   ruby .github/scripts/db_gated_specs.rb filter <shard_files.txt> [changed_files.txt]
#
# `changed` with <pr_head_sha> (F5, sandbox 19-dic): when HEAD is GitHub's test-merge commit of the PR (exactly two parents and the second one IS the PR
# head), the diff is taken against its FIRST parent, the base the merge was computed on: `pull_request.base.sha` of the payload can be newer than that base
# (the base moved after the merge commit was built) and diffing it would list the base's own later changes (db/structure.sql...) as the PR's. Any other
# shape (one parent, shallow checkout without the parents, second parent != PR head, e.g. a PR head that is itself a merge of main) keeps <base_sha>.
#
# `filter` rewrites <shard_files.txt> in place and prints one line: "db-gated specs: run (<reason>)" or "db-gated specs: skip (...)".

GATED_SPECS = %w[
  spec/db/aios_function_acl_schema_load_spec.rb
  spec/db/migrate/20261116120000_create_aios_dispatch_functions_spec.rb
].freeze

# Any changed path matching one of these keeps the gated specs in the run. Deliberately wide (fail closed): the specs build fresh databases
# with `db:schema:load`/`db:prepare`, so anything that can change Rails/ActiveRecord/pg, the boot config, the DB cleaning or the rake
# tasks/initializers that hook the schema load must keep them.
TRIGGERS = [
  %r{\Adb/},                         # structure.sql, migrations, seeds
  %r{\Aspec/db/},                    # the db specs themselves
  /aios/i,                           # aios anywhere in the path (aios_*, aios/, config/aios.yml, AIOS_X, aios-x)
  /ai_os/i,                          # spec/support/ai_os_stub.{rb,sql} install the ai_os schema and the rails_app role the gated specs rely on
  %r{\ARakefile\z},                  # rake entry point (tasks, db:prepare hooks)
  %r{\Abin/},                         # bin/rails, bin/setup, bin/rspec: how the suite and the databases are booted
  /\A\.rspec\z/,                     # rspec options (requires, formatters)
  %r{\Alib/tasks/},                  # rake tasks (db:prepare guard)
  %r{\Aconfig/initializers/},        # e.g. the prepend on DatabaseTasks.load_schema
  %r{\Agemfile(\.lock)?\z}i,         # rails / activerecord / pg bumps
  /\A\.ruby-version\z/,
  %r{\Aconfig/(application|boot|environment|database)\.[^/]+\z},
  %r{\Aconfig/environments/test\.rb\z},
  %r{\Aspec/(rails_helper|spec_helper)\.rb\z},
  %r{\Aspec/support/(database_cleaner|schema_change_cache)\.rb\z},
  %r{\A\.github/scripts/db_gated_specs\.rb\z},
  %r{\A\.github/scripts/rspec_shards\.rb\z},
  %r{\A\.github/rspec-file-timings(\..+)?\.json\z},
  %r{\A\.github/workflows/rspec\.yml\z}
].freeze

def trigger_for(changed)
  changed.each do |path|
    return path if TRIGGERS.any? { |pattern| pattern.match?(path) }
  end
  nil
end

def read_lines(path)
  File.read(path).split("\n").map(&:strip).reject(&:empty?)
end

case ARGV[0]
when "list"
  puts GATED_SPECS
when "changed"
  # Files changed between <base> and HEAD. --no-renames: a rename lists BOTH paths (the source may be db/ or aios_*); quotepath off and -z:
  # non-ASCII paths come out raw instead of as "db/\303\261.rb". On any git failure print nothing and exit 1 (the caller then keeps the specs).
  require "open3"
  base = ARGV.fetch(1)
  pr_head = ARGV[2].to_s
  unless pr_head.empty?
    parents_line, parents_status = Open3.capture2("git", "rev-list", "--parents", "-n", "1", "HEAD", err: File::NULL)
    parents = parents_status.success? ? parents_line.split.drop(1) : []
    base = parents.first if parents.length == 2 && parents.last == pr_head
  end
  out, status = Open3.capture2("git", "-c", "core.quotepath=false", "diff", "--no-renames", "--name-only", "-z", base, "HEAD")
  exit 1 unless status.success?

  puts out.split("\0").reject(&:empty?)
when "filter"
  shard_file = ARGV.fetch(1)
  changed_file = ARGV[2]
  changed = changed_file && File.file?(changed_file) ? read_lines(changed_file) : []
  if changed.empty?
    puts "db-gated specs: run (no diff information, fail closed)"
  elsif (hit = trigger_for(changed))
    puts "db-gated specs: run (diff touches #{hit})"
  else
    files = read_lines(shard_file)
    kept = files - GATED_SPECS
    if kept.empty?
      # `rspec` with no arguments runs the whole suite: never hand it an empty list.
      puts "db-gated specs: run (the shard would be empty after filtering)"
    else
      File.write(shard_file, kept.map { |f| "#{f}\n" }.join)
      dropped = files.size - kept.size
      puts "db-gated specs: skip (#{changed.size} changed files touch none of the trigger paths; dropped #{dropped} from this shard)"
    end
  end
else
  warn "usage: db_gated_specs.rb list | filter <shard_files.txt> [changed_files.txt]"
  exit 2
end
