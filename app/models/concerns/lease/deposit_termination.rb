# frozen_string_literal: true

class Lease
  # A lease's first termination (no date to a date) writes its security
  # deposit document. Correcting or clearing the date does not (#388).
  #
  # Two requests can load the lease before either of them saves, so both
  # copies hold "no date" in memory and both would call themselves the first
  # termination. The decision is therefore made from the stored date, read
  # under the lease's row lock inside the save's transaction: the second
  # request waits for the first to commit, reads its date, and writes no
  # document (#396).
  module DepositTermination
    extend ActiveSupport::Concern

    included do
      before_update :note_first_termination
      after_update :write_termination_deposit_document, if: :first_termination?
    end

    private

    # Whether this save is the lease's first termination. The stored date is
    # read under the row lock, so a request that waits for the lock sees the
    # date the first request committed.
    def note_first_termination
      @first_termination = will_save_change_to_terminated_on?(from: nil) &&
                           Lease.where(id: id).lock.pick(:terminated_on).nil?
    end

    def first_termination?
      @first_termination == true
    end

    # The check before the save takes no lock, so a renewal it saw can be
    # unlinked before the refund is written. If the invoice line then refuses
    # an oversized deposit, the save still has to say why it failed.
    def write_termination_deposit_document
      SecurityDepositInvoicer.new(self).call
    rescue ActiveRecord::RecordInvalid
      add_oversized_deposit_error if security_deposit.round(2) > LineItem::MAX_AMOUNT
      raise
    end
  end
end
