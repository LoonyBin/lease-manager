# frozen_string_literal: true

# Stops a spec run when the test database holds rows the run did not write, and
# when the run leaves rows behind.
#
# Specs that read every row (`Lease.all`, `Owner.count`) fail for no visible
# reason when a `RAILS_ENV=test bin/rails runner` command, a console session or
# a seed has left rows in the test database. Transactional tests roll back what
# they write, so an empty database must stay empty.
#
# Both checks assume one writer at a time, like the cleanup note in
# spec/rails_helper.rb. Turn them off if parallel testing is ever enabled.
module LeftoverRows
  class Found < StandardError; end

  CLEAR_COMMAND = "RAILS_ENV=test bin/rails db:test:prepare"

  class << self
    # Set once the start-of-run check passes. The end-of-run check is skipped
    # otherwise, because RSpec still runs `after(:suite)` hooks when a
    # `before(:suite)` hook raised, and the start message has already said it.
    attr_accessor :clean_at_start

    # Tables Rails itself fills; they always hold rows.
    def ignored_tables
      [ActiveRecord::Base.schema_migrations_table_name, ActiveRecord::Base.internal_metadata_table_name]
    end

    # { "table" => row_count } for each application table that holds rows,
    # sorted by table name.
    def counts
      ActiveRecord::Base.with_connection do |connection|
        (connection.tables - ignored_tables).sort.filter_map do |table|
          count = connection.select_value("SELECT COUNT(*) FROM #{connection.quote_table_name(table)}").to_i
          [table, count] if count.positive?
        end.to_h
      end
    end

    def before_suite_message(counts)
      <<~MESSAGE
        The test database already holds rows that this run did not write:
          #{format_counts(counts)}
        They were most likely written outside a spec: by a `RAILS_ENV=test bin/rails runner` or console command, or by seeding the test database. Specs that count every row would fail for no reason, so no examples were run. Clear the test database and run the specs again:
          #{CLEAR_COMMAND}
      MESSAGE
    end

    def after_suite_message(counts)
      <<~MESSAGE
        This run left rows in the test database:
          #{format_counts(counts)}
        An example that turns off transactional tests (`self.use_transactional_tests = false`) must delete everything it commits, including the PaperTrail versions its writes record. The next run would stop on these rows. Clear them with `#{CLEAR_COMMAND}` once the example is fixed.
      MESSAGE
    end

    private

    def format_counts(counts)
      counts.map { |table, count| "#{table}: #{count}" }.join(", ")
    end
  end
end

RSpec.configure do |config|
  config.before(:suite) do
    found = LeftoverRows.counts
    raise LeftoverRows::Found, LeftoverRows.before_suite_message(found) if found.any?

    LeftoverRows.clean_at_start = true
  end

  config.after(:suite) do
    next unless LeftoverRows.clean_at_start

    found = LeftoverRows.counts
    raise LeftoverRows::Found, LeftoverRows.after_suite_message(found) if found.any?
  end
end
