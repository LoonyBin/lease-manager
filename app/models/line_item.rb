# frozen_string_literal: true

class LineItem < ApplicationRecord
  belongs_to :invoice, touch: true

  # Largest amount the amount column can hold. Every money column in the
  # schema is `decimal(10,2)`, so 99999999.99 is the largest value any of
  # them stores. A larger amount cannot be saved at all, so it is refused
  # before the database sees it.
  MAX_AMOUNT = BigDecimal("99999999.99")

  validates :name, presence: true
  validates :amount, presence: true, numericality: true
  validates :category, presence: true
  validate :amount_storable

  def tax_amount
    return BigDecimal(0) if tax_rate.blank?

    (amount * (tax_rate / 100.0)).round(2)
  end

  def total
    amount + tax_amount
  end

  def taxable?
    %w[rent].include?(category)
  end

  # Ships the derived figures the invoice page shows, so a JSON client reading
  # nested line items doesn't have to re-derive them from +amount+ and
  # +tax_rate+ and hope it rounds the same way this does. Hooks
  # +serializable_hash+ rather than +as_json+ because that is what a parent's
  # :include option calls on each associated record; +as_json+ routes here too.
  def serializable_hash(options = nil)
    options = (options || {}).symbolize_keys
    options[:methods] = Array(options[:methods]) | %i[tax_amount total]
    super
  end

  private

  # A separate validation, not another numericality option: a shared message
  # would also replace "is not a number", and two numericality validators
  # would report a non-number twice. Rails rounds the amount to the column's
  # scale when it casts it, so 99999999.995 arrives here as 100000000.00.
  #
  # An amount that is not a number is left to the numericality validation. The
  # column casts "100000000abc" to 100000000, so without this guard a
  # malformed amount would carry a size error on top of "is not a number".
  def amount_storable
    return if errors.of_kind?(:amount, :not_a_number)
    return if amount.nil? || amount.abs <= MAX_AMOUNT

    errors.add(:amount, "is too large to store (must be between -99,999,999.99 and 99,999,999.99)")
  end
end
