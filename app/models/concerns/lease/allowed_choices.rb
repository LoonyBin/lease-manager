# frozen_string_literal: true

class Lease
  # When the controller sets the choices the acting user may make, a new or a
  # changed tenant must be one of them. A tenant the user may not see gets the
  # same error as a tenant that does not exist, so a refusal does not tell the
  # user whether that tenant is there.
  module AllowedChoices
    extend ActiveSupport::Concern

    # The tenants the acting user may choose. nil means "no limit", which
    # keeps factories, seeds, the console and renewals working as before.
    attr_accessor :selectable_tenants

    included do
      validate :tenant_is_selectable
    end

    private

    def tenant_is_selectable
      return if selectable_tenants.nil? || tenant_id.blank?
      return unless new_record? || will_save_change_to_tenant_id?
      # An unknown tenant id already gets "must exist" from the belongs_to
      # validation; adding it again would repeat the message.
      return if tenant.nil?
      return if selectable_tenants.exists?(id: tenant_id)

      errors.add(:tenant, :required)
    end
  end
end
