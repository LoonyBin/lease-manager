# frozen_string_literal: true

class SecurityDepositInvoicer
  def initialize(lease)
    @lease = lease
  end

  def call
    return if event.nil?
    return if amount.nil? || amount.zero?

    create_document
  end

  # The amount of the document #call would create, or nil when it would create
  # none. Lease uses it to refuse a save whose document could not be stored.
  def document_amount
    return if event.nil?

    amount&.abs
  end

  private

  def create_document
    invoice = Invoice.create!(
      lease: @lease,
      date: date,
      status: :draft,
      document_type: document_type
    )

    create_line_item(invoice)
  end

  def create_line_item(invoice)
    invoice.line_items.create!(
      name: description,
      amount: amount.abs,
      category: "security_deposit"
    )
  end

  def event
    @event ||= if @lease.terminated_on?
                 :termination unless renewed?
               elsif @lease.renewed_from.present?
                 :renewal
               else
                 :new
               end
  end

  def termination?
    event == :termination
  end

  def renewal?
    event == :renewal
  end

  def new?
    event == :new
  end

  def document_type
    return :invoice if new?
    return :credit_note if termination?

    # it's renewal
    amount.positive? ? :invoice : :credit_note
  end

  def date
    return @lease.terminated_on if termination?

    [Date.current, @lease.start_date].min
  end

  def amount
    @amount ||= if new? || termination?
                  @lease.security_deposit
                else
                  @lease.security_deposit - renewed_from_deposit
                end
  end

  # Another request may have renewed the lease, or changed the deposit of the
  # lease it renews, after this lease was loaded, so both are read from the
  # database rather than from an association cached earlier.
  def renewed?
    # An unsaved lease has no id, and a query for one would match every lease
    # that renews nothing.
    return false if @lease.new_record?

    Lease.unscoped.exists?(renewed_from_id: @lease.id)
  end

  def renewed_from_deposit
    return @lease.renewed_from.security_deposit if @lease.renewed_from_id.nil?

    Lease.unscoped.find(@lease.renewed_from_id).security_deposit
  end

  def description
    return "Security Deposit" if new?
    return "Security Deposit Refund" if termination?

    amount.positive? ? "Security Deposit Top-up" : "Security Deposit Refund/Adjustment"
  end
end
