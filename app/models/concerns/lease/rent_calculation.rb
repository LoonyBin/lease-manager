# frozen_string_literal: true

class Lease
  module RentCalculation
    extend ActiveSupport::Concern

    # Largest rent a lease may be given. Rent is the base of every invoice
    # amount, and the columns those amounts are stored in are decimal(10,2),
    # whose largest value is 99,999,999.99. The rent column itself has no
    # precision limit, so without this bound it would accept a number of any
    # length.
    MAX_RENT_AMOUNT = BigDecimal("99999999.99")

    included do
      enum :enhancement_type, { percentage: 0, fixed: 1, inherit: 2 }
      enum :security_deposit_type, { months: 0, fixed: 1 }, prefix: :security_deposit

      validates :rent_amount, presence: true, numericality: { greater_than: 0 }
      validate :rent_amount_within_limit, if: :will_save_change_to_rent_amount?
      # Rent is compounded once per period, so the lease length bounds that work.
      validates :duration_months, numericality: { less_than_or_equal_to: 1200 }, allow_nil: true
      # Periods are counted from start_date, so the start and termination dates are held
      # to the same window as invoice dates.
      validates :start_date, :terminated_on, inclusion: { in: Invoice::DATE_RANGE }, allow_nil: true
      validates :enhancement_period_months, presence: true, numericality: { only_integer: true, greater_than: 0 }
      validates :security_deposit_value, presence: true,
                                         numericality: { greater_than_or_equal_to: 0 }
      validate :security_deposit_within_limit
      validates :enhancement_amount, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true,
                                     unless: :inherit?
      validate :inheriting_lease_has_renewal_source, if: :inherit?
      validates :tax_rate, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }, allow_nil: true
    end

    def current_rent_at(date)
      source = inheritance_source
      return source.rent_amount if date < source.start_date

      periods = source.months_between(source.start_date, date) / source.enhancement_period_months
      source.calculate_enhanced_rent(periods)
    end

    # The lease an inheriting lease takes its rent from: the oldest ancestor of
    # the chain. The walk stops as soon as it reaches a lease it has already
    # visited, so a chain that loops cannot recurse forever. A chain that loops
    # has no oldest ancestor, so the lease keeps its own rent, which is what an
    # inheriting lease would do anyway.
    def inheritance_source
      lease = self
      visited = Set.new
      visited << lease.id if lease.id.present?

      while lease.inherit? && lease.renewed_from.present?
        parent = lease.renewed_from
        return self if visited.include?(parent.id)

        visited << parent.id
        lease = parent
      end

      lease
    end

    def months_between(from, to)
      ((to.year * 12) + to.month) - ((from.year * 12) + from.month)
    end

    def calculate_enhanced_rent(periods)
      periods.times.reduce(rent_amount) do |current_rent, _|
        current_rent + calculate_increase(current_rent)
      end
    end

    def calculate_increase(current_rent)
      return 0 unless enhancement_amount.to_f.positive?

      if percentage?
        current_rent * (enhancement_amount / 100.0)
      elsif fixed?
        enhancement_amount
      else
        0
      end
    end

    def security_deposit
      return 0 unless security_deposit_value&.positive?

      security_deposit_months? ? rent_amount * security_deposit_value : security_deposit_value
    end

    DEPOSIT_ATTRIBUTES = %w[rent_amount security_deposit_type security_deposit_value].freeze

    private

    # The rent may not be set above the largest value the money columns can
    # hold. A rent that is not a number is left to the numericality
    # validation, so that such a rent is reported once and not twice.
    #
    # The bound is checked only when the rent changes. A lease that is already
    # stored above it keeps working: an edit of another field, a termination,
    # an archive, and the termination a renewal performs on the lease it
    # renews all save the lease without touching its rent.
    def rent_amount_within_limit
      return if rent_amount.nil?
      return if errors.of_kind?(:rent_amount, :not_a_number)
      return if rent_amount <= MAX_RENT_AMOUNT

      errors.add(:rent_amount, :less_than_or_equal_to, count: "99,999,999.99")
    end

    # A security deposit becomes an invoice line, so it may not pass the largest
    # amount a line can hold. Two amounts are checked: the lease's own deposit,
    # when something that sets it changes (so an oversized deposit never reaches
    # the database), and the amount SecurityDepositInvoicer will write on this
    # save (a new lease, or a termination), so that the save is refused instead
    # of failing inside the invoicer's callback. The invoicer is asked, so a
    # termination that writes no document, such as the one a renewal performs,
    # is not checked.
    #
    # A line's amount is rounded to two decimals before it is judged, so these
    # amounts are too: a deposit of months can work out with more decimals.
    #
    # A lease already stored above the bound keeps working: an edit that
    # touches neither the deposit nor the termination date is not checked.
    def security_deposit_within_limit
      return if errors.include?(:rent_amount) || errors.include?(:security_deposit_value)

      amounts = [deposit_as_it_will_be_stored, (invoice_document_amount if invoicer_will_run?)]
      add_oversized_deposit_error if amounts.compact.any? { |amount| amount.abs.round(2) > LineItem::MAX_AMOUNT }
    end

    def add_oversized_deposit_error
      errors.add(:security_deposit_value,
                 "gives a security deposit above 99,999,999.99, the largest amount an invoice can hold")
    end

    # The invoicer reads the lease this one renews, or the renewal this one
    # has, from the database. A new renewal reads the lease it renews, which
    # another save may change or move to another owner, so the renewal link
    # lock is taken before that lease is first loaded: what is read here and in
    # Lease::Renewable's checks then stays what the save writes, and the lock
    # order stays the one Lease::Renewable uses. A first termination takes
    # no lock here, and the invoicer decides again under the row lock in the
    # callback. A renewal can be added or unlinked in between: the check then
    # refuses a termination that would have written nothing, or the callback
    # refuses the refund and names the deposit. Locking would also make two
    # terminations queue before the row lock that settles which one is the
    # first.
    #
    # The invoicer's amount may depend on the lease being renewed. A source the
    # user may not name counts as absent (the renewal rule refuses it), so its
    # deposit never takes part: otherwise the error would reveal that the lease
    # exists and what its deposit is.
    def invoice_document_amount
      amount = -> { SecurityDepositInvoicer.new(self).document_amount if renewal_source_selectable? }
      new_record? && renewed_from_id? ? with_renewal_link_lock(&amount) : amount.call
    end

    # Mirrors the callbacks in Lease: a new lease, or a first termination.
    def invoicer_will_run?
      new_record? || will_save_change_to_terminated_on?(from: nil)
    end

    # Rails writes only the changed columns, so a stale instance (another
    # request saved the rent or the deposit in the meantime) would otherwise
    # be judged on values that are not the ones the row will hold. When the
    # rent or a deposit field changes, the row is read under a lock, which
    # lasts until the save's transaction ends, and this instance's changes are
    # laid over it. Whether the deposit changes is decided on that result, not
    # on this instance's possibly stale type. A deposit that stays as stored
    # (a rent edit on a fixed deposit, even an oversized legacy one) is not
    # checked. Returns nil when there is nothing to check.
    def deposit_as_it_will_be_stored
      return security_deposit if new_record?
      return unless changes_to_save.keys.intersect?(DEPOSIT_ATTRIBUTES)

      # The renewal link lock comes first, as it does in Lease::Renewable's
      # validations and in a renewal's own save. Taking the row lock first
      # would let this save and a renewal creation wait for each other.
      with_renewal_link_lock { locked_deposit_change }
    end

    def locked_deposit_change
      current = self.class.unscoped.lock.find(id)
      before = current.security_deposit
      current.assign_attributes(changes_to_save.transform_values(&:last).slice(*DEPOSIT_ATTRIBUTES))
      after = current.security_deposit
      after unless after == before
    end

    # A lease the acting user may not name counts as no lease, so the answer
    # is the same for both. The check itself lives in Lease::Renewable.
    def inheriting_lease_has_renewal_source
      return if renewed_from.present? && renewal_source_selectable?

      errors.add(:renewed_from, :blank)
    end
  end
end
