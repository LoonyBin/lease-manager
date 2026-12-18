# frozen_string_literal: true

class Lease < ApplicationRecord
  include Lease::RentCalculation
  include Lease::Renewable
  include Lease::CapacityCheck
  include Lease::Reminding
  # Lease::AllowedProperties comes after every other validation so that its
  # "property" error is added in the same place as the "must exist" error of
  # an unknown property id (which comes from belongs_to, below). Otherwise the
  # two answers would differ in the order of their keys. The tenant concern
  # below has the same requirement, so it must sit directly under the
  # belongs_to declarations.
  include Lease::AllowedProperties

  VALID_STATUSES = %w[active expired terminated upcoming archived].freeze

  scope :not_archived, -> { where(archived_at: nil) }

  scope :by_status, lambda { |status|
    case status.to_s
    when "archived"
      where.not(archived_at: nil)
    when "terminated"
      where.not(terminated_on: nil).where(archived_at: nil)
    when "expired"
      where(terminated_on: nil)
        .where.not(duration_months: nil)
        .where("start_date + (duration_months * interval '1 month') < CURRENT_DATE")
    when "active"
      where(terminated_on: nil)
        .where("start_date <= CURRENT_DATE")
        .where(
          "duration_months IS NULL OR start_date + (duration_months * interval '1 month') >= CURRENT_DATE"
        )
    when "upcoming"
      where(terminated_on: nil)
        .where("start_date > CURRENT_DATE")
    else
      none
    end
  }

  def self.ransackable_scopes(*)
    %i[by_status]
  end

  # Ransack allowlist — keep in sync with app/views/leases/_search.html.haml and _sort.html.haml.
  # property/tenant carry the *_name filters and sorts; property_id/tenant_id serve the
  # properties/show and tenants/show "View all" links. (end_date is a Ruby method, not a column,
  # so its sort option is already a silent no-op and is intentionally not allowlisted — see #173.)
  # Endless defs keep this already-long class under Metrics/ClassLength.
  def self.ransackable_attributes(_auth_object = nil) = %w[start_date rent_amount property_id tenant_id]

  def self.ransackable_associations(_auth_object = nil) = %w[property tenant]

  belongs_to :property
  belongs_to :tenant
  # Lease::AllowedChoices comes directly below the belongs_to declarations, so
  # that its "tenant" error is added in the same place as the "must exist"
  # error of an unknown tenant id. Otherwise a tenant the user may not see and
  # a tenant that does not exist would differ in the order of their keys.
  include Lease::AllowedChoices

  has_many :invoices, dependent: :destroy
  has_many :invoice_templates, dependent: :destroy
  has_many :payments, dependent: :destroy
  has_many :entries, dependent: :destroy

  has_many_attached :documents

  before_validation :set_default_property_schedule

  after_create :handle_security_deposit_creation
  after_create :create_default_invoice_templates
  # Only a first termination (no date to a date) is an event that gets a
  # deposit document. Correcting or clearing the date must not write one again (#388).
  after_update :handle_security_deposit_termination, if: -> { saved_change_to_terminated_on?(from: nil) }

  validates :start_date, presence: true
  validates :duration_months, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :payment_due_in, presence: true
  validate :payment_due_in_non_negative

  validate :termination_date_after_start_date
  validates :archived_at, absence: true, unless: :terminated_on?

  # rubocop:disable-next Rails/SkipsModelValidations -- Intentionally skip callbacks to avoid infinite loops
  def recalculate_cached_balance!
    update_column(:cached_balance, invoices.unsettled.sum(:balance))
  end

  def overdue_balance
    @overdue_balance ||= invoices.overdue.sum(:balance)
  end

  def near_due_balance
    @near_due_balance ||= invoices.near_due.sum(:balance)
  end

  def archived? = archived_at.present?

  def end_date
    return terminated_on if terminated_on.present?
    return nil unless start_date && duration_months

    (start_date + (duration_months - 1).months).end_of_month
  end

  def termination_date_after_start_date
    return if terminated_on.blank? || start_date.blank?

    return unless terminated_on <= start_date

    errors.add(:terminated_on, "must be after the start date")
  end

  def to_s = "#{property.name}/#{start_date}(#{tenant.name})"

  private

  def payment_due_in_non_negative
    return if payment_due_in.blank?

    errors.add(:payment_due_in, "must be non-negative") if payment_due_in.to_i.negative?
  end

  def set_default_property_schedule
    return if property_schedule.present?

    # The default is built from the property the form may show, not from the
    # property itself. A property the acting user may not choose is refused,
    # so the schedule must not give away its name or its address either.
    shown_property = display_property
    self.property_schedule = [shown_property&.name, shown_property&.address].compact_blank.join(", ")
  end

  def handle_security_deposit_creation
    SecurityDepositInvoicer.new(self).call
  end

  def create_default_invoice_templates
    if renewed_from.present?
      copy_invoice_templates_from(renewed_from)
    else
      InvoiceTemplates::DefaultBuilder.new(self).call.save!
    end
  rescue ActiveRecord::RecordInvalid => e
    # A lease without templates is still usable (the invoice audit page
    # surfaces it); never fail lease creation over its default template.
    Rails.logger.error("Default invoice template creation failed for lease #{id}: #{e.message}")
  end

  def handle_security_deposit_termination
    SecurityDepositInvoicer.new(self).call
  end
end
