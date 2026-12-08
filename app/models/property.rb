# frozen_string_literal: true

class Property < ApplicationRecord
  belongs_to :owner

  has_many :leases, dependent: :destroy

  # When the controller sets the owners the acting user may choose, a new or
  # changed owner must be one of them; unknown and unavailable owners get the
  # same error.
  attr_accessor :selectable_owners

  validates :name, presence: true
  validates :capacity, presence: true, numericality: { greater_than: 0, only_integer: true }
  validates :unit, presence: true
  validate :owner_is_selectable

  # Ransack allowlist — keep in sync with app/views/properties/_search.html.haml and _sort.html.haml.
  # owner_id serves owners/show's "View all" link. No searchable associations.
  def self.ransackable_attributes(_auth_object = nil)
    %w[name address capacity created_at owner_id]
  end

  def self.ransackable_associations(_auth_object = nil)
    []
  end

  def available_capacity(start_date = Date.current, end_date = nil)
    return simple_available_capacity(start_date) unless end_date

    check_dates = [start_date] + leases.where(start_date: start_date..end_date).pluck(:start_date)

    # Calculate usages at each critical date
    max_usage = check_dates.uniq.map { |date| quantity_leased_at(date) }.max || 0
    capacity - max_usage
  end

  private

  def owner_is_selectable
    return if selectable_owners.nil?
    return unless new_record? || will_save_change_to_owner_id?
    return if owner_id.blank? || owner.nil?
    return if selectable_owners.exists?(id: owner_id)

    errors.add(:owner, :blank, message: :required)
  end

  def simple_available_capacity(date)
    total_leased = quantity_leased_at(date)
    capacity - total_leased
  end

  def quantity_leased_at(date)
    leases.active_at(date).sum(:quantity)
  end
end
