# frozen_string_literal: true

class LeasesController < ApplicationController
  def index
    base_scope = policy_scope(Lease)
    base_scope = base_scope.not_archived unless params.dig(:q, :by_status) == "archived"
    @q = base_scope.ransack(params[:q])
    @leases = @q.result.page(params[:page]).per(20)
    respond_ok @leases
  end

  def show
    @lease = Lease.find(params.expect(:id))
    authorize @lease
    @statement_entries = helpers.statement_entries(@lease.entries.initial.preload(:instrument))
    respond_ok @lease
  end

  def new
    if params[:renewed_from_id]
      old_lease = policy_scope(Lease).find(params.expect(:renewed_from_id))
      @lease = Lease.build_renewal(old_lease)
    else
      @lease = Lease.new(new_lease_prepopulate_params)
    end
    authorize @lease
  end

  def edit
    @lease = Lease.find(params.expect(:id))
    authorize @lease
  end

  def create
    @lease = Lease.new(lease_params)
    authorize @lease
    limit_lease_property_choices(@lease)
    limit_lease_choices(@lease)
    limit_renewal_sources(@lease)

    if @lease.save
      respond_created(@lease) { redirect_to @lease, notice: t(".success") }
    else
      respond_invalid(@lease) { render :new, status: :unprocessable_content }
    end
  end

  def update
    @lease = Lease.find(params.expect(:id))
    authorize @lease
    limit_lease_property_choices(@lease)
    limit_lease_choices(@lease)
    limit_renewal_sources(@lease)
    if @lease.update(lease_params)
      respond_updated(@lease) { redirect_to @lease, notice: t(".success") }
    else
      respond_invalid(@lease) { render :edit, status: :unprocessable_content }
    end
  end

  def destroy
    @lease = Lease.find(params.expect(:id))
    authorize @lease
    @lease.destroy
    respond_destroyed { redirect_to leases_url, notice: t(".success") }
  end

  private

  def new_lease_prepopulate_params
    params.permit(lease: [:property_id])[:lease] || {}
  end

  # The properties the acting user may move a lease to. A property outside
  # this scope is refused, with the same error as a property that does not
  # exist.
  def limit_lease_property_choices(lease)
    lease.selectable_properties = policy_scope(Property, policy_scope_class: PropertyPolicy::ManagedScope)
  end

  # The tenants the acting user may put on a lease. A tenant outside this
  # scope is refused, with the same error as a tenant that does not exist.
  def limit_lease_choices(lease)
    lease.selectable_tenants = policy_scope(Tenant)
  end

  # The leases the acting user may name as the lease theirs renews. A lease
  # outside this scope is refused, with the same error as a lease that does
  # not exist.
  def limit_renewal_sources(lease)
    lease.selectable_renewal_sources = policy_scope(Lease)
  end

  def lease_params
    params.expect(lease: [:property_id, :tenant_id, :start_date, :duration_months, :rent_amount,
                          :security_deposit_value, :security_deposit_type, :enhancement_period_months,
                          :enhancement_amount, :enhancement_type, :tax_name, :tax_rate, :terminated_on,
                          :archived_at, :renewed_from_id, :property_schedule, :quantity, :payment_due_in,
                          :reminders_enabled,
                          { documents: [] }])
  end
end
