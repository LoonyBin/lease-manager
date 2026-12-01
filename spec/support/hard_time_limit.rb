# frozen_string_literal: true

require "io/wait"

# Runs a block in a child process, so an example fails instead of waits when
# the block does not return within the given number of seconds.
module HardTimeLimit
  # Returns [:returned, class name] when the block returned, [:raised, error
  # class name] when it raised, and :timed_out when it did not finish in time.
  def outcome_within(seconds, &)
    reader, writer = IO.pipe
    pid = fork_child(reader, writer, &)
    writer.close

    outcome = collect_outcome(reader, pid, seconds)
    Process.wait(pid)
    reader.close
    outcome
  end

  private

  def fork_child(reader, writer, &)
    fork do
      reader.close
      writer.write(child_outcome(&))
      writer.close
      # exit! skips the exit hooks, so the child does not run the coverage
      # report or anything else the parent would run on the way out.
      exit!(0)
    end
  end

  def child_outcome(&)
    "returned:#{yield.class.name}"
  # rubocop:disable-next Lint/RescueException -- the child must report any failure, not just a StandardError
  rescue Exception => e
    "raised:#{e.class.name}"
  end

  def collect_outcome(reader, pid, seconds)
    unless reader.wait_readable(seconds)
      Process.kill(:KILL, pid)
      return :timed_out
    end

    data = reader.read
    return :timed_out if data.empty?

    kind, name = data.split(":", 2)
    [kind.to_sym, name]
  end
end

RSpec.configure do |config|
  config.include HardTimeLimit
end
