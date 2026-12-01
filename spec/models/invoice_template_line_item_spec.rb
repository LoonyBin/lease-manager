# frozen_string_literal: true

require "rails_helper"

RSpec.describe InvoiceTemplateLineItem do
  subject(:line_item) { build(:invoice_template_line_item) }

  describe "associations" do
    it { is_expected.to belong_to(:invoice_template).touch(true) }
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:amount_expression) }
    it { is_expected.to validate_presence_of(:category) }

    it do
      expect(line_item).to validate_numericality_of(:tax_rate)
        .is_greater_than_or_equal_to(0)
        .is_less_than_or_equal_to(100)
        .allow_nil
    end

    it "accepts expressions over known variables" do
      line_item = build(:invoice_template_line_item, amount_expression: "rent * (prorata - 1)")
      expect(line_item).to be_valid
    end

    it "accepts literal amounts" do
      line_item = build(:invoice_template_line_item, amount_expression: "2500")
      expect(line_item).to be_valid
    end

    it "rejects expressions referencing unknown variables", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent + maintenance_fee")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression])
        .to include("references unknown variables: maintenance_fee")
    end

    it "rejects a case expression", :aggregate_failures do
      line_item = build(:invoice_template_line_item,
                        amount_expression: "CASE 1 WHEN 1 THEN rent WHEN 2 THEN maintenance_fee END")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported value: a case expression")
    end

    it "rejects an indexed value in a formula", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent[1]")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported value: an indexed value")
    end

    it "rejects malformed expressions", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent * (")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("is not a valid expression")
    end

    it "rejects an unsupported operator", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent ^ 2")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported operator: ^")
    end

    it "rejects an operator that is not documented", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent % 2")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported operator: %")
    end

    it "rejects a rounding precision outside the accepted range", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "ROUND(rent, 13)")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("rounding precision must be between -12 and 12")
    end

    it "rejects a number outside the accepted range", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "rent * 1e15")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression])
        .to include("uses a number outside the accepted range (0.000000000000001 to 999999999999999)")
    end

    it "rejects text in a formula", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: 'ROUNDUP("1e100000000", 0)')
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported value: text")
    end

    it "rejects a function that is not documented", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: 'CONCAT("1", "2")')
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported function: CONCAT")
    end

    it "rejects a formula over 1000 characters", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "#{'1+' * 500}1")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("is longer than 1000 characters")
    end

    it "rejects a null value in a formula", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "ROUND(rent, null)")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:amount_expression]).to include("uses an unsupported value: null")
    end

    it "accepts a rounding precision the formula computes", :aggregate_failures do
      line_item = build(:invoice_template_line_item, amount_expression: "ROUND(rent, rent / 130)")
      expect(line_item).to be_valid
    end

    it "accepts a formula inside the limits" do
      line_item = build(:invoice_template_line_item, amount_expression: "ROUND(rent, 2)")
      expect(line_item).to be_valid
    end

    it "accepts a rounding precision inside the accepted range" do
      line_item = build(:invoice_template_line_item, amount_expression: "ROUND(rent, 12)")
      expect(line_item).to be_valid
    end

    it "accepts names with known placeholders" do
      line_item = build(:invoice_template_line_item, name: "Rent for {month_name} {year}")
      expect(line_item).to be_valid
    end

    it "rejects names with unknown placeholders", :aggregate_failures do
      line_item = build(:invoice_template_line_item, name: "Rent for {mnth}")
      expect(line_item).not_to be_valid
      expect(line_item.errors[:name]).to include("references unknown placeholders: mnth")
    end
  end
end
