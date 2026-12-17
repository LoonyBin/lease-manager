# frozen_string_literal: true

require "rails_helper"

RSpec.describe LeftoverRows do
  describe ".counts" do
    it "is empty when the example has written nothing, ignoring the tables Rails fills" do
      expect(described_class.counts).to eq({})
    end

    it "counts the rows an example wrote, including their PaperTrail versions" do
      create(:owner)

      expect(described_class.counts).to include("owners" => 1, "versions" => 1)
    end

    it "sorts the tables by name" do
      create(:owner)

      expect(described_class.counts.keys).to eq(described_class.counts.keys.sort)
    end
  end

  describe ".before_suite_message" do
    subject(:message) { described_class.before_suite_message({ "leases" => 2, "owners" => 1 }) }

    it "names the tables with their counts and the command that clears them" do
      expect(message).to include("leases: 2", "owners: 1", "RAILS_ENV=test bin/rails db:test:prepare")
    end
  end

  describe ".after_suite_message" do
    subject(:message) { described_class.after_suite_message({ "versions" => 5 }) }

    it "names the tables and points at examples that turn off transactional tests" do
      expect(message).to include("versions: 5", "use_transactional_tests")
    end
  end
end
