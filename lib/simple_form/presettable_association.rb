# frozen_string_literal: true

# Adds a `presettable` option to `f.association` that renders a readonly
# display field + hidden ID field when the foreign key is already set, and
# falls back to the normal select dropdown otherwise.
#
# Usage:
#   = f.association :property, presettable: true, collection: ...
#
# When property_id is present this renders the equivalent of:
#   = f.input :property, as: :string, readonly: true, input_html: { value: record.name }
#   = f.input :property_id, as: :hidden
#
# A model may offer a "display_<association>" method. When it does, that
# method gives the record to show, so a model can hide a record it must not
# reveal. Models without such a method are unchanged.
#
module SimpleForm
  module PresettableAssociation
    LABEL_METHODS = %i[to_label name title to_s].freeze

    def association(association_name, options = {}, &)
      presettable = options.delete(:presettable)
      fk = :"#{association_name}_id"

      if presettable && object.respond_to?(:"#{fk}?") && object.public_send(:"#{fk}?")
        build_locked_association(association_name, fk, options)
      else
        super
      end
    end

    private

    def build_locked_association(association_name, foreign_key, options)
      record = display_record(association_name)
      display = resolve_display_value(record)

      readonly_opts = { as: :string, readonly: true, input_html: { value: display } }
      readonly_opts[:col] = options[:col] if options[:col]
      input(association_name, readonly_opts) + input(foreign_key, as: :hidden)
    end

    # The record to show for the association. A model may offer a
    # "display_<association>" method to hide a record it must not reveal,
    # for example a property the user is not allowed to move a lease to.
    def display_record(association_name)
      accessor = :"display_#{association_name}"
      return object.public_send(accessor) if object.respond_to?(accessor)

      object.public_send(association_name)
    end

    def resolve_display_value(record)
      LABEL_METHODS.each do |method|
        return record.public_send(method) if record.respond_to?(method)
      end
    end
  end
end
