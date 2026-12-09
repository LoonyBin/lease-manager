# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe InvoiceTemplates::AmountEvaluator do
  subject(:evaluator) { described_class.new(variables) }

  let(:variables) do
    { "rent" => BigDecimal("1000"), "r" => BigDecimal("1000"),
      "prorata" => 16.to_d / 31, "f" => 16.to_d / 31,
      "days_in_month" => 31, "n" => 31,
      "invoice_date" => Date.new(2026, 11, 1), "year" => 2026 }
  end

  describe "#evaluate" do
    it "evaluates literals" do
      expect(evaluator.evaluate("2500")).to eq(2500)
    end

    it "evaluates variables" do
      expect(evaluator.evaluate("rent")).to eq(1000)
    end

    it "supports arithmetic with parentheses" do
      expect(evaluator.evaluate("rent * (prorata - 1)")).to eq(BigDecimal("-483.87"))
    end

    it "supports short aliases" do
      expect(evaluator.evaluate("r * f")).to eq(BigDecimal("516.13"))
    end

    it "rounds results to two decimal places" do
      expect(evaluator.evaluate("1000 / 3")).to eq(BigDecimal("333.33"))
    end

    it "supports ROUND functions inside expressions" do
      expect(evaluator.evaluate("ROUNDDOWN(rent * f, 0)")).to eq(516)
    end

    it "is case-insensitive for variable names" do
      expect(evaluator.evaluate("RENT")).to eq(1000)
    end

    it "raises EvaluationError for unbound variables" do
      expect { evaluator.evaluate("rent * unknown_thing") }.to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "raises EvaluationError for malformed expressions" do
      expect { evaluator.evaluate("rent * (") }.to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "raises EvaluationError for division by zero" do
      expect { evaluator.evaluate("rent / 0") }.to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "raises EvaluationError for non-numeric results" do
      expect { described_class.new("month_name" => "March").evaluate("month_name") }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end
  end

  describe "storable amount" do
    it "raises EvaluationError for an amount that is too large to store" do
      expect { evaluator.evaluate("rent * 1000000") }
        .to raise_error(InvoiceTemplates::EvaluationError, described_class::TOO_LARGE_TO_STORE_MESSAGE)
    end

    it "raises EvaluationError for an amount that is too negative to store" do
      expect { evaluator.evaluate("-rent * 1000000") }
        .to raise_error(InvoiceTemplates::EvaluationError, described_class::TOO_LARGE_TO_STORE_MESSAGE)
    end

    it "raises EvaluationError for an amount that is too large once it is rounded" do
      expect { evaluator.evaluate("99999999.995") }
        .to raise_error(InvoiceTemplates::EvaluationError, described_class::TOO_LARGE_TO_STORE_MESSAGE)
    end

    it "evaluates the largest amount that can be stored" do
      expect(evaluator.evaluate("99999999.99")).to eq(BigDecimal("99999999.99"))
    end

    it "evaluates the smallest amount that can be stored" do
      expect(evaluator.evaluate("-99999999.99")).to eq(BigDecimal("-99999999.99"))
    end

    it "matches the size of the amount column" do
      column = LineItem.columns_hash["amount"]
      scale_factor = 10**column.scale
      largest = BigDecimal(10**(column.precision - column.scale)) - (BigDecimal(1) / scale_factor)
      expect(described_class::MAX_AMOUNT).to eq(largest)
    end
  end

  describe "rounding precision" do
    it "rounds up to a precision inside the accepted range" do
      expect(evaluator.evaluate("ROUNDUP(rent * prorata, 2)")).to eq(BigDecimal("516.13"))
    end

    it "rounds down to a precision inside the accepted range" do
      expect(evaluator.evaluate("ROUNDDOWN(rent * f, 0)")).to eq(516)
    end

    it "rounds down to a negative precision inside the accepted range" do
      expect(evaluator.evaluate("ROUNDDOWN(rent * prorata, -2)")).to eq(500)
    end

    it "rounds with the default precision when none is given" do
      expect(evaluator.evaluate("ROUNDUP(rent * prorata)")).to eq(517)
    end

    it "rejects a precision below the accepted range" do
      expect { Timeout.timeout(5) { evaluator.evaluate("ROUNDUP(n, -100000000)") } }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "rejects a precision below the accepted range in ROUNDDOWN" do
      expect { Timeout.timeout(5) { evaluator.evaluate("ROUNDDOWN(7, -100000000)") } }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "rejects a precision above the accepted range" do
      expect { Timeout.timeout(5) { evaluator.evaluate("ROUNDUP(n, 100000000)") } }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "rejects a precision in scientific notation above the accepted range" do
      expect { Timeout.timeout(5) { evaluator.evaluate("ROUNDUP(n, 1e100000000)") } }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "rejects a fractional precision above the accepted range" do
      expect { Timeout.timeout(5) { evaluator.evaluate("ROUNDUP(n, 12.9)") } }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "truncates a fractional precision inside the accepted range" do
      expect(evaluator.evaluate("ROUNDUP(rent * prorata, 2.9)")).to eq(BigDecimal("516.13"))
    end
  end

  describe "formula limits" do
    rejected = {
      "the exponent operator" => ["10 ^ 100000000", "rent * 10 ^ 100000000", "0.5 ^ 100000000", "2 ^ 0.5"],
      "the shift operators" => ["1 << 100000000", "1 >> -100000000"],
      "an operator that is not documented" => ["5 % 2", "5 & 3", "5 | 3"],
      "a comparison" => ["rent > 100", "rent = 100", "rent != 100"],
      "a logical operator" => ["rent AND 1", "true OR rent", "NOT rent"],
      "a ROUND precision outside the accepted range" => ["ROUND(n, 1e100000000)", "ROUND(n, 13)", "ROUND(n, -13)"],
      "a number of 10^15 or more" => ["1000000000000000", "1e15", "ROUNDUP(1e100000000, 0)",
                                      "ROUND(1e100000000)", "LEN(LEFT(\"ab\", 1e100000000))",
                                      "invoice_date + 1e100000000", "1e100000000 + 1"],
      "a function that is not documented" => ["CONCAT(\"1\", \"2\")", "MIN(rent, 1)",
                                              "ROUNDUP(CONCAT(\"1e\", \"100000000\"), 0)",
                                              "ROUNDDOWN(CONCAT(\"1e\", \"100000000\"))",
                                              "LEN(LEFT(\"ab\", CONCAT(\"1e\", \"100000000\")))",
                                              "LEN(MID(\"ab\", 1, CONCAT(\"1e\", \"100000000\")))"],
      "a list of values" => ["{1, 2}", "MAP({1, 2}, a, a)",
                             "SUM(MAP({1, 2}, a, MAP({3, 4}, b, b)))"],
      "text" => ["ROUNDUP(\"1e100000000\", 0)",
                 "ROUND(\"1e100000000\", 0)",
                 "ROUNDDOWN(\"1e100000000\", 0)",
                 "LEFT(\"ab\", \"1e100000000\")",
                 "MID(\"ab\", \"1e100000000\", 1)",
                 "ROUNDUP(\"1000000000000000\", 0)",
                 "ABS(\"1e100000000\")",
                 "ROUNDUP(\"500\", 0)",
                 "LEN(\"abc\")"],
      "a non-zero number below 0.000000000000001" => ["0.0000000000000001", "1e-100000000 + 1"],
      "a boolean" => ["true"],
      "a date" => ["2026-11-01"],
      "a null value" => ["null", "ROUND(rent, null)"],
      "a case expression" => ["CASE 1 WHEN 1 THEN rent ELSE 0 END", "case rent when 1 then 2 end"],
      "an indexed value" => ["rent[1]"]
    }

    rejected.each do |reason, expressions|
      expressions.each do |expression|
        it "rejects #{expression}, which uses #{reason}" do
          expect(outcome_within(2) { evaluator.evaluate(expression) })
            .to eq([:raised, "InvoiceTemplates::EvaluationError"])
        end
      end
    end

    it "rejects a formula over 1000 characters" do
      expect(outcome_within(2) { evaluator.evaluate("#{'1+' * 500}1") })
        .to eq([:raised, "InvoiceTemplates::EvaluationError"])
    end

    it "still rejects a ROUNDUP precision outside the accepted range" do
      expect(outcome_within(2) { evaluator.evaluate("ROUNDUP(n, 1e100000000)") })
        .to eq([:raised, "InvoiceTemplates::EvaluationError"])
    end

    it "names the function that is not documented" do
      expect { described_class.check_expression!("MIN(rent, 1)") }
        .to raise_error(InvoiceTemplates::EvaluationError, "uses an unsupported function: MIN")
    end

    it "names the operator that is not documented" do
      expect { described_class.check_expression!("rent % 2") }
        .to raise_error(InvoiceTemplates::EvaluationError, "uses an unsupported operator: %")
    end

    it "names a comparison that is not supported" do
      expect { described_class.check_expression!("rent > 100") }
        .to raise_error(InvoiceTemplates::EvaluationError, "uses an unsupported operator: >")
    end

    it "rejects a rounding precision that is written as a constant" do
      expect { described_class.check_expression!("ROUND(rent, 13)") }
        .to raise_error(InvoiceTemplates::EvaluationError, "rounding precision must be between -12 and 12")
    end

    it "rejects a rounding precision that is written as a negative constant" do
      expect { described_class.check_expression!("ROUNDUP(rent, -13)") }
        .to raise_error(InvoiceTemplates::EvaluationError, "rounding precision must be between -12 and 12")
    end

    it "accepts a rounding precision that is written as a constant inside the accepted range" do
      expect { described_class.check_expression!("ROUND(rent, 12)") }.not_to raise_error
    end

    it "reports the computed limit when a computed number is too large to round" do
      expect { evaluator.evaluate("ROUNDUP(1e14 * 1e14 * 100, 0)") }
        .to raise_error(InvoiceTemplates::EvaluationError,
                        "uses a number that is too large to round (must be below 1e30)")
    end

    it "rejects a null value" do
      expect { described_class.check_expression!("null") }
        .to raise_error(InvoiceTemplates::EvaluationError, "uses an unsupported value: null")
    end

    it "names a construct that is not supported" do
      expect { described_class.check_expression!("CASE 1 WHEN 1 THEN rent ELSE 0 END") }
        .to raise_error(InvoiceTemplates::EvaluationError, "uses an unsupported value: a case expression")
    end

    it "leaves a computed rounding precision to the runtime check" do
      expect { described_class.check_expression!("ROUND(rent, rent / 130)") }.not_to raise_error
    end

    it "rejects a computed number that is too large to round" do
      expression = "ROUNDUP(999999999999999 * 999999999999999 * 999999999999999, 0)"
      expect(outcome_within(2) { evaluator.evaluate(expression) })
        .to eq([:raised, "InvoiceTemplates::EvaluationError"])
    end
  end

  describe "within the limits" do
    it "accepts a number just below the largest accepted one" do
      expect { described_class.check_expression!("999999999999999") }.not_to raise_error
    end

    it "evaluates a difference of numbers just below the largest accepted one" do
      expect(evaluator.evaluate("999999999999999 - 999999999999998")).to eq(1)
    end

    it "evaluates a number just above the smallest accepted one" do
      expect(evaluator.evaluate("0.000000000000001 * 1000000000000")).to eq(0)
    end

    it "evaluates scientific notation inside the accepted range" do
      expect(evaluator.evaluate("1e3 + rent")).to eq(2000)
    end

    it "evaluates zero" do
      expect(evaluator.evaluate("0")).to eq(0)
    end

    it "evaluates zero written as a decimal" do
      expect(evaluator.evaluate("0.0")).to eq(0)
    end

    it "evaluates a rounded amount" do
      expect(evaluator.evaluate("ROUND(rent * prorata, 2)")).to eq(BigDecimal("516.13"))
    end

    it "evaluates a rounded amount to a negative precision" do
      expect(evaluator.evaluate("ROUND(rent * prorata, -2)")).to eq(500)
    end

    it "evaluates a formula of exactly 1000 characters", :aggregate_failures do
      expression = "#{'1+' * 499}1".ljust(1000)
      expect(expression.length).to eq(1000)
      expect(evaluator.evaluate(expression)).to eq(500)
    end

    it "evaluates a rounded amount with a fractional precision" do
      expect(evaluator.evaluate("ROUND(rent * prorata, 2.9)")).to eq(BigDecimal("516.13"))
    end

    it "evaluates a negated amount" do
      expect(evaluator.evaluate("-rent")).to eq(-1000)
    end

    it "evaluates a rounded amount with the largest accepted precision" do
      expect(evaluator.evaluate("ROUND(rent, 12)")).to eq(1000)
    end

    it "evaluates a rounded amount whose precision is written as a constant" do
      expect(evaluator.evaluate("ROUND(ROUND(rent * prorata, 2), 2)")).to eq(BigDecimal("516.13"))
    end
  end

  describe ".unknown_identifiers" do
    it "returns an empty array when all identifiers are known" do
      expect(described_class.unknown_identifiers("rent * (prorata - 1)")).to be_empty
    end

    it "ignores literals" do
      expect(described_class.unknown_identifiers("2500")).to be_empty
    end

    it "ignores built-in functions" do
      expect(described_class.unknown_identifiers("ROUND(rent / n, 2)")).to be_empty
    end

    it "lists identifiers that are not Context variables" do
      expect(described_class.unknown_identifiers("rent + maintenance_fee")).to eq(["maintenance_fee"])
    end

    it "raises EvaluationError for unparseable expressions" do
      expect { described_class.unknown_identifiers("rent +* 2") }
        .to raise_error(InvoiceTemplates::EvaluationError)
    end

    it "lists unknown identifiers on the untaken branch of a CASE" do
      expect(described_class.unknown_identifiers("CASE 1 WHEN 1 THEN rent WHEN 2 THEN typo_var END"))
        .to eq(["typo_var"])
    end

    it "lists unknown identifiers short-circuited away by OR" do
      expect(described_class.unknown_identifiers("true OR typo_var")).to eq(["typo_var"])
    end

    it "lists unknown identifiers short-circuited away by AND" do
      expect(described_class.unknown_identifiers("false AND typo_var")).to eq(["typo_var"])
    end

    it "lists unknown identifiers in the untaken arm of an IF" do
      expect(described_class.unknown_identifiers("IF(1 > 0, rent, typo_var)")).to eq(["typo_var"])
    end
  end
end
