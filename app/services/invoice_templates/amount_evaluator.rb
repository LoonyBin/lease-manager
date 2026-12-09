# frozen_string_literal: true

module InvoiceTemplates
  class EvaluationError < StandardError; end

  # Evaluates a line-item amount expression (arithmetic over Context variables)
  # safely via Dentaku. Amounts are rounded to currency precision.
  #
  # The rules an expression must satisfy live in AmountFormula.
  class AmountEvaluator
    AMOUNT_DECIMAL_PLACES = 2 # not configurable: currency precision for line-item amounts

    # Dentaku functions that round, and whose precision we bound. Every
    # supported function rounds.
    ROUNDING_FUNCTIONS = AmountFormula::SUPPORTED_FUNCTIONS

    # Largest number the rounding functions may round. A formula can compute
    # a number, and the computed number is checked too.
    MAX_ROUNDING_ARGUMENT = AmountFormula::LITERAL_LIMIT**2

    # Message for a computed number that is too large to round. It is a
    # different limit from the range a formula may write a number in, so it
    # has its own message.
    TOO_LARGE_TO_ROUND_MESSAGE = "uses a number that is too large to round (must be below 1e30)"

    # Largest amount a line item can hold. The amount is stored in
    # `line_items.amount`, a `decimal(10,2)` column, so 99999999.99 is the
    # largest value it can store. A larger amount cannot be saved, so it is
    # rejected before anything is saved.
    MAX_AMOUNT = BigDecimal("99999999.99")

    # Message for an amount that the amount column cannot store.
    TOO_LARGE_TO_STORE_MESSAGE = "evaluates to an amount that is too large to store " \
                                 "(must be between -99999999.99 and 99999999.99)"

    def initialize(variables)
      @variables = variables
      @calculator = self.class.calculator
    end

    def evaluate(expression)
      self.class.check_expression!(expression)
      result = @calculator.evaluate!(expression, @variables)
      raise EvaluationError, "did not evaluate to a number" unless result.is_a?(Numeric)

      amount = result.to_d.round(AMOUNT_DECIMAL_PLACES)
      raise EvaluationError, TOO_LARGE_TO_STORE_MESSAGE if amount.abs > MAX_AMOUNT

      amount
    rescue EvaluationError
      raise
    rescue StandardError => e
      raise EvaluationError, e.message
    end

    # Calculator with the rounding functions replaced by bounded versions.
    # Each evaluator gets its own calculator, so no state is shared between
    # expressions or between leases.
    def self.calculator
      calculator = Dentaku::Calculator.new
      ROUNDING_FUNCTIONS.each do |name|
        calculator.add_function(name, :numeric, bounded_rounding(name))
      end
      calculator
    end

    # Checks an amount expression against the accepted limits, before Dentaku
    # evaluates it. Raises EvaluationError when the expression is outside
    # them.
    def self.check_expression!(expression)
      AmountFormula.check!(expression)
    end

    # Identifiers referenced by the expression that are not Context variables.
    # Raises EvaluationError when the expression cannot be parsed.
    #
    # Uses `identifiers` rather than `dependencies`: since dentaku 4.0 the
    # latter prunes identifiers it can prove are never read (the untaken branch
    # of a statically resolvable CASE, the short-circuited side of AND/OR), so
    # a typo hiding on a dead branch would validate clean and only fail later
    # at invoice generation, when a different lease makes that branch live.
    def self.unknown_identifiers(expression)
      identifiers = Dentaku::Calculator.new.identifiers(expression)
      identifiers.map(&:to_s) - Context::VARIABLE_NAMES
    rescue StandardError => e
      raise EvaluationError, e.message
    end

    # Wraps Dentaku's own rounding function: the precision is checked before
    # any rounding happens, and everything else is left to Dentaku unchanged.
    def self.bounded_rounding(name)
      implementation = Dentaku::AST::Function.get(name).implementation

      lambda do |numeric, precision = 0|
        numeric = Dentaku::NumericParser.ensure_numeric!(numeric)
        precision = Dentaku::NumericParser.ensure_numeric!(precision || 0)
        check_rounding_argument!(numeric)
        AmountFormula.check_rounding_precision!(precision)

        implementation.call(numeric, precision.to_i)
      end
    end

    # Checks that the number that is rounded is not too large. The number is
    # compared as a number, before it is rounded, so a computed number that is
    # too large is rejected instead of being rounded.
    def self.check_rounding_argument!(numeric)
      return if numeric.abs < MAX_ROUNDING_ARGUMENT

      raise EvaluationError, TOO_LARGE_TO_ROUND_MESSAGE
    end

    private_class_method :bounded_rounding, :check_rounding_argument!
  end
end
