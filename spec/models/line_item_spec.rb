# frozen_string_literal: true

require "rails_helper"

RSpec.describe LineItem do
  describe "associations" do
    it { is_expected.to belong_to(:invoice) }
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:category) }
    it { is_expected.to validate_presence_of(:amount) }
    it { is_expected.to validate_numericality_of(:amount) }

    it "accepts the largest amount the amount column can store", :aggregate_failures do
      expect(build(:line_item, amount: 99_999_999.99)).to be_valid
      expect(build(:line_item, amount: -99_999_999.99)).to be_valid
    end

    it "rejects an amount the amount column cannot store", :aggregate_failures do
      line_item = build(:line_item, amount: 100_000_000)
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount]).to include(a_string_including("too large to store"))
    end

    it "rejects an amount below the smallest value the amount column can store" do
      expect(build(:line_item, amount: -100_000_000)).not_to be_valid
    end

    it "rejects an amount that rounds above the largest storable value" do
      expect(build(:line_item, amount: "99999999.995")).not_to be_valid
    end

    it "still reports a non-number once", :aggregate_failures do
      line_item = build(:line_item, amount: "abc")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount]).to eq(["is not a number"])
    end

    it "still reports a malformed number once", :aggregate_failures do
      line_item = build(:line_item, amount: "100000000abc")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount]).to eq(["is not a number"])
    end
  end

  describe "#tax_amount" do
    it "is a decimal zero, not an Integer, when there is no tax rate" do
      expect(described_class.new(amount: 100, tax_rate: nil).tax_amount).to be_a(BigDecimal).and eq(0)
    end

    it "serializes a missing tax rate as a decimal string" do
      expect(described_class.new(amount: 100, tax_rate: nil).as_json["tax_amount"]).to eq("0.0")
    end
  end
end
