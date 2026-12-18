# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Leases" do
  before { sign_in_admin }

  describe "GET /leases" do
    it "returns http success" do
      get leases_path
      expect(response).to have_http_status(:success)
    end

    context "when filtering by status" do
      let!(:active_lease) { create(:lease, start_date: 1.month.ago.to_date, duration_months: 12) }
      let!(:upcoming_lease) { create(:lease, start_date: 1.month.from_now.to_date, duration_months: 12) }
      let!(:expired_lease) { create(:lease, start_date: 2.years.ago.to_date, duration_months: 6) }
      let!(:terminated_lease) do
        create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                       terminated_on: 3.months.ago.to_date)
      end
      let!(:archived_lease) do
        create(:lease, start_date: 8.months.ago.to_date, duration_months: 12,
                       terminated_on: 5.months.ago.to_date, archived_at: 4.months.ago)
      end

      it "returns only active leases when filtered by active", :aggregate_failures do
        get leases_path, params: { q: { by_status: "active" } }
        expect(response.body).to include(lease_path(active_lease))
        expect(response.body).not_to include(lease_path(upcoming_lease))
        expect(response.body).not_to include(lease_path(expired_lease))
        expect(response.body).not_to include(lease_path(terminated_lease))
      end

      it "returns only upcoming leases when filtered by upcoming", :aggregate_failures do
        get leases_path, params: { q: { by_status: "upcoming" } }
        expect(response.body).to include(lease_path(upcoming_lease))
        expect(response.body).not_to include(lease_path(active_lease))
        expect(response.body).not_to include(lease_path(expired_lease))
        expect(response.body).not_to include(lease_path(terminated_lease))
      end

      it "returns only expired leases when filtered by expired", :aggregate_failures do
        get leases_path, params: { q: { by_status: "expired" } }
        expect(response.body).to include(lease_path(expired_lease))
        expect(response.body).not_to include(lease_path(active_lease))
        expect(response.body).not_to include(lease_path(upcoming_lease))
        expect(response.body).not_to include(lease_path(terminated_lease))
      end

      it "returns only terminated leases when filtered by terminated", :aggregate_failures do
        get leases_path, params: { q: { by_status: "terminated" } }
        expect(response.body).to include(lease_path(terminated_lease))
        expect(response.body).not_to include(lease_path(active_lease), lease_path(upcoming_lease),
                                             lease_path(expired_lease), lease_path(archived_lease))
      end

      it "returns only archived leases when filtered by archived", :aggregate_failures do
        get leases_path, params: { q: { by_status: "archived" } }
        expect(response.body).to include(lease_path(archived_lease))
        expect(response.body).not_to include(lease_path(active_lease))
        expect(response.body).not_to include(lease_path(upcoming_lease))
        expect(response.body).not_to include(lease_path(terminated_lease))
      end
    end

    context "when no status filter is set" do
      let!(:active_lease) { create(:lease, start_date: 1.month.ago.to_date, duration_months: 12) }
      let!(:archived_lease) do
        create(:lease, start_date: 8.months.ago.to_date, duration_months: 12,
                       terminated_on: 5.months.ago.to_date, archived_at: 4.months.ago)
      end

      it "excludes archived leases by default", :aggregate_failures do
        get leases_path
        expect(response.body).to include(lease_path(active_lease))
        expect(response.body).not_to include(lease_path(archived_lease))
      end
    end
  end

  describe "GET /leases/new" do
    it "returns http success" do
      get new_lease_path
      expect(response).to have_http_status(:success)
    end

    context "when renewing" do
      let(:old_lease) { create(:lease) }

      it "returns success for renewal" do
        get new_lease_path(renewed_from_id: old_lease.id)
        expect(response).to have_http_status(:success)
      end

      it "pre-fills lease form with renewal defaults" do
        get new_lease_path(renewed_from_id: old_lease.id)
        expect(response.body).to include("Renewing lease ##{old_lease.id}")
      end
    end

    context "with property_id pre-populated" do
      let(:property) { create(:property) }

      it "returns success with readonly property field", :aggregate_failures do
        get new_lease_path(lease: { property_id: property.id })
        expect(response).to have_http_status(:success)
        expect(response.body).to include(CGI.escapeHTML(property.name))
      end
    end
  end

  describe "POST /leases" do
    let(:property) { create(:property) }
    let(:tenant) { create(:tenant) }
    let(:limit_message) { "must be less than or equal to 99,999,999.99" }
    let(:valid_attributes) do
      {
        property_id: property.id,
        tenant_id: tenant.id,
        start_date: "2025-01-01",
        duration_months: 12,
        rent_amount: 1000.0,
        security_deposit_value: 2,
        enhancement_period_months: 12,
        enhancement_amount: "5.0",
        enhancement_type: "percentage"
      }
    end

    context "with valid parameters" do
      it "creates a new Lease" do
        expect do
          post leases_path, params: { lease: valid_attributes }
        end.to change(Lease, :count).by(1)
      end

      it "attaches documents" do
        file = fixture_file_upload("spec/fixtures/files/document.pdf", "application/pdf")
        post leases_path, params: { lease: valid_attributes.merge(documents: [file]) }
        expect(Lease.last.documents).to be_attached
      end

      it "redirects to the created lease" do
        post leases_path, params: { lease: valid_attributes }
        expect(response).to redirect_to(lease_path(Lease.last))
      end
    end

    context "with invalid parameters" do
      it "does not create a new Lease" do
        expect do
          post leases_path, params: { lease: { rent_amount: "" } }
        end.not_to change(Lease, :count)
      end

      it "refuses a rent above the limit", :aggregate_failures do
        expect do
          post leases_path, params: { lease: valid_attributes.merge(rent_amount: "100000000") }
        end.not_to change(Lease, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(limit_message)
      end

      it "answers 422 with the rent error as JSON", :aggregate_failures do
        params = { lease: valid_attributes.merge(rent_amount: "100000000") }

        expect { post leases_path(format: :json), params: params }.not_to change(Lease, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]["rent_amount"]).to include(limit_message)
      end

      it "refuses a security deposit above the limit", :aggregate_failures do
        params = { lease: valid_attributes.merge(security_deposit_type: "fixed", security_deposit_value: "100000000") }

        expect { post leases_path, params: params }.not_to(change { [Lease.count, Invoice.count] })
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("gives a security deposit above 99,999,999.99")
      end

      it "answers 422 with the deposit error as JSON", :aggregate_failures do
        params = { lease: valid_attributes.merge(security_deposit_type: "fixed", security_deposit_value: "100000000") }

        expect { post leases_path(format: :json), params: params }.not_to change(Lease, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]["security_deposit_value"].first)
          .to include("gives a security deposit above 99,999,999.99")
      end
    end
  end

  describe "PATCH /leases/:id" do
    let(:lease) { create(:lease) }

    context "when terminating" do
      let(:termination_date) { lease.start_date + 1.month }

      it "updates the terminated_on date" do
        patch lease_path(lease), params: { lease: { terminated_on: termination_date } }
        expect(lease.reload.terminated_on).to eq(termination_date)
      end

      it "redirects to the lease" do
        patch lease_path(lease), params: { lease: { terminated_on: termination_date } }
        expect(response).to redirect_to(lease_path(lease))
      end
    end

    context "when updating quantity" do
      it "updates the quantity" do
        patch lease_path(lease), params: { lease: { quantity: 2 } }
        expect(lease.reload.quantity).to eq(2)
      end
    end

    context "when updating payment_due_in" do
      it "saves the new payment_due_in duration" do
        patch lease_path(lease), params: { lease: { payment_due_in: "P1M9D" } }
        expect(lease.reload.payment_due_in).to eq(1.month + 9.days)
      end

      it "accepts payment_due_in of 0" do
        patch lease_path(lease), params: { lease: { payment_due_in: "P0D" } }
        expect(lease.reload.payment_due_in).to eq(0.days)
      end
    end

    context "when archiving a terminated lease" do
      let(:terminated_lease) do
        create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                       terminated_on: 3.months.ago.to_date)
      end
      let(:archive_date) { 2.months.ago.to_date }

      it "sets archived_at on the lease" do
        patch lease_path(terminated_lease), params: { lease: { archived_at: archive_date } }
        expect(terminated_lease.reload.archived_at.to_date).to eq(archive_date)
      end

      it "redirects to the lease" do
        patch lease_path(terminated_lease), params: { lease: { archived_at: archive_date } }
        expect(response).to redirect_to(lease_path(terminated_lease))
      end
    end

    context "when unarchiving a lease" do
      let(:archived_lease) do
        create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                       terminated_on: 3.months.ago.to_date, archived_at: 2.months.ago)
      end

      it "clears archived_at" do
        patch lease_path(archived_lease), params: { lease: { archived_at: "" } }
        expect(archived_lease.reload.archived_at).to be_nil
      end
    end
  end

  context "when signed in as an owner" do
    let(:owner) { create(:owner) }
    let!(:owned_property) { create(:property, owner: owner) }

    let(:normal_user) { create(:user) }

    before do
      sign_in_as(normal_user)
      create(:user_association, user: normal_user, associable: owner)
    end

    describe "GET /leases/new" do
      it "returns http success" do
        get new_lease_path
        expect(response).to have_http_status(:success)
      end
    end

    describe "POST /leases" do
      # A tenant the owner can see: it is already on a lease of one of their
      # properties, on a second property so the owned property keeps its
      # capacity for the lease being created.
      let(:tenant) { create(:lease, property: create(:property, owner: owner)).tenant }
      let(:valid_lease_params) do
        {
          property_id: owned_property.id,
          tenant_id: tenant.id,
          start_date: "2025-01-01",
          duration_months: 12,
          rent_amount: 1000,
          security_deposit_value: 2,
          enhancement_period_months: 12,
          enhancement_amount: "5.0",
          enhancement_type: "percentage"
        }
      end

      it "creates a lease on an owned property" do
        params = { lease: valid_lease_params }

        expect do
          post leases_path, params: params
        end.to change(Lease, :count).by(1)
      end

      it "is forbidden for a property not owned by the user" do
        other_property = create(:property)
        post leases_path, params: { lease: { property_id: other_property.id } }
        expect(response).to have_http_status(:forbidden).or redirect_to(root_path)
      end
    end

    describe "moving a lease to another property" do
      def own_lease
        @own_lease ||= create(:lease, property: owned_property)
      end

      def second_owned_property
        @second_owned_property ||= create(:property, owner: owner)
      end

      def foreign_property
        @foreign_property ||= create(:property, name: "Zebra Secret Tower", address: "99 Hidden Lane")
      end

      # A lease of another owner: the user cannot see it.
      def foreign_lease
        @foreign_lease ||= create(:lease)
      end

      # An id that no lease has. The leases that exist are asked for first, so
      # the id is above every id in the database.
      def missing_lease_id
        foreign_lease
        own_lease
        Lease.maximum(:id).to_i + 1000
      end

      # An id that no property has.
      def missing_property_id
        Property.maximum(:id).to_i + 1
      end

      # The JSON body of a lease that renews the given lease, with the given
      # other attributes.
      def renewal_body(renewed_from_id, **attributes)
        patch_lease_over_json(own_lease, attributes.merge(renewed_from_id: renewed_from_id))
      end

      # A property of another owner that the user can only see through a
      # tenant of their own.
      def landlord_property
        @landlord_property ||= begin
          lease = create(:lease)
          create(:user_association, user: normal_user, associable: lease.tenant)
          lease.property.update!(name: "Ostrich Hidden Villa")
          lease.property
        end
      end

      def owner_token_headers
        token = create(:api_token, user: normal_user)
        { "Authorization" => "Bearer #{token.plaintext_token}" }
      end

      # The refusal page must not tell the user whether the refused property
      # exists, so it must not show its name or its free capacity.
      def expect_refused_property_page(refused_property)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Property must exist")
        expect(response.body).to include("Available: N/A")
        expect_refused_capacity_not_shown(refused_property)
        expect_refused_property_not_shown(refused_property)
      end

      def expect_refused_capacity_not_shown(refused_property)
        expect(response.body).not_to include("Available: #{refused_property.available_capacity}")
      end

      def expect_refused_property_not_shown(refused_property)
        expect(response.body).not_to include(refused_property.name)
        expect(response.body).not_to include(refused_property.address)
      end

      # The property schedule is filled in with the name and the address of
      # the property. A refused property must not be named there either.
      def expect_empty_property_schedule
        expect(response.body).to match(%r{name="lease\[property_schedule\]"[^>]*>\s*</textarea>})
      end

      # Over JSON a refused property and a property that does not exist give
      # the same 422 and the same body.
      def expect_must_exist_json_error
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to eq("errors" => { "property" => ["must exist"] })
      end

      it "refuses a property of an owner the user does not manage", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { property_id: foreign_property.id } }

        expect_refused_property_page(foreign_property)
        expect(own_lease.reload.property_id).to eq(owned_property.id)
      end

      it "refuses a property the user only sees through a tenant", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { property_id: landlord_property.id } }

        expect_refused_property_page(landlord_property)
        expect(own_lease.reload.property_id).to eq(owned_property.id)
      end

      it "gives an unknown property the same page as a refused one", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { property_id: Property.maximum(:id).to_i + 1 } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Property must exist")
        expect(response.body).to include("Available: N/A")
      end

      it "gives a refused property no property schedule", :aggregate_failures do
        patch lease_path(own_lease),
              params: { lease: { property_id: foreign_property.id, property_schedule: "" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect_refused_property_not_shown(foreign_property)
        expect_empty_property_schedule
      end

      it "gives an unknown property the same empty property schedule", :aggregate_failures do
        patch lease_path(own_lease),
              params: { lease: { property_id: Property.maximum(:id).to_i + 1, property_schedule: "" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect_empty_property_schedule
      end

      def patch_lease_over_json(lease, attributes)
        patch lease_path(lease, format: :json), params: { lease: attributes }, headers: owner_token_headers
        expect(response).to have_http_status(:unprocessable_content)

        response.body
      end

      it "gives a refused property the same error when the lease is renewed", :aggregate_failures do
        renewal = Lease.build_renewal(own_lease)
        renewal.property = second_owned_property
        renewal.save!
        patch_lease_over_json(own_lease, property_id: foreign_property.id)

        expect_must_exist_json_error
      end

      it "gives a refused property the same error when the lease is a renewal", :aggregate_failures do
        renewal = Lease.build_renewal(own_lease)
        renewal.property = second_owned_property
        renewal.save!
        patch_lease_over_json(renewal, property_id: foreign_property.id)

        expect_must_exist_json_error
      end

      it "refuses a property of an owner the user does not manage over JSON", :aggregate_failures do
        patch lease_path(own_lease, format: :json),
              params: { lease: { property_id: foreign_property.id } },
              headers: owner_token_headers

        expect_must_exist_json_error
        expect(own_lease.reload.property_id).to eq(owned_property.id)
      end

      it "gives the same JSON error for an unknown property as for an unavailable one", :aggregate_failures do
        patch lease_path(own_lease, format: :json),
              params: { lease: { property_id: Property.maximum(:id).to_i + 1 } },
              headers: owner_token_headers

        expect_must_exist_json_error
        expect(own_lease.reload.property_id).to eq(owned_property.id)
      end

      # The JSON body of a refused property and of a property that does not
      # exist must be the same, also when the request carries a renewal link
      # that cannot be renewed. The bodies are compared as strings, so the
      # order of the keys counts as well.
      def json_body_for(property_id, renewed_from_id)
        patch_lease_over_json(own_lease, property_id: property_id, renewed_from_id: renewed_from_id)
      end

      def json_body_with_quantity(property_id, quantity)
        patch_lease_over_json(own_lease, property_id: property_id, quantity: quantity)
      end

      it "gives a refused property the same JSON body as an unknown one when the renewal link does not exist",
         :aggregate_failures do
        refused_body = json_body_for(foreign_property.id, 987_654_321)
        unknown_body = json_body_for(Property.maximum(:id).to_i + 1, 987_654_321)

        expect(refused_body).to eq(unknown_body)
      end

      it "gives a refused property the same JSON body as an unknown one when the renewal chain loops",
         :aggregate_failures do
        refused_body = json_body_for(foreign_property.id, own_lease.id)
        unknown_body = json_body_for(Property.maximum(:id).to_i + 1, own_lease.id)

        expect(refused_body).to eq(unknown_body)
      end

      it "gives a refused property the same JSON body as an unknown one when the quantity is invalid",
         :aggregate_failures do
        refused_body = json_body_with_quantity(foreign_property.id, 0)
        unknown_body = json_body_with_quantity(Property.maximum(:id).to_i + 1, 0)

        expect(refused_body).to eq(unknown_body)
      end

      # A lease the user may not see must be refused like a lease that does
      # not exist. The bodies are compared as strings, so the order of the
      # keys and of the messages counts as well.
      it "gives a lease the user may not see the same JSON body as a missing one when the property does not exist",
         :aggregate_failures do
        hidden_body = renewal_body(foreign_lease.id, property_id: missing_property_id)
        missing_body = renewal_body(missing_lease_id, property_id: missing_property_id)

        expect(hidden_body).to eq(missing_body)
        expect(hidden_body).to include("is not a lease that can be renewed")
      end

      it "gives a lease the user may not see the same JSON body as a missing one when the property is refused",
         :aggregate_failures do
        hidden_body = renewal_body(foreign_lease.id, property_id: foreign_property.id)
        missing_body = renewal_body(missing_lease_id, property_id: foreign_property.id)

        expect(hidden_body).to eq(missing_body)
        expect(hidden_body).to include("is not a lease that can be renewed")
      end

      it "gives a lease the user may not see the same JSON body as a missing one when the lease inherits",
         :aggregate_failures do
        hidden_body = renewal_body(foreign_lease.id, enhancement_type: "inherit")
        missing_body = renewal_body(missing_lease_id, enhancement_type: "inherit")

        expect(hidden_body).to eq(missing_body)
        expect(hidden_body).to include("is not a lease that can be renewed")
      end

      it "still lets a user renew a lease of an owner they manage", :aggregate_failures do
        source = create(:lease, property: second_owned_property, start_date: "2024-01-01")

        patch lease_path(own_lease), params: { lease: { renewed_from_id: source.id } }

        expect(response).to redirect_to(lease_path(own_lease))
        expect(own_lease.reload.renewed_from_id).to eq(source.id)
      end

      it "accepts another property of an owner the user manages", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { property_id: second_owned_property.id } }

        expect(response).to redirect_to(lease_path(own_lease))
        expect(own_lease.reload.property_id).to eq(second_owned_property.id)
      end
    end

    describe "choosing a tenant" do
      # Methods, not lets, to stay under RSpec/MultipleMemoizedHelpers.
      def visible_tenant
        @visible_tenant ||= create(:lease, property: create(:property, owner: owner)).tenant
      end

      # A tenant of another owner: the owner cannot see it.
      def foreign_tenant
        @foreign_tenant ||= create(:lease).tenant
      end

      def own_lease
        @own_lease ||= create(:lease, property: owned_property)
      end

      def token_headers
        { "Authorization" => "Bearer #{create(:api_token, user: normal_user).plaintext_token}" }
      end

      # Updates the lease over the API with the given tenant and an unknown
      # property, and returns the raw response body.
      def update_error_body(tenant_id)
        patch lease_path(own_lease, format: :json),
              params: { lease: { tenant_id: tenant_id, property_id: Property.maximum(:id).to_i + 1 } },
              headers: token_headers
        expect(response).to have_http_status(:unprocessable_content)
        response.body
      end

      def lease_params_for(tenant_id)
        {
          property_id: owned_property.id, tenant_id: tenant_id, start_date: "2025-01-01",
          duration_months: 12, rent_amount: 1000, security_deposit_value: 2,
          enhancement_period_months: 12, enhancement_amount: "5.0", enhancement_type: "percentage"
        }
      end

      it "refuses to create a lease with a tenant the user cannot see", :aggregate_failures do
        params = { lease: lease_params_for(foreign_tenant.id) }
        expect { post leases_path, params: params }.not_to change(Lease, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Tenant must exist")
      end

      it "keeps the tenant the user cannot see out of reach", :aggregate_failures do
        post leases_path, params: { lease: lease_params_for(foreign_tenant.id) }

        get tenant_path(foreign_tenant)
        expect(response).to redirect_to(root_path)
      end

      it "refuses to create a lease with a tenant the user cannot see over the API", :aggregate_failures do
        params = { lease: lease_params_for(foreign_tenant.id) }
        expect { post leases_path(format: :json), params: params, headers: token_headers }
          .not_to change(Lease, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to eq("errors" => { "tenant" => ["must exist"] })
      end

      it "gives the same answer for a tenant that does not exist", :aggregate_failures do
        missing_tenant_id = Tenant.maximum(:id).to_i + 1

        post leases_path(format: :json), params: { lease: lease_params_for(missing_tenant_id) },
                                         headers: token_headers

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to eq("errors" => { "tenant" => ["must exist"] })
      end

      it "gives the same answer for a hidden tenant and a tenant that does not exist, whatever else is wrong",
         :aggregate_failures do
        hidden_body = update_error_body(foreign_tenant.id)
        missing_body = update_error_body(Tenant.maximum(:id).to_i + 1)

        expect(missing_body).to eq(hidden_body)
        expect(hidden_body).to eq('{"errors":{"property":["must exist"],"tenant":["must exist"]}}')
      end

      it "creates a lease with a tenant the user can see" do
        params = { lease: lease_params_for(visible_tenant.id) }
        expect { post leases_path, params: params }.to change(Lease, :count).by(1)
      end

      it "refuses to move a lease to a tenant the user cannot see", :aggregate_failures do
        lease = own_lease

        patch lease_path(lease), params: { lease: { tenant_id: foreign_tenant.id } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(lease.reload.tenant_id).not_to eq(foreign_tenant.id)
      end

      it "refuses to move a lease to a tenant the user cannot see over the API", :aggregate_failures do
        lease = own_lease
        patch lease_path(lease, format: :json), params: { lease: { tenant_id: foreign_tenant.id } },
                                                headers: token_headers

        expect(response).to have_http_status(:unprocessable_content)
        expect(lease.reload.tenant_id).not_to eq(foreign_tenant.id)
      end

      it "moves a lease to a tenant the user can see" do
        lease = own_lease

        patch lease_path(lease), params: { lease: { tenant_id: visible_tenant.id } }

        expect(lease.reload.tenant_id).to eq(visible_tenant.id)
      end

      it "still updates the other fields of a lease", :aggregate_failures do
        lease = own_lease
        patch lease_path(lease), params: { lease: { rent_amount: 2000 } }

        expect(response).to redirect_to(lease_path(lease))
        expect(lease.reload.rent_amount).to eq(2000)
      end

      it "offers only the tenants the user can see on the new lease form", :aggregate_failures do
        visible = visible_tenant
        hidden = foreign_tenant
        get new_lease_path
        expect(response.body).to include(CGI.escapeHTML(visible.name))
        expect(response.body).not_to include(CGI.escapeHTML(hidden.name))
      end

      it "offers only the tenants the user can see on the edit lease form", :aggregate_failures do
        lease = own_lease
        hidden = foreign_tenant
        get edit_lease_path(lease)
        expect(response.body).to include(CGI.escapeHTML(lease.tenant.name))
        expect(response.body).not_to include(CGI.escapeHTML(hidden.name))
      end
    end

    describe "renewal links" do
      let!(:own_lease) { create(:lease, property: owned_property) }
      let!(:other_lease) { create(:lease, start_date: "2024-01-01") }

      def lease_params
        { property_id: owned_property.id, tenant_id: own_lease.tenant_id, start_date: "2026-01-01",
          duration_months: 12, rent_amount: 1000, security_deposit_value: 2, enhancement_period_months: 12,
          enhancement_amount: "5.0", enhancement_type: "percentage" }
      end

      it "rejects creating a lease that renews another owner's lease", :aggregate_failures do
        post leases_path, params: { lease: lease_params.merge(renewed_from_id: other_lease.id) }

        # Only the two leases set up above exist, so a third one would be the
        # renewal that was supposed to be refused.
        expect(Lease.count).to eq(2)
        expect(response).to have_http_status(:unprocessable_content)
        expect(other_lease.reload.terminated_on).to be_nil
      end

      it "leaves the other owner's invoice templates and reminder steps alone", :aggregate_failures do
        post leases_path, params: { lease: lease_params.merge(renewed_from_id: other_lease.id) }

        expect(other_lease.invoice_templates.count).to eq(1)
        expect(ReminderStep.where(lease_id: other_lease.id).count).to eq(3)
      end

      it "rejects updating a lease to renew another owner's lease", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { renewed_from_id: other_lease.id } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(own_lease.reload.renewed_from_id).to be_nil
      end

      it "rejects updating a lease to point at itself", :aggregate_failures do
        patch lease_path(own_lease), params: { lease: { renewed_from_id: own_lease.id, enhancement_type: "inherit" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(own_lease.reload.renewed_from_id).to be_nil
      end

      it "rejects moving a renewed lease to another owner's property", :aggregate_failures do
        renewal = Lease.build_renewal(own_lease).tap(&:save!)
        # A factory property belongs to another owner.
        patch lease_path(own_lease), params: { lease: { property_id: create(:property).id } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(own_lease.reload.property_id).to eq(owned_property.id)
        expect(renewal.reload.renewed_from).to eq(own_lease)
      end
    end

    describe "GET /leases/new with a renewal source" do
      it "does not find a lease the user cannot see", :aggregate_failures do
        other_lease = create(:lease, start_date: "2024-01-01")

        get new_lease_path(renewed_from_id: other_lease.id)

        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(other_lease.rent_amount.to_s)
      end

      it "pre-fills the form for a lease the user can see", :aggregate_failures do
        own_lease = create(:lease, property: owned_property)

        get new_lease_path(renewed_from_id: own_lease.id)

        expect(response).to have_http_status(:success)
        expect(response.body).to include("Renewing lease ##{own_lease.id}")
      end
    end
  end

  describe "renewal flow" do
    let!(:old_lease) do
      create(:lease, start_date: 1.year.ago.to_date, duration_months: 12, rent_amount: 1000,
                     enhancement_period_months: 12, enhancement_amount: 5, enhancement_type: :percentage)
    end
    let(:renewal_attributes) do
      { property_id: old_lease.property.id, tenant_id: old_lease.tenant.id, start_date: old_lease.end_date + 1.day,
        duration_months: 12, rent_amount: 1050.0, security_deposit_value: 2, enhancement_period_months: 12,
        enhancement_amount: 5, enhancement_type: "percentage", renewed_from_id: old_lease.id }
    end

    it "creates a new lease" do
      expect { post leases_path, params: { lease: renewal_attributes } }.to change(Lease, :count).by(1)
    end

    it "links the new lease to the old one" do
      post leases_path, params: { lease: renewal_attributes }
      expect(Lease.last.renewed_from).to eq(old_lease)
    end

    it "terminates the old lease" do
      post leases_path, params: { lease: renewal_attributes }
      expect(old_lease.reload.terminated_on).to eq(Lease.last.start_date - 1.day)
    end
  end

  describe "JSON via API token" do
    it_behaves_like "serves JSON with a valid API token" do
      let(:json_path) { leases_path(format: :json) }
    end

    it_behaves_like "serves JSON with a valid API token" do
      let(:json_path) { lease_path(create(:lease), format: :json) }
    end
  end
end
