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

    # Dentaku functions that round, and whose precision we bound.
    ROUNDING_FUNCTIONS = %w[ROUND ROUNDUP ROUNDDOWN].freeze

    # Longest amount formula accepted.
    MAX_EXPRESSION_LENGTH = 1_000

    # Largest number an amount formula may contain.
    LITERAL_LIMIT = 10**15

    # Smallest non-zero number an amount formula may contain.
    SMALLEST_LITERAL = BigDecimal("1e-15")

    # Operators that have no meaning in an amount formula.
    UNSUPPORTED_OPERATORS = { pow: "^", bitshiftleft: "<<", bitshiftright: ">>" }.freeze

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

    # Wraps Dentaku's own rounding function: the precision is checked before
    # any rounding happens, and everything else is left to Dentaku unchanged.
    def self.bounded_rounding(name)
      implementation = Dentaku::AST::Function.get(name).implementation

      lambda do |numeric, precision = 0|
        precision = Dentaku::NumericParser.ensure_numeric!(precision || 0)
        # The precision is compared as a number, before it is truncated to an
        # integer, so a precision written in scientific notation is rejected
        # like any other out-of-range value.
        unless precision.abs <= MAX_ROUNDING_PRECISION
          raise EvaluationError,
                "rounding precision must be between -#{MAX_ROUNDING_PRECISION} and #{MAX_ROUNDING_PRECISION}"
        end

        implementation.call(numeric, precision.to_i)
      end
    end
    private_class_method :bounded_rounding

    # Checks an amount expression against the accepted limits, before Dentaku
    # evaluates it. Raises EvaluationError when the expression is outside
    # them.
    #
    # The check reads the expression's tokens instead of computing anything,
    # so it stays fast on any input and never evaluates a value itself.
    def self.check_expression!(expression)
      text = expression.to_s
      check_length!(text)
      check_tokens!(Dentaku::Tokenizer.new.tokenize(text, raw_date_literals: true))
      nil
    rescue EvaluationError
      raise
    rescue StandardError
      raise EvaluationError, "is not a valid expression"
    end

    # Checks that the formula is not longer than the accepted limit.
    def self.check_length!(text)
      return unless text.length > MAX_EXPRESSION_LENGTH

      raise EvaluationError, "is longer than #{MAX_EXPRESSION_LENGTH} characters"
    end
    private_class_method :check_length!

    # Checks every token of the formula: the operators it may use, and the
    # numbers it may contain.
    def self.check_tokens!(tokens)
      tokens.each do |token|
        if token.operator? && UNSUPPORTED_OPERATORS.key?(token.value)
          raise EvaluationError, "uses an unsupported operator: #{UNSUPPORTED_OPERATORS[token.value]}"
        end

        check_literal!(token.value) if token.category == :numeric
        check_text_number!(token.value) if token.category == :string
      end
    end
    private_class_method :check_tokens!

    # Checks a number written as text. Dentaku turns text that names a number
    # into a number when it uses it as one, so such text is checked like a
    # number written directly. Text that is not a number is left alone.
    def self.check_text_number!(value)
      number = Dentaku::NumericParser.parse_string(value)
      return if number.nil?

      check_literal!(number)
    end
    private_class_method :check_text_number!

    # Checks that a number written in the formula is inside the accepted
    # range. Zero is accepted, so a formula can use it freely.
    def self.check_literal!(value)
      return if value.zero?

      magnitude = value.abs
      return if magnitude >= SMALLEST_LITERAL && magnitude < LITERAL_LIMIT

      raise EvaluationError,
            "uses a number outside the accepted range (0.000000000000001 to 999999999999999)"
    end
    private_class_method :check_literal!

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
  end
end
