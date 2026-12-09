# frozen_string_literal: true

class Lease
  # When the controller sets the properties the acting user may choose, a new
  # or a changed property must be one of them. A property the user may not
  # move a lease to gets the same error as a property that does not exist, so
  # a refusal does not tell the user whether that property is there.
  module AllowedProperties
    extend ActiveSupport::Concern

    # The properties the acting user may choose. nil means "no limit", which
    # keeps factories, seeds, the console and renewals working as before.
    attr_accessor :selectable_properties

    # The property the form may show. A property the acting user may not
    # move a lease to is not shown, so a refusal does not reveal that the
    # property exists or what its free capacity is.
    def display_property
      return property if property_selectable?

      nil
    end

    # Whether the property of this lease is one the acting user may choose.
    # Without a set of choices nothing is limited.
    def property_selectable?
      return true if selectable_properties.nil? || property.nil?

      selectable_properties.exists?(id: property_id)
    end

    included do
      validate :property_is_selectable
    end

    private

    def property_is_selectable
      return if selectable_properties.nil? || property_id.blank?
      return unless new_record? || will_save_change_to_property_id?
      # An unknown property id already gets "must exist" from the belongs_to
      # validation; adding it again would repeat the message.
      return if property.nil?
      return if property_selectable?

      errors.add(:property, :required)
    end
  end
end
