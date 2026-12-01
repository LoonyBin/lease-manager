# frozen_string_literal: true

module InvoiceTemplates
  # The rules an amount formula must satisfy. The rules are checked against
  # the formula's tokens, so a formula is never evaluated to check it.
  class AmountFormula
    # Longest amount formula accepted.
    MAX_EXPRESSION_LENGTH = 1_000

    # Largest number an amount formula may contain.
    LITERAL_LIMIT = 10**15

    # Smallest non-zero number an amount formula may contain.
    SMALLEST_LITERAL = BigDecimal("1e-15")

    # Rounding precision accepted by the rounding functions in an amount
    # formula. Amounts are rounded to currency precision, so a precision
    # outside this range is rejected instead of being applied.
    MAX_PRECISION = 12

    # Functions an amount formula may call. These are the ones the form's
    # help text documents, and the only ones a formula needs.
    SUPPORTED_FUNCTIONS = %w[ROUND ROUNDUP ROUNDDOWN].freeze

    # Operators an amount formula may use. These are the ones the form's
    # help text documents, plus the unary minus.
    SUPPORTED_OPERATORS = %i[add subtract multiply divide negate].freeze

    # Token categories that hold an operator. An amount formula is
    # arithmetic, so a comparison or a logical operator is not supported
    # either.
    OPERATOR_CATEGORIES = %i[operator comparator combinator].freeze

    # Token categories an amount formula may hold. A formula is arithmetic
    # over the template variables, so it holds numbers, the variables, the
    # operators and the parentheses of the calls it makes. Every other
    # category is rejected.
    SUPPORTED_CATEGORIES = %i[numeric identifier operator grouping function].freeze

    # Values an amount formula may not hold, other than numbers.
    UNSUPPORTED_VALUES = {
      string: "text", array: "a list", logical: "a boolean", datetime: "a date", null: "null",
      case: "a case expression", access: "an indexed value"
    }.freeze

    # Message for a formula that is too long.
    TOO_LONG_MESSAGE = "is longer than #{MAX_EXPRESSION_LENGTH} characters".freeze

    # Message for a number outside the accepted range.
    OUT_OF_RANGE_MESSAGE = "uses a number outside the accepted range (0.000000000000001 to 999999999999999)"

    # Message for a rounding precision outside the accepted range.
    PRECISION_MESSAGE = "rounding precision must be between -#{MAX_PRECISION} and #{MAX_PRECISION}".freeze

    class << self
      # Checks an amount expression against the accepted limits, before Dentaku
      # evaluates it. Raises EvaluationError when the expression is outside
      # them.
      #
      # The check reads the expression's tokens instead of computing anything,
      # so it stays fast on any input and never evaluates a value itself. The
      # length is checked before the formula is read, so a long formula is not
      # tokenized at all.
      def check!(expression)
        text = expression.to_s
        raise EvaluationError, TOO_LONG_MESSAGE if text.length > MAX_EXPRESSION_LENGTH

        check_tokens!(Dentaku::Tokenizer.new.tokenize(text, raw_date_literals: true))
      rescue EvaluationError
        raise
      rescue StandardError
        raise EvaluationError, "is not a valid expression"
      end

      # Checks the precision of a rounding call. The precision is compared as
      # a number, before it is truncated to an integer, so a precision written
      # in scientific notation is rejected like any other out-of-range value.
      def check_rounding_precision!(precision)
        return if precision.abs <= MAX_PRECISION

        raise EvaluationError, PRECISION_MESSAGE
      end

      private

      # Checks every token of the formula: the operators it may use, the
      # functions it may call, and the values it may hold.
      def check_tokens!(tokens)
        tokens.each do |token|
          check_operator!(token)
          check_function!(token)
          check_value!(token)
        end

        check_rounding_precision_arguments!(tokens)
      end

      # Checks that the formula only uses the operators an amount formula
      # supports. A comparison or a logical operator is rejected as well: an
      # amount formula is arithmetic, and neither of them produces an amount.
      def check_operator!(token)
        return unless OPERATOR_CATEGORIES.include?(token.category)
        return if token.category == :operator && SUPPORTED_OPERATORS.include?(token.value)

        raise EvaluationError, "uses an unsupported operator: #{token.raw_value.to_s.strip}"
      end

      # Checks that the formula only calls the functions the form documents.
      def check_function!(token)
        return unless token.category == :function
        return if SUPPORTED_FUNCTIONS.include?(token.value.to_s.upcase)

        raise EvaluationError, "uses an unsupported function: #{token.raw_value.to_s.strip.upcase}"
      end

      # Checks the values the formula may hold. A formula is arithmetic over
      # the template variables, so it holds numbers and nothing else. A token
      # whose category is not supported is rejected, so a construct the
      # tokenizer reports in a category of its own is refused as well.
      def check_value!(token)
        return check_literal!(token.value) if token.category == :numeric
        return if SUPPORTED_CATEGORIES.include?(token.category)

        description = UNSUPPORTED_VALUES.fetch(token.category, token.category.to_s.tr("_", " "))
        raise EvaluationError, "uses an unsupported value: #{description}"
      end

      # Checks that a number written in the formula is inside the accepted
      # range. Zero is accepted, so a formula can use it freely.
      def check_literal!(value)
        return if value.zero? || (value.abs >= SMALLEST_LITERAL && value.abs < LITERAL_LIMIT)

        raise EvaluationError, OUT_OF_RANGE_MESSAGE
      end

      # Checks the precision of every rounding call the formula makes. A
      # precision that is written as a constant is checked here, so a formula
      # outside the accepted range is reported when the template is saved. A
      # precision that the formula computes is checked when the formula runs.
      def check_rounding_precision_arguments!(tokens)
        tokens.each_with_index do |token, index|
          next unless token.category == :function && SUPPORTED_FUNCTIONS.include?(token.value.to_s.upcase)

          precision = constant_number(argument_tokens(tokens, index))
          check_rounding_precision!(precision) unless precision.nil?
        end
      end

      # The tokens of the last argument of a call. The rounding functions take
      # the precision as their last argument.
      def argument_tokens(tokens, function_index)
        close = closing_index(tokens, function_index)
        return nil if close.nil?

        comma = last_comma_index(tokens, function_index, close)
        return nil if comma.nil?

        tokens[(comma + 1)...close]
      end

      # The index of the parenthesis that closes a call.
      def closing_index(tokens, function_index)
        depth = 0

        tokens[(function_index + 1)..].to_a.each_with_index do |token, offset|
          depth += 1 if token.open?
          depth -= 1 if token.close?
          return function_index + 1 + offset if token.close? && depth.zero?
        end

        nil
      end

      # The index of the comma that separates the last argument of a call
      # from the one before it.
      def last_comma_index(tokens, function_index, close_index)
        depth = 0
        comma = nil

        tokens[(function_index + 1)...close_index].each_with_index do |token, offset|
          depth += 1 if token.open?
          depth -= 1 if token.close?
          comma = function_index + 1 + offset if depth == 1 && token.grouping? && token.value == :comma
        end

        comma
      end

      # The number a group of tokens writes, when the tokens write one
      # constant number. A constant is a single number, optionally with a
      # unary minus in front of it. Anything else — a variable, or an
      # expression that computes the number — returns nil, so the runtime
      # check handles it.
      def constant_number(tokens)
        return nil if tokens.blank?

        sign = tokens.first.value == :negate ? -1 : 1
        literal = sign == -1 ? tokens.drop(1) : tokens
        return nil unless literal.one? && literal.first.category == :numeric

        sign * literal.first.value
      end
    end
  end
end
