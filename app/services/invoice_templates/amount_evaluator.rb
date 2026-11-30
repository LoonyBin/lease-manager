# frozen_string_literal: true

module InvoiceTemplates
  class EvaluationError < StandardError; end

  # Evaluates a line-item amount expression (arithmetic over Context variables)
  # safely via Dentaku. Amounts are rounded to currency precision.
  class AmountEvaluator
    AMOUNT_DECIMAL_PLACES = 2 # not configurable: currency precision for line-item amounts

    # Rounding precision accepted by the rounding functions in an amount
    # formula. Amounts are rounded to currency precision, so a precision
    # outside this range is rejected instead of being applied.
    MAX_ROUNDING_PRECISION = 12

    # Functions an amount formula may call. These are the ones the form's
    # help text documents, and the only ones a formula needs.
    SUPPORTED_FUNCTIONS = %w[ROUND ROUNDUP ROUNDDOWN].freeze

    # Dentaku functions that round, and whose precision we bound. Every
    # supported function rounds.
    ROUNDING_FUNCTIONS = SUPPORTED_FUNCTIONS

    # Longest amount formula accepted.
    MAX_EXPRESSION_LENGTH = 1_000

    # Largest number an amount formula may contain.
    LITERAL_LIMIT = 10**15

    # Largest number the rounding functions may round. A formula can compute
    # a number, and the computed number is checked too.
    MAX_ROUNDING_ARGUMENT = LITERAL_LIMIT**2

    # Smallest non-zero number an amount formula may contain.
    SMALLEST_LITERAL = BigDecimal("1e-15")

    # Operators that have no meaning in an amount formula.
    UNSUPPORTED_OPERATORS = { pow: "^", bitshiftleft: "<<", bitshiftright: ">>" }.freeze

    # Values an amount formula may not hold, other than numbers.
    UNSUPPORTED_VALUES = { string: "text", array: "a list" }.freeze

    # Message for a formula that is too long.
    TOO_LONG_MESSAGE = "is longer than #{MAX_EXPRESSION_LENGTH} characters".freeze

    # Message for a number outside the accepted range.
    OUT_OF_RANGE_MESSAGE = "uses a number outside the accepted range (0.000000000000001 to 999999999999999)"

    def initialize(variables)
      @variables = variables
      @calculator = self.class.calculator
    end

    def evaluate(expression)
      self.class.check_expression!(expression)
      result = @calculator.evaluate!(expression, @variables)
      raise EvaluationError, "did not evaluate to a number" unless result.is_a?(Numeric)

      result.to_d.round(AMOUNT_DECIMAL_PLACES)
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
    #
    # The check reads the expression's tokens instead of computing anything,
    # so it stays fast on any input and never evaluates a value itself. The
    # length is checked before the formula is read, so a long formula is not
    # tokenized at all.
    def self.check_expression!(expression)
      text = expression.to_s
      raise EvaluationError, TOO_LONG_MESSAGE if text.length > MAX_EXPRESSION_LENGTH

      check_tokens!(Dentaku::Tokenizer.new.tokenize(text, raw_date_literals: true))
      nil
    rescue EvaluationError
      raise
    rescue StandardError
      raise EvaluationError, "is not a valid expression"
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
        check_rounding_precision!(precision)

        implementation.call(numeric, precision.to_i)
      end
    end

    # Checks that the number that is rounded is not too large. The number is
    # compared as a number, before it is rounded, so a computed number that is
    # too large is rejected instead of being rounded.
    def self.check_rounding_argument!(numeric)
      return if numeric.abs < MAX_ROUNDING_ARGUMENT

      raise EvaluationError, OUT_OF_RANGE_MESSAGE
    end

    # Checks that the precision is inside the accepted range. The precision is
    # compared as a number, before it is truncated to an integer, so a
    # precision written in scientific notation is rejected like any other
    # out-of-range value.
    def self.check_rounding_precision!(precision)
      return if precision.abs <= MAX_ROUNDING_PRECISION

      raise EvaluationError,
            "rounding precision must be between -#{MAX_ROUNDING_PRECISION} and #{MAX_ROUNDING_PRECISION}"
    end

    # Checks every token of the formula: the operators it may use, the
    # functions it may call, and the values it may hold.
    def self.check_tokens!(tokens)
      tokens.each do |token|
        check_operator!(token)
        check_function!(token)
        check_value!(token)
      end
    end

    # Checks that the formula does not use an operator that has no meaning in
    # an amount formula.
    def self.check_operator!(token)
      return unless token.operator? && UNSUPPORTED_OPERATORS.key?(token.value)

      raise EvaluationError, "uses an unsupported operator: #{UNSUPPORTED_OPERATORS[token.value]}"
    end

    # Checks that the formula only calls the functions the form documents.
    def self.check_function!(token)
      return unless token.category == :function
      return if SUPPORTED_FUNCTIONS.include?(token.value.to_s.upcase)

      raise EvaluationError, "uses an unsupported function: #{token.raw_value.to_s.strip.upcase}"
    end

    # Checks the values the formula may hold. A formula is arithmetic over the
    # template variables, so it holds numbers and nothing else.
    def self.check_value!(token)
      check_literal!(token.value) if token.category == :numeric
      return unless UNSUPPORTED_VALUES.key?(token.category)

      raise EvaluationError, "uses an unsupported value: #{UNSUPPORTED_VALUES[token.category]}"
    end

    # Checks that a number written in the formula is inside the accepted
    # range. Zero is accepted, so a formula can use it freely.
    def self.check_literal!(value)
      return if value.zero?

      magnitude = value.abs
      return if magnitude >= SMALLEST_LITERAL && magnitude < LITERAL_LIMIT

      raise EvaluationError, OUT_OF_RANGE_MESSAGE
    end

    private_class_method :bounded_rounding, :check_rounding_argument!, :check_rounding_precision!,
                         :check_tokens!, :check_operator!, :check_function!, :check_value!,
                         :check_literal!
  end
end
