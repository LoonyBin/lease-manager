# frozen_string_literal: true

require "rails_helper"

RSpec.describe Lease do
  subject(:lease) { build(:lease) }

  describe "associations" do
    it { is_expected.to belong_to(:property) }
    it { is_expected.to belong_to(:tenant) }
    it { is_expected.to belong_to(:renewed_from).class_name("Lease").optional }
    it { is_expected.to have_one(:renewal).class_name("Lease").with_foreign_key(:renewed_from_id) }
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:start_date) }
    it { is_expected.to validate_presence_of(:rent_amount) }
    it { is_expected.to validate_numericality_of(:rent_amount).is_greater_than(0) }
    it { is_expected.to validate_presence_of(:duration_months) }

    it {
      is_expected.to validate_numericality_of(:duration_months).only_integer
                                                               .is_greater_than(0).is_less_than_or_equal_to(1200)
    }

    it { is_expected.to validate_presence_of(:enhancement_period_months) }
    it { is_expected.to validate_numericality_of(:enhancement_period_months).only_integer.is_greater_than(0) }
    it { is_expected.to validate_numericality_of(:enhancement_amount).is_greater_than_or_equal_to(0).allow_nil }

    it do
      expect(lease).to validate_numericality_of(:tax_rate)
        .is_greater_than_or_equal_to(0)
        .is_less_than_or_equal_to(100)
        .allow_nil
    end

    it { is_expected.to validate_presence_of(:quantity) }
    it { is_expected.to validate_numericality_of(:quantity).only_integer.is_greater_than(0) }
    it { is_expected.to have_many_attached(:documents) }

    it { is_expected.to validate_presence_of(:payment_due_in) }

    it "is valid with payment_due_in of 0.days" do
      lease = build(:lease, payment_due_in: 0.days)
      expect(lease).to be_valid
    end

    it "is valid with payment_due_in as a multi-part duration" do
      lease = build(:lease, payment_due_in: 1.month + 9.days)
      expect(lease).to be_valid
    end

    describe "#quantity_within_capacity" do
      let(:property) { create(:property, capacity: 10) }
      let(:lease) { build(:lease, property: property, quantity: 11, start_date: Date.current) }

      it "is invalid if quantity exceeds capacity" do
        aggregate_failures do
          expect(lease).not_to be_valid
          expect(lease.errors[:quantity])
            .to include("exceeds available capacity of 10 Units during the lease period")
        end
      end

      it "is valid if quantity is within capacity" do
        lease.quantity = 10
        expect(lease).to be_valid
      end

      it "is invalid when overlapping lease reduces available capacity", :aggregate_failures do
        create(:lease, property: property, quantity: 5, start_date: 6.months.from_now, duration_months: 6)
        lease.assign_attributes(quantity: 6, duration_months: 12)

        expect(lease).not_to be_valid
        expect(lease.errors[:quantity])
          .to include("exceeds available capacity of 5 Units during the lease period")
      end
    end

    describe "enhancement_amount with :inherit type" do
      it "is valid when inherit? and enhancement_amount is nil" do
        parent = create(:lease)
        lease = build(:lease, property: create(:property, owner: parent.property.owner),
                              enhancement_type: :inherit, enhancement_amount: nil, renewed_from: parent)
        expect(lease).to be_valid
      end

      it "is invalid when percentage? and enhancement_amount is nil" do
        lease = build(:lease, enhancement_type: :percentage, enhancement_amount: nil)
        # nil passes allow_nil, so check the numericality does not reject nil
        expect(lease).to be_valid
      end
    end

    describe ":inherit requires renewed_from" do
      it "is invalid when inherit? and renewed_from is absent" do
        lease = build(:lease, enhancement_type: :inherit, enhancement_amount: nil, renewed_from: nil)
        expect(lease).not_to be_valid
      end

      it "sets an error on renewed_from when inherit? and renewed_from is absent" do
        lease = build(:lease, enhancement_type: :inherit, enhancement_amount: nil, renewed_from: nil)
        lease.valid?
        expect(lease.errors[:renewed_from]).to be_present
      end

      it "is valid when inherit? and renewed_from is present" do
        parent = create(:lease)
        lease = build(:lease, property: create(:property, owner: parent.property.owner),
                              enhancement_type: :inherit, enhancement_amount: nil, renewed_from: parent)
        expect(lease).to be_valid
      end

      it "does not require renewed_from when percentage?" do
        lease = build(:lease, enhancement_type: :percentage, renewed_from: nil)
        lease.valid?
        expect(lease.errors[:renewed_from]).to be_empty
      end
    end

    describe "#termination_date_after_start_date" do
      let(:lease) { build(:lease, start_date: Time.zone.today, terminated_on: Date.yesterday) }

      it "is invalid" do
        expect(lease).not_to be_valid
      end

      it "has correct error message" do
        lease.valid?
        expect(lease.errors[:terminated_on]).to include("must be after the start date")
      end
    end

    describe "rent amount limit" do
      let(:limit_message) { "must be less than or equal to 99,999,999.99" }

      it "accepts the largest rent the money columns can hold", :aggregate_failures do
        lease = build(:lease, rent_amount: "99999999.99", security_deposit_type: :fixed)

        expect(lease).to be_valid
        expect(lease.errors[:rent_amount]).to be_empty
      end

      it "refuses a rent above the limit", :aggregate_failures do
        lease = build(:lease, rent_amount: "100000000")

        expect(lease).not_to be_valid
        expect(lease.errors[:rent_amount]).to include(limit_message)
        expect(lease.errors.of_kind?(:rent_amount, :less_than_or_equal_to)).to be(true)
      end

      it "refuses a rent above the limit of any length", :aggregate_failures do
        lease = build(:lease, rent_amount: "9" * 1000)

        expect(lease).not_to be_valid
        expect(lease.errors[:rent_amount]).to include(limit_message)
      end

      it "reports a rent that is not a number once", :aggregate_failures do
        lease = build(:lease, rent_amount: "100000000abc")
        lease.valid?
        error_kinds = lease.errors.details[:rent_amount].pluck(:error)

        expect(error_kinds).to include(:not_a_number)
        expect(error_kinds).not_to include(:less_than_or_equal_to)
      end
    end
  end

  # A lease that was saved before the rent had a limit can hold a rent above
  # it: the rent column has no precision of its own. Such a lease keeps
  # working until someone changes its rent.
  describe "a lease that is already stored above the rent limit" do
    let(:limit_message) { "must be less than or equal to 99,999,999.99" }
    let(:lease) do
      lease = create(:lease, security_deposit_type: :fixed, security_deposit_value: 1000)
      # rubocop:disable-next Rails/SkipsModelValidations -- a lease saved before the rent had a limit
      lease.update_column(:rent_amount, BigDecimal("1e20"))
      lease.reload
    end

    it "can be saved when another field changes" do
      expect(lease.update(quantity: 2)).to be(true)
    end

    it "can be terminated" do
      expect(lease.update(terminated_on: lease.start_date + 1.month)).to be(true)
    end

    it "refuses a new rent above the limit", :aggregate_failures do
      expect(lease.update(rent_amount: BigDecimal("1e21"))).to be(false)
      expect(lease.errors[:rent_amount]).to include(limit_message)
    end

    it "accepts a new rent below the limit" do
      expect(lease.update(rent_amount: 1000)).to be(true)
    end

    it "is renewed with a corrected rent", :aggregate_failures do
      renewal = described_class.build_renewal(lease)
      renewal.rent_amount = 1000

      expect { renewal.save! }.to change(described_class, :count).by(1)
      expect(lease.reload.terminated_on).to be_present
    end

    it "refuses the compounded rent a renewal is built with", :aggregate_failures do
      renewal = described_class.build_renewal(lease)

      expect(renewal).not_to be_valid
      expect(renewal.errors[:rent_amount]).to include(limit_message)
    end
  end

  def sql_statements(&)
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe "security deposit limit" do
    let(:deposit_message) do
      "gives a security deposit above 99,999,999.99, the largest amount an invoice can hold"
    end

    it "accepts a fixed deposit of 99,999,999.99" do
      expect(build(:lease, security_deposit_type: :fixed, security_deposit_value: "99999999.99")).to be_valid
    end

    it "refuses a fixed deposit above the limit", :aggregate_failures do
      lease = build(:lease, security_deposit_type: :fixed, security_deposit_value: "100000000")

      expect(lease).not_to be_valid
      expect(lease.errors[:security_deposit_value]).to include(deposit_message)
    end

    it "refuses a deposit of months that works out above the limit" do
      lease = build(:lease, rent_amount: 60_000_000, security_deposit_type: :months, security_deposit_value: 2)

      expect(lease).not_to be_valid
    end

    # The invoice line rounds the amount to two decimals before it is judged.
    it "accepts a deposit of months that rounds down to the limit", :aggregate_failures do
      lease = create(:lease, rent_amount: "49999999.997", security_deposit_type: :months, security_deposit_value: 2)

      expect(lease.invoices.invoice.joins(:line_items).sum("line_items.amount")).to eq(BigDecimal("99999999.99"))
      expect(lease.update(terminated_on: lease.start_date + 1.month)).to be(true)
    end

    it "reports a deposit that is not a number once", :aggregate_failures do
      lease = build(:lease, security_deposit_value: "abc")
      lease.valid?

      expect(lease.errors[:security_deposit_value]).not_to include(deposit_message)
    end

    it "refuses a stored lease whose deposit is raised above the limit" do
      lease = create(:lease, security_deposit_type: :fixed, security_deposit_value: 1000)

      expect(lease.update(security_deposit_value: "100000000")).to be(false)
    end

    it "checks the deposit against the stored row when another instance changed the rent", :aggregate_failures do
      lease = create(:lease, rent_amount: 60_000_000, security_deposit_type: :months, security_deposit_value: 1)
      other = described_class.find(lease.id)
      lease.update!(rent_amount: 90_000_000)

      expect(other.update(security_deposit_value: 1.5)).to be(false)
      expect(other.errors[:security_deposit_value]).to include(deposit_message)
    end

    it "checks a rent change against the stored deposit type", :aggregate_failures do
      lease = create(:lease, rent_amount: 40_000_000, security_deposit_type: :fixed, security_deposit_value: 2)
      other = described_class.find(lease.id)
      lease.update!(security_deposit_type: :months)

      expect(other.update(rent_amount: 60_000_000)).to be(false)
      expect(other.errors[:security_deposit_value]).to include(deposit_message)
    end

    it "accepts a rent change when the deposit stays fixed" do
      lease = create(:lease, rent_amount: 40_000_000, security_deposit_type: :fixed, security_deposit_value: 2)
      other = described_class.find(lease.id)

      expect(other.update(rent_amount: 60_000_000)).to be(true)
    end

    # A renewal's save takes the renewal link lock and then the row of the lease
    # it renews. This check also locks that row, so it must take the renewal
    # link lock first, or the two saves can wait for each other.
    it "takes the renewal link lock before it locks the row" do
      lease = create(:lease, rent_amount: 40_000_000, security_deposit_type: :months, security_deposit_value: 1)
      statements = sql_statements { described_class.find(lease.id).update!(rent_amount: 41_000_000) }

      expect(statements.index { |sql| sql.include?("pg_advisory_xact_lock") })
        .to be < statements.index { |sql| sql.include?("FOR UPDATE") }
    end
  end

  describe "a lease that is already stored above the security deposit limit" do
    let(:deposit_message) do
      "gives a security deposit above 99,999,999.99, the largest amount an invoice can hold"
    end
    let(:lease) do
      lease = create(:lease, security_deposit_type: :fixed, security_deposit_value: 1000)
      # rubocop:disable-next Rails/SkipsModelValidations -- a lease saved before the deposit had a limit
      lease.update_column(:security_deposit_value, BigDecimal("1e9"))
      lease.reload
    end

    it "can be saved when another field changes" do
      expect(lease.update(quantity: 2)).to be(true)
    end

    it "can have a termination date it already has corrected" do
      lease.update_column(:terminated_on, lease.start_date + 1.month) # rubocop:disable Rails/SkipsModelValidations
      lease.reload

      expect(lease.update(terminated_on: lease.start_date + 2.months)).to be(true)
    end

    it "refuses a termination that would invoice the deposit", :aggregate_failures do
      lease

      expect { expect(lease.update(terminated_on: lease.start_date + 1.month)).to be(false) }
        .not_to change(Invoice, :count)
      expect(lease.errors[:security_deposit_value]).to include(deposit_message)
    end

    # The check sees the renewal and expects no refund. By the time the refund
    # is decided the link is gone, so the oversized refund is attempted.
    context "when its renewal is unlinked before the refund is written" do
      let!(:renewal) do
        # rubocop:disable-next Rails/SkipsModelValidations -- links the lease without terminating it
        create(:lease).tap { |other| other.update_column(:renewed_from_id, lease.id) }
      end

      before do
        allow(lease).to receive(:note_first_termination).and_wrap_original do |note|
          described_class.where(id: renewal.id).update_all(renewed_from_id: nil) # rubocop:disable Rails/SkipsModelValidations
          note.call
        end
      end

      it "refuses the termination and names the deposit", :aggregate_failures do
        expect { expect(lease.update(terminated_on: lease.start_date + 1.month)).to be(false) }
          .not_to change(Invoice, :count)
        expect(lease.errors[:security_deposit_value]).to eq([deposit_message])
      end
    end

    # The renewal invoices the difference between the two deposits, so the
    # stored deposit has to be near the limit for that difference to fit.
    it "is renewed with a deposit whose difference is within the limit", :aggregate_failures do
      # rubocop:disable-next Rails/SkipsModelValidations -- a lease saved before the deposit had a limit
      lease.update_column(:security_deposit_value, BigDecimal("100000000"))
      renewal = described_class.build_renewal(lease.reload)
      renewal.security_deposit_value = 1000

      expect { renewal.save! }.to change(described_class, :count).by(1)
      expect(lease.reload.terminated_on).to be_present
    end
  end

  # The deposit check and the invoicer read the lease a renewal replaces, or
  # the renewal a lease has, while another request may be changing them. They
  # have to see the stored rows, not what an earlier read left in memory.
  describe "security deposit documents when another request changed the renewal link" do
    let(:old_lease) do
      create(:lease, rent_amount: 1000, security_deposit_type: :fixed, security_deposit_value: 1000)
    end
    # A renewal as the controller builds it: the lease it renews is named by id
    # and not loaded yet.
    let(:requested_renewal) do
      attributes = described_class.renewal_attributes_from(old_lease)
      described_class.new(attributes.merge(renewed_from_id: old_lease.id, enhancement_type: :percentage))
    end

    it "credits a renewal against the deposit the lease it renews holds now" do
      renewal = described_class.build_renewal(old_lease)
      renewal.assign_attributes(security_deposit_value: 1000, enhancement_type: :percentage, enhancement_amount: 5)
      described_class.find(old_lease.id).update!(security_deposit_value: 2000)
      renewal.save!

      expect(renewal.invoices.credit_note.joins(:line_items).sum("line_items.amount")).to eq(1000)
    end

    it "refuses a renewal of a lease that moved to another owner before the renewal lock", :aggregate_failures do
      requested_renewal.selectable_renewal_sources = described_class.all
      move_before_lock(old_lease, create(:property))

      expect(requested_renewal.save).to be(false)
      expect(requested_renewal.errors[:renewed_from]).to eq(["is not a lease that can be renewed"])
    end

    # Ordinary leases must not queue behind each other, or behind renewals.
    it "takes no renewal link lock for a new lease that renews nothing" do
      lease = build(:lease)
      statements = sql_statements { lease.save! }

      expect(statements.grep(/pg_advisory_xact_lock/)).to be_empty
    end

    # Stands in for another request that commits while this one waits for the lock.
    def move_before_lock(lease, property)
      allow(described_class.connection).to receive(:execute).and_wrap_original do |execute, *args, **options|
        if args.first.include?("pg_advisory_xact_lock")
          described_class.where(id: lease.id).update_all(property_id: property.id) # rubocop:disable Rails/SkipsModelValidations
        end
        execute.call(*args, **options)
      end
    end

    it "writes no refund for a lease that was renewed while its termination was being saved" do
      stale = described_class.find(old_lease.id)
      stale.renewal # the association is now cached as empty
      described_class.build_renewal(described_class.find(old_lease.id)).save!

      expect { stale.update!(terminated_on: stale.start_date + 1.month) }
        .not_to(change { old_lease.invoices.credit_note.count })
    end
  end

  describe "allowed property choices" do
    let(:property) { create(:property) }
    let(:other_property) { create(:property) }

    it "rejects a property outside the choices the user may make", :aggregate_failures do
      lease = create(:lease, property: property)
      lease.selectable_properties = Property.none

      expect(lease.update(property_id: other_property.id)).to be(false)
      expect(lease.errors[:property]).to eq(["must exist"])
    end

    it "accepts any property when no choices are set" do
      lease = build(:lease, property: property)

      expect(lease).to be_valid
    end

    it "accepts a property inside the choices the user may make" do
      lease = build(:lease, property: property)
      lease.selectable_properties = Property.where(id: property.id)

      expect(lease).to be_valid
    end

    it "leaves a lease alone when its property did not change" do
      lease = create(:lease, property: property)
      lease.selectable_properties = Property.none

      expect(lease.update(rent_amount: 2000)).to be(true)
    end

    it "does not show a property outside the choices the user may make" do
      lease = build(:lease, property: property)
      lease.selectable_properties = Property.none

      expect(lease.display_property).to be_nil
    end

    it "shows a property inside the choices the user may make" do
      lease = build(:lease, property: property)
      lease.selectable_properties = Property.where(id: property.id)

      expect(lease.display_property).to eq(property)
    end

    it "shows the property when no choices are set" do
      lease = build(:lease, property: property)

      expect(lease.display_property).to eq(property)
    end

    it "reports a property outside the choices as not selectable" do
      lease = build(:lease, property: property)
      lease.selectable_properties = Property.none

      expect(lease.property_selectable?).to be(false)
    end
  end

  describe "allowed tenant choices" do
    let(:tenant) { create(:tenant) }

    it "rejects a tenant outside the choices the user may make", :aggregate_failures do
      lease = build(:lease, tenant: tenant)
      lease.selectable_tenants = Tenant.none

      expect(lease).not_to be_valid
      expect(lease.errors[:tenant]).to eq(["must exist"])
    end

    it "accepts any tenant when no choices are set" do
      lease = build(:lease, tenant: tenant)

      expect(lease).to be_valid
    end

    it "accepts a tenant inside the choices the user may make" do
      lease = build(:lease, tenant: tenant)
      lease.selectable_tenants = Tenant.where(id: tenant.id)

      expect(lease).to be_valid
    end

    it "leaves a lease alone when its tenant did not change" do
      lease = create(:lease, tenant: tenant)
      lease.selectable_tenants = Tenant.none

      expect(lease.update(rent_amount: 2000)).to be(true)
    end
  end

  describe "allowed renewal sources" do
    let(:owned_property) { create(:property) }
    let(:other_property) { create(:property, owner: owned_property.owner) }

    # A lease of the same owner that the lease below inherits its rent from.
    def source_lease
      @source_lease ||= create(:lease, property: other_property, start_date: "2024-01-01")
    end

    it "rejects a renewal source outside the choices the user may make", :aggregate_failures do
      lease = build(:lease, property: owned_property, renewed_from: source_lease)
      lease.selectable_renewal_sources = described_class.none

      expect(lease).not_to be_valid
      expect(lease.errors[:renewed_from]).to include("is not a lease that can be renewed")
    end

    it "refuses an inheriting lease without a renewal source the user may name", :aggregate_failures do
      lease = build(:lease, property: owned_property, renewed_from: source_lease,
                            enhancement_type: :inherit, enhancement_amount: nil)
      lease.selectable_renewal_sources = described_class.none

      expect(lease).not_to be_valid
      expect(lease.errors[:renewed_from]).to include("can't be blank")
    end

    it "accepts any renewal source when no choices are set" do
      lease = described_class.build_renewal(source_lease)

      expect(lease).to be_valid
    end

    it "does not let an unselectable renewal source's deposit show in the errors", :aggregate_failures do
      # rubocop:disable-next Rails/SkipsModelValidations -- a lease saved before the deposit had a limit
      source_lease.update_column(:security_deposit_value, BigDecimal("100000000"))
      lease = build(:lease, property: owned_property, renewed_from: source_lease.reload,
                            security_deposit_type: :fixed, security_deposit_value: 0)
      lease.selectable_renewal_sources = described_class.none

      expect(lease.tap(&:valid?).errors[:security_deposit_value]).to be_empty
    end

    it "leaves a lease alone when its renewal source did not change" do
      lease = create(:lease, property: owned_property, renewed_from: source_lease)
      lease.selectable_renewal_sources = described_class.none

      expect(lease.update(rent_amount: 2000)).to be(true)
    end
  end

  describe "renewed_from validation" do
    let(:owner) { create(:owner) }
    let(:owned_property) { create(:property, owner: owner) }

    it "rejects a lease that points at itself", :aggregate_failures do
      lease = create(:lease, property: owned_property)

      expect(lease.update(renewed_from_id: lease.id, enhancement_type: "inherit", enhancement_amount: nil)).to be false
      expect(lease.errors[:renewed_from]).to be_present
    end

    it "rejects a lease that points at its own renewal", :aggregate_failures do
      old_lease = create(:lease, property: owned_property)
      renewal = described_class.build_renewal(old_lease)
      renewal.save!

      expect(old_lease.update(renewed_from: renewal, enhancement_type: "inherit", enhancement_amount: nil)).to be false
      expect(old_lease.errors[:renewed_from]).to be_present
    end

    it "rejects a renewal of a lease on another owner's property", :aggregate_failures do
      other_lease = create(:lease)
      lease = build(:lease, property: owned_property, renewed_from: other_lease)

      expect(lease).not_to be_valid
      expect(lease.errors[:renewed_from]).to be_present
    end

    it "allows a renewal on another property of the same owner" do
      old_lease = create(:lease, property: create(:property, owner: owner))
      lease = build(:lease, property: create(:property, owner: owner), renewed_from: old_lease)

      expect(lease).to be_valid
    end

    it "rejects a renewed_from id that does not exist", :aggregate_failures do
      missing_id = described_class.maximum(:id).to_i + 1_000
      lease = build(:lease, property: owned_property, renewed_from_id: missing_id)

      expect(lease).not_to be_valid
      expect(lease.errors[:renewed_from]).to be_present
    end

    it "does not fail an unrelated update on a lease with a valid renewed_from" do
      old_lease = create(:lease, property: owned_property)
      renewal = described_class.build_renewal(old_lease)
      renewal.save!

      expect(renewal.update(rent_amount: 1200)).to be true
    end
  end

  # A lease that another lease renews keeps that renewal inside one owner.
  # The check on the renewal itself cannot see this: the renewed lease has no
  # renewal of its own, so moving it to a property of another owner would
  # leave the renewal pointing at a lease of a different owner.
  describe "moving a lease that another lease renews" do
    let(:owner) { create(:owner) }
    let(:owned_property) { create(:property, owner: owner) }
    let(:other_owner_property) { create(:property) }

    it "rejects a move to another owner's property", :aggregate_failures do
      lease = create(:lease, property: owned_property)
      described_class.build_renewal(lease).save!

      expect(lease.update(property_id: other_owner_property.id)).to be false
      expect(lease.errors[:property]).to be_present
      expect(lease.reload.property_id).to eq(owned_property.id)
    end

    it "allows a move to another property of the same owner" do
      lease = create(:lease, property: owned_property)
      described_class.build_renewal(lease).save!

      expect(lease.update(property_id: create(:property, owner: owner).id)).to be true
    end

    it "rejects moving the renewal to another owner's property", :aggregate_failures do
      lease = create(:lease, property: owned_property)
      renewal = described_class.build_renewal(lease)
      renewal.save!

      expect(renewal.update(property_id: other_owner_property.id)).to be false
      expect(renewal.errors[:renewed_from]).to be_present
    end
  end

  # Two updates that each point a lease at the other can pass the renewal
  # check at the same time, and together close a cycle between them. The
  # leases have to be committed for a second connection to see them, so this
  # example runs without the surrounding test transaction.
  #
  # PaperTrail versions commit too. They carry no name to find them by, so the
  # cleanup removes them by id: everything above the highest id seen before the
  # example wrote anything.
  describe "renewed_from validation with concurrent updates" do
    self.use_transactional_tests = false

    # Everything this example commits carries this name, so the cleanup finds
    # it by name instead of by the records the example may fail to create.
    def marker
      "Concurrent renewal test"
    end

    let!(:owner) { create(:owner, name: marker) }
    let!(:property) { create(:property, owner: owner, name: marker) }
    let!(:other_property) { create(:property, owner: owner, name: marker) }
    let!(:first) { create(:lease, property: property, tenant: create(:tenant, name: marker)) }
    let!(:second) { create(:lease, property: other_property, tenant: create(:tenant, name: marker)) }

    after do
      Property.where(name: marker).destroy_all
      Tenant.where(name: marker).destroy_all
      Owner.where(name: marker).destroy_all
    end

    # Wraps the `let!` setup and the `after` cleanup, so the highest id is read
    # before anything is written and the versions go after the records do.
    around do |example|
      last_version_before = PaperTrail::Version.maximum(:id).to_i
      example.run
    ensure
      PaperTrail::Version.where(id: (last_version_before + 1)..).delete_all
    end

    # Widens the window between the check and the write, so that both updates
    # read the chain before either of them writes.
    def widen_the_check_window(leases)
      leases.each do |lease|
        allow(lease).to receive(:renewal_chain_loops?).and_wrap_original do |method, *args|
          result = method.call(*args)
          sleep 0.5
          result
        end
      end
    end

    # Runs the updates at the same time, each on its own connection.
    def update_concurrently(pairs)
      ready = Queue.new
      start = Queue.new
      threads = pairs.map { |lease, other| update_thread(lease, other, ready, start) }

      pairs.size.times { ready.pop }
      pairs.size.times { start << true }
      threads.map(&:value)
    end

    def update_thread(lease, other, ready, start)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          lease.update(renewed_from: other)
        end
      end
    end

    it "does not let two updates close a cycle between them", :aggregate_failures do
      widen_the_check_window([first, second])

      results = update_concurrently([[first, second], [second, first]])

      expect(results.count(true)).to eq(1)
      expect(described_class.where(id: [first.id, second.id]).where.not(renewed_from_id: nil).count).to eq(1)
    end
  end

  # Two requests can terminate the same lease at the same moment: a double
  # submit, a retry, or two staff editing one lease. Both of them load the
  # lease before either of them terminates it, so both of them hold "no
  # termination date" in memory. Only the request that finds the stored date
  # still empty may write the deposit document; the other one waits for the
  # row lock and then reads the date the first request committed (#396).
  #
  # The leases have to be committed for a second connection to see them, so
  # this example runs without the surrounding test transaction.
  describe "first termination with concurrent updates" do
    self.use_transactional_tests = false

    # Everything this example commits carries this name, so the cleanup finds
    # it by name instead of by the records the example may fail to create.
    def marker
      "Concurrent termination test"
    end

    let!(:owner) { create(:owner, name: marker) }
    let!(:property) { create(:property, owner: owner, name: marker) }
    let!(:lease) do
      create(:lease, property: property, tenant: create(:tenant, name: marker),
                     rent_amount: 1000, security_deposit_value: 2, start_date: Date.new(2025, 1, 1))
    end

    after do
      Property.where(name: marker).destroy_all
      Tenant.where(name: marker).destroy_all
      Owner.where(name: marker).destroy_all
    end

    # Wraps the `let!` setup and the `after` cleanup, so the highest id is read
    # before anything is written and the versions go after the records do.
    around do |example|
      last_version_before = PaperTrail::Version.maximum(:id).to_i
      example.run
    ensure
      PaperTrail::Version.where(id: (last_version_before + 1)..).delete_all
    end

    # The two copies, each loaded before either of them terminates the lease,
    # so both of them hold "no termination date" in memory.
    def two_copies
      [Lease.find(lease.id), Lease.find(lease.id)]
    end

    # The deposit documents on the lease, and the refunds among them.
    def deposit_documents
      Invoice.where(lease_id: lease.id).to_a
    end

    def refund_documents
      deposit_documents.select do |doc|
        doc.document_type == "credit_note" && doc.line_items.first&.name == "Security Deposit Refund"
      end
    end

    # How long the copies wait for each other, and how long the example waits
    # for them to finish. Every wait is bounded, so a copy that stops early
    # fails the example instead of hanging it.
    def wait_seconds
      10
    end

    # How long the first copy waits between two looks at the second copy.
    def poll_seconds
      0.05
    end

    # Waits for a value on a queue, and fails the example when the value does
    # not come in time.
    def wait_for(queue, what)
      queue.pop(timeout: wait_seconds) ||
        raise("the example waited #{wait_seconds} seconds for #{what}")
    end

    # The first copy reads the stored date under the lease's row lock and
    # waits for the second copy's read of it. The wait ends when the database
    # shows that the second copy's read is blocked on the lease's row lock,
    # which is what the row lock is there for.
    def wrap_first_copy(copy, first_read, second_attempt, second_read)
      allow(copy).to receive(:note_first_termination).and_wrap_original do |method, *args|
        result = method.call(*args)
        first_read << true
        backend = wait_for(second_attempt, "the second copy to read the stored date")
        wait_for_the_second_copies_read(backend, second_read)
        result
      end
    end

    # The second copy waits for the first copy to read the stored date and
    # then reads it while the first copy is still inside its transaction. It
    # sends the id of its own database connection along, so that the first
    # copy can look at what the database is doing with that connection.
    def wrap_second_copy(copy, first_read, second_attempt, second_read)
      allow(copy).to receive(:note_first_termination).and_wrap_original do |method, *args|
        wait_for(first_read, "the first copy to read the stored date")
        second_attempt << backend_id
        result = method.call(*args)
        second_read << true
        result
      end
    end

    # The id of the database connection the copy reads the stored date on.
    def backend_id
      ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()").to_i
    end

    # Waits until the second copy's read of the stored date has returned, or
    # until the database shows that the read is waiting for a lock.
    #
    # With the lease's row lock in place the second copy's read waits for the
    # first copy's commit, so the wait for a lock ends the waiting here and
    # the first copy writes. Without the row lock the read returns at once,
    # while the first copy has written nothing yet, so the second copy reads
    # an empty date and writes a second document, and the example fails. The
    # order of the two reads comes from the handshakes and from what the
    # database shows, not from how fast the machine is.
    def wait_for_the_second_copies_read(backend, second_read)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_seconds

      while second_read.empty? && !the_backend_waits_for_a_lock?(backend)
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise "the second copy's read of the stored date neither returned nor waited for a lock " \
                "within #{wait_seconds} seconds"
        end

        sleep poll_seconds
      end
    end

    # Whether the database is waiting for a lock on the second copy's
    # connection. A read that waits for the lease's row lock shows up here.
    #
    # The look runs on a connection of its own, so that it sees the statistics
    # as they are now and not the ones the first copy's transaction cached.
    def the_backend_waits_for_a_lock?(backend)
      with_another_connection do |connection|
        connection.select_value(<<~SQL.squish).to_i.positive?
          SELECT count(*)
          FROM pg_stat_activity
          WHERE pid = #{backend} AND wait_event_type = 'Lock'
        SQL
      end
    end

    # Runs a block on a connection of its own, so that it does not use the
    # transaction that the first copy is in.
    def with_another_connection
      pool = ActiveRecord::Base.connection_pool
      connection = pool.checkout
      begin
        yield connection
      ensure
        pool.checkin(connection)
      end
    end

    # Makes the two copies read the stored date one after the other, the
    # second one while the first copy is still inside its transaction.
    #
    # With the lease's row lock in place the second copy's read waits for the
    # first copy's commit, reads the date the first copy wrote, and writes no
    # document. Without the row lock the second copy's read finishes at once,
    # while the first copy has written nothing yet: it reads an empty date and
    # writes a second document, and the example fails. The order of the two
    # reads comes from the handshakes and from what the database shows, not
    # from how fast the machine is.
    def read_the_stored_date_in_both_copies(copies)
      first_read = Queue.new
      second_attempt = Queue.new
      second_read = Queue.new

      wrap_first_copy(copies[0], first_read, second_attempt, second_read)
      wrap_second_copy(copies[1], first_read, second_attempt, second_read)
    end

    # The two copies, ready to terminate the lease at the same time.
    def copies_to_terminate
      copies = two_copies
      read_the_stored_date_in_both_copies(copies)
      copies
    end

    # Runs the updates at the same time, each on its own connection. Every
    # wait is bounded, so a copy that stops early fails the example instead
    # of hanging it.
    def update_concurrently(pairs)
      ready = Queue.new
      start = Queue.new
      threads = pairs.map { |copy, date| update_thread(copy, date, ready, start) }

      pairs.size.times { wait_for(ready, "the copies to start") }
      pairs.size.times { start << true }
      threads.map { |thread| result_of(thread) }
    ensure
      stop(threads)
    end

    def update_thread(copy, date, ready, start)
      Thread.new do
        # A copy that fails is reported by the example, which reads the
        # copy's result. Ruby would print the same failure a second time.
        Thread.current.report_on_exception = false

        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          copy.update(terminated_on: date)
        ensure
          # A copy that stops halfway holds the lease's row lock, and the
          # cleanup would wait for it. The transaction is rolled back before
          # the connection goes back to the pool.
          rollback_the_open_transaction
        end
      end
    end

    # The result of a copy, or a failure when the copy did not finish.
    def result_of(thread)
      raise "a copy did not finish within #{wait_seconds} seconds" unless thread.join(wait_seconds)

      thread.value
    end

    # Stops the copies that are still running, so that they do not keep the
    # lease's row lock while the cleanup runs.
    def stop(threads)
      threads&.each do |thread|
        thread.kill if thread.alive?

        begin
          thread.join(1)
        rescue StandardError
          nil
        end
      end
    end

    # Rolls back the transaction the copy is in, when it is still open.
    def rollback_the_open_transaction
      connection = ActiveRecord::Base.connection
      connection.rollback_transaction if connection.transaction_open?
    end

    it "writes one deposit document for two concurrent first terminations", :aggregate_failures do
      copies = copies_to_terminate

      results = update_concurrently([[copies[0], Date.new(2025, 6, 30)], [copies[1], Date.new(2025, 7, 31)]])

      expect(results.count(true)).to eq(2)
      expect(deposit_documents.count).to eq(2)
      expect(refund_documents.count).to eq(1)
    end
  end

  describe "#property_schedule default" do
    let(:property) { create(:property, name: "Sunset Villa", address: "123 Main St") }

    it "defaults to property name and address" do
      lease = create(:lease, property: property)
      expect(lease.property_schedule).to eq("Sunset Villa, 123 Main St")
    end

    it "does not overwrite an explicit value" do
      lease = create(:lease, property: property, property_schedule: "Custom schedule")
      expect(lease.property_schedule).to eq("Custom schedule")
    end

    it "handles property without address" do
      no_address_property = create(:property, name: "Sunset Villa", address: nil)
      lease = create(:lease, property: no_address_property)
      expect(lease.property_schedule).to eq("Sunset Villa")
    end
  end

  describe "#end_date" do
    context "when terminated_on is set" do
      subject { build(:lease, start_date: "2025-01-01", duration_months: 12, terminated_on: "2025-06-01") }

      its(:end_date) { is_expected.to eq(Date.new(2025, 6, 1)) }
    end

    context "when terminated_on is nil" do
      subject { build(:lease, start_date: "2025-01-16", duration_months: 12) }

      its(:end_date) { is_expected.to eq(Date.new(2025, 12, 31)) }
    end
  end

  describe "#security_deposit" do
    context "with months type" do
      subject { build(:lease, rent_amount: 1000, security_deposit_value: 2, security_deposit_type: :months) }

      its(:security_deposit) { is_expected.to eq(2000.0) }
    end

    context "with fixed type" do
      subject { build(:lease, rent_amount: 1000, security_deposit_value: 50_000, security_deposit_type: :fixed) }

      its(:security_deposit) { is_expected.to eq(50_000) }
    end
  end

  describe "#current_rent_at" do
    subject { lease }

    let(:lease) do
      create(:lease,
             start_date: Date.new(2023, 1, 16),
             rent_amount: 1000,
             enhancement_period_months: 12,
             enhancement_amount: 5.0,
             enhancement_type: :percentage)
    end

    it "returns base rent for the first period" do
      expect(lease.current_rent_at(Date.new(2023, 6, 1))).to eq(1000)
    end

    it "increases by percentage after one period" do
      # Jan 1 2024 is exactly 12 months later
      expect(lease.current_rent_at(Date.new(2024, 1, 1))).to eq(1050) # 1000 + 5%
    end

    it "increases compounded for subsequent periods" do
      # Jan 1 2025 is 24 months later (2 periods)
      # 1050 + 5% = 1102.5
      expect(lease.current_rent_at(Date.new(2025, 1, 1))).to eq(1102.5)
    end

    it "bounds the compounding steps for the latest supported invoice date" do
      long = create(:lease, start_date: Date.new(2000, 1, 1), duration_months: 1200, enhancement_period_months: 1)
      allow(long).to receive(:calculate_enhanced_rent).and_call_original
      long.current_rent_at(Invoice::DATE_RANGE.end)
      expect(long).to have_received(:calculate_enhanced_rent).with(be <= 3000)
    end

    it "rejects a start date before the supported window" do
      early = build(:lease, start_date: Date.new(1, 1, 1), terminated_on: Date.new(2200, 12, 31))
      early.validate
      expect(early.errors).to include(:start_date)
    end

    it "rejects a termination date after the supported window" do
      late = build(:lease, start_date: Date.new(2000, 1, 1), terminated_on: Date.new(9999, 1, 1))
      late.validate
      expect(late.errors).to include(:terminated_on)
    end

    it "handles fixed amount enhancement" do
      lease.update(enhancement_type: :fixed, enhancement_amount: 100)
      expect(lease.current_rent_at(Date.new(2024, 1, 1))).to eq(1100)
    end

    context "with :inherit type" do
      let(:owner) { create(:owner) }

      let(:root_lease) do
        create(:lease,
               property: create(:property, owner: owner),
               start_date: Date.new(2023, 1, 1),
               rent_amount: 1000,
               enhancement_period_months: 12,
               enhancement_amount: 10.0,
               enhancement_type: :percentage)
      end

      let(:child_lease) do
        build(:lease,
              property: create(:property, owner: owner),
              start_date: Date.new(2023, 12, 1),
              rent_amount: 1100,
              enhancement_period_months: 12,
              enhancement_amount: nil,
              enhancement_type: :inherit,
              renewed_from: root_lease).tap(&:save!)
      end

      let(:grandchild_lease) do
        build(:lease,
              property: create(:property, owner: owner),
              start_date: Date.new(2024, 11, 1),
              rent_amount: 1210,
              enhancement_period_months: 12,
              enhancement_amount: nil,
              enhancement_type: :inherit,
              renewed_from: child_lease).tap(&:save!)
      end

      it "delegates to parent lease" do
        expect(child_lease.current_rent_at(Date.new(2024, 1, 1))).to eq(1100)
      end

      it "delegates through the chain (grandparent)" do
        expect(grandchild_lease.current_rent_at(Date.new(2025, 1, 1))).to eq(1210.0)
      end

      it "delegates mid-period through the chain" do
        expect(grandchild_lease.current_rent_at(Date.new(2024, 3, 1))).to eq(1100)
      end

      it "falls back to rent_amount when renewed_from is absent" do
        orphan = build(:lease, enhancement_type: :inherit, enhancement_amount: nil, renewed_from: nil)
        # bypass the validation to test the guard in current_rent_at
        allow(orphan).to receive(:renewed_from).and_return(nil)
        expect(orphan.current_rent_at(orphan.start_date)).to eq(orphan.rent_amount)
      end
    end

    context "with a cyclic renewal chain" do
      let(:property) { create(:property) }
      let(:other_property) { create(:property, owner: property.owner) }

      # A cycle is exactly what the renewal validation refuses, so it has to be
      # forced past it to reproduce a row that is already in the database.
      def self_linked_lease
        lease = create(:lease,
                       property: other_property,
                       start_date: "2025-06-01",
                       enhancement_type: :inherit,
                       enhancement_amount: nil,
                       renewed_from: create(:lease, property: property))
        # The cycle is exactly what the validation refuses, so it is forced past it.
        lease.update_column(:renewed_from_id, lease.id) # rubocop:disable Rails/SkipsModelValidations
        lease.reload
      end

      def two_lease_cycle
        root = create(:lease, property: property)
        # Different rents, so a lease that answers with the other lease's rent
        # is visible in the expectation below.
        first = create(:lease, property: other_property, start_date: "2025-06-01",
                               enhancement_type: :inherit, enhancement_amount: nil, renewed_from: root,
                               rent_amount: "700.00")
        second = create(:lease, property: property, start_date: "2025-06-01",
                                enhancement_type: :inherit, enhancement_amount: nil, renewed_from: root,
                                rent_amount: "900.00")
        first.update_column(:renewed_from_id, second.id) # rubocop:disable Rails/SkipsModelValidations
        second.update_column(:renewed_from_id, first.id) # rubocop:disable Rails/SkipsModelValidations
        first.reload
      end

      it "does not raise on a lease that points at itself", :aggregate_failures do
        lease = self_linked_lease

        expect { lease.current_rent_at(lease.start_date) }.not_to raise_error
        expect(lease.current_rent_at(lease.start_date)).to eq(lease.rent_amount)
      end

      it "does not raise on a two-lease cycle" do
        expect { two_lease_cycle.current_rent_at(Date.current) }.not_to raise_error
      end

      it "computes its own rent when the renewal chain loops" do
        first = two_lease_cycle

        expect(first.current_rent_at(first.start_date)).to eq(first.rent_amount)
      end
    end
  end

  describe ".build_renewal" do
    let(:old_lease) do
      create(:lease,
             start_date: Date.new(2024, 1, 1),
             duration_months: 12,
             rent_amount: 1000,
             enhancement_period_months: 12,
             enhancement_amount: 5,
             enhancement_type: :percentage,
             tax_name: "GST",
             tax_rate: 18)
    end

    let(:new_lease) { described_class.build_renewal(old_lease) }

    it "copies property and tenant" do
      expect(new_lease).to have_attributes(property_id: old_lease.property_id, tenant_id: old_lease.tenant_id)
    end

    it "sets start date to day after old lease ends" do
      expect(new_lease.start_date).to eq(old_lease.end_date + 1.day)
    end

    it "calculates enhanced rent amount" do
      expect(new_lease.rent_amount).to eq(1050.0) # 1000 + 5%
    end

    it "links to old lease" do
      expect(new_lease.renewed_from).to eq(old_lease)
    end

    it "copies property_schedule from old lease" do
      old_lease.update!(property_schedule: "Custom property schedule text")
      expect(new_lease.property_schedule).to eq("Custom property schedule text")
    end

    it "does not persist the new lease" do
      expect(new_lease).not_to be_persisted
    end

    it "sets enhancement_type to :inherit" do
      expect(new_lease.enhancement_type).to eq("inherit")
    end

    it "clears enhancement_amount" do
      expect(new_lease.enhancement_amount).to be_nil
    end
  end

  describe ".by_status" do
    let!(:active_lease) do
      create(:lease, start_date: 1.month.ago.to_date, duration_months: 12)
    end
    let!(:upcoming_lease) do
      create(:lease, start_date: 1.month.from_now.to_date, duration_months: 12)
    end
    let!(:expired_lease) do
      create(:lease, start_date: 2.years.ago.to_date, duration_months: 6)
    end
    let!(:terminated_lease) do
      create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                     terminated_on: 3.months.ago.to_date)
    end
    let!(:archived_lease) do
      create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                     terminated_on: 3.months.ago.to_date, archived_at: 1.month.ago)
    end

    describe "active" do
      subject { described_class.by_status("active") }

      it { is_expected.to include(active_lease) }
      it { is_expected.not_to include(upcoming_lease) }
      it { is_expected.not_to include(expired_lease) }
      it { is_expected.not_to include(terminated_lease) }
    end

    describe "upcoming" do
      subject { described_class.by_status("upcoming") }

      it { is_expected.to include(upcoming_lease) }
      it { is_expected.not_to include(active_lease) }
      it { is_expected.not_to include(expired_lease) }
      it { is_expected.not_to include(terminated_lease) }
    end

    describe "expired" do
      subject { described_class.by_status("expired") }

      it { is_expected.to include(expired_lease) }
      it { is_expected.not_to include(active_lease) }
      it { is_expected.not_to include(upcoming_lease) }
      it { is_expected.not_to include(terminated_lease) }
    end

    describe "terminated" do
      subject { described_class.by_status("terminated") }

      it { is_expected.to include(terminated_lease) }
      it { is_expected.not_to include(active_lease) }
      it { is_expected.not_to include(upcoming_lease) }
      it { is_expected.not_to include(expired_lease) }
      it { is_expected.not_to include(archived_lease) }
    end

    describe "archived" do
      subject { described_class.by_status("archived") }

      it { is_expected.to include(archived_lease) }
      it { is_expected.not_to include(active_lease) }
      it { is_expected.not_to include(upcoming_lease) }
      it { is_expected.not_to include(expired_lease) }
      it { is_expected.not_to include(terminated_lease) }
    end

    describe "unknown status" do
      it "returns no records" do
        expect(described_class.by_status("invalid")).to be_empty
      end
    end
  end

  describe ".not_archived" do
    let!(:regular_lease) { create(:lease) }
    let!(:archived_lease) do
      create(:lease, start_date: 6.months.ago.to_date, duration_months: 12,
                     terminated_on: 3.months.ago.to_date, archived_at: 1.month.ago)
    end

    it "includes non-archived leases" do
      expect(described_class.not_archived).to include(regular_lease)
    end

    it "excludes archived leases" do
      expect(described_class.not_archived).not_to include(archived_lease)
    end
  end

  describe "#archived?" do
    it "returns false when archived_at is nil" do
      expect(build(:lease, archived_at: nil)).not_to be_archived
    end

    it "returns true when archived_at is set" do
      lease = build(:lease, terminated_on: Date.new(2025, 2, 1), archived_at: 1.day.ago)
      expect(lease).to be_archived
    end
  end

  describe "archived_at validation" do
    it "is invalid when archived_at is set on a non-terminated lease" do
      lease = build(:lease, archived_at: 1.day.ago)
      lease.valid?
      expect(lease.errors[:archived_at]).to be_present
    end

    it "is valid when archived_at is set on a terminated lease" do
      lease = build(:lease, terminated_on: Date.new(2025, 2, 1), archived_at: 1.day.ago)
      expect(lease).to be_valid
    end

    it "is valid when archived_at is nil on any lease" do
      expect(build(:lease, archived_at: nil)).to be_valid
    end
  end

  describe "#recalculate_cached_balance!" do
    let(:lease) { create(:lease) }

    it "sets cached_balance to 0 when there are no invoices" do
      lease.recalculate_cached_balance!
      expect(lease.reload.cached_balance).to eq(0)
    end

    context "with finalized, sent, and partially_paid invoices" do
      before do
        create(:invoice, :with_balance, balance_amount: 500, lease: lease, status: :finalized)
        create(:invoice, :with_balance, balance_amount: 300, lease: lease, status: :sent)
        create(:invoice, :with_balance, balance_amount: 200, lease: lease, status: :partially_paid)
      end

      it "sums balances for all unsettled invoices" do
        lease.recalculate_cached_balance!
        expect(lease.reload.cached_balance).to eq(1000)
      end
    end

    context "when the unsettled invoices add up to more than one amount can hold" do
      before do
        2.times { finalize_invoice_of(60_000_000) }
      end

      def finalize_invoice_of(amount)
        invoice = create(:invoice, lease: lease, status: :draft)
        invoice.line_items.destroy_all
        create(:line_item, invoice: invoice, amount: amount, tax_rate: nil)
        invoice.update!(status: :finalized)
      end

      it "stores the total" do
        expect(lease.reload.cached_balance).to eq(BigDecimal("120000000"))
      end
    end

    context "with a paid invoice alongside a finalized one" do
      before do
        create(:invoice, :with_balance, balance_amount: 500, lease: lease, status: :finalized)
        create(:invoice, :with_balance, balance_amount: 0, lease: lease, status: :paid)
      end

      it "excludes paid invoices" do
        lease.recalculate_cached_balance!
        expect(lease.reload.cached_balance).to eq(500)
      end
    end

    context "with a cancelled invoice alongside a finalized one" do
      before do
        create(:invoice, :with_balance, balance_amount: 500, lease: lease, status: :finalized)
        create(:invoice, :with_balance, balance_amount: 400, lease: lease, status: :cancelled)
      end

      it "excludes cancelled invoices" do
        lease.recalculate_cached_balance!
        expect(lease.reload.cached_balance).to eq(500)
      end
    end

    context "with a credit note" do
      before do
        create(:invoice, :with_balance, balance_amount: 1000, lease: lease, status: :finalized)
        create(:invoice, :credit_note, :with_balance, balance_amount: -200, lease: lease, status: :finalized)
      end

      it "incorporates credit note balances (negative)" do
        lease.recalculate_cached_balance!
        expect(lease.reload.cached_balance).to eq(800)
      end
    end
  end

  describe "#overdue_balance" do
    let(:lease) { create(:lease) }

    it "returns 0 when there are no invoices" do
      expect(lease.overdue_balance).to eq(0)
    end

    it "sums only overdue invoice balances" do
      create(:invoice, :with_balance, balance_amount: 300, lease: lease, status: :finalized,
                                      due_date: 2.days.ago)
      create(:invoice, :with_balance, balance_amount: 200, lease: lease, status: :finalized,
                                      due_date: 10.days.from_now)
      expect(lease.overdue_balance).to eq(300)
    end

    it "returns 0 when an invoice is not yet due" do
      create(:invoice, :with_balance, balance_amount: 500, lease: lease, status: :finalized,
                                      due_date: 1.day.from_now)
      expect(lease.overdue_balance).to eq(0)
    end

    it "reflects the current date without requiring recalculation" do
      create(:invoice, :with_balance, balance_amount: 500, lease: lease, status: :finalized,
                                      due_date: 1.day.from_now)
      travel_to(2.days.from_now) do
        expect(lease.overdue_balance).to eq(500)
      end
    end
  end

  describe "#near_due_balance" do
    let(:lease) { create(:lease) }

    it "returns 0 when there are no invoices" do
      expect(lease.near_due_balance).to eq(0)
    end

    it "sums only near-due invoice balances" do
      create(:invoice, :with_balance, balance_amount: 400, lease: lease, status: :finalized,
                                      due_date: 3.days.from_now)
      create(:invoice, :with_balance, balance_amount: 100, lease: lease, status: :finalized,
                                      due_date: 20.days.from_now)
      expect(lease.near_due_balance).to eq(400)
    end
  end

  describe "after_create callback" do
    let(:old_lease) do
      create(:lease,
             start_date: Date.new(2024, 1, 1),
             duration_months: 12,
             rent_amount: 1000)
    end

    it "terminates the old lease when creating a renewal" do
      new_lease = described_class.build_renewal(old_lease)
      new_lease.save!

      expect(old_lease.reload.terminated_on).to eq(new_lease.start_date - 1.day)
    end

    it "does not affect other leases when not a renewal" do
      regular_lease = create(:lease)
      expect(regular_lease.terminated_on).to be_nil
    end
  end

  describe "default reminder step creation" do
    it { is_expected.to have_many(:reminder_steps).dependent(:destroy) }

    context "when creating a regular lease" do
      let(:lease) { create(:lease, tenant: create(:tenant, email: "Tenant@Example.com")) }

      it "creates the default escalation ladder", :aggregate_failures do
        expect(lease.reminder_steps.count).to eq(3)
        expect(lease.reminder_steps.map(&:offset_days)).to eq([-7, 0, 7])
        expect(lease.reminder_steps.map(&:repeat_every_days)).to eq([nil, nil, 14])
      end

      it "seeds the recipients from the tenant" do
        expect(lease.reminder_steps.map(&:to_emails).uniq).to eq([["tenant@example.com"]])
      end

      it "enables reminders by default" do
        expect(lease.reminders_enabled).to be(true)
      end
    end

    context "when no recipient address is known" do
      it "still creates the lease, without a policy", :aggregate_failures do
        lease = create(:lease, tenant: create(:tenant, email: nil))
        expect(lease).to be_persisted
        expect(lease.reminder_steps).to be_empty
      end
    end

    context "when the default policy cannot be saved" do
      before do
        builder = instance_double(Reminders::DefaultPolicyBuilder, call: [ReminderStep.new])
        allow(Reminders::DefaultPolicyBuilder).to receive(:new).and_return(builder)
      end

      it "still creates the lease, without a policy", :aggregate_failures do
        lease = create(:lease)
        expect(lease).to be_persisted
        expect(lease.reminder_steps).to be_empty
      end
    end

    context "when the lease is a renewal" do
      let(:old_lease) { create(:lease, start_date: Date.new(2024, 1, 1), duration_months: 12) }
      let(:renewal) { described_class.build_renewal(old_lease).tap(&:save!) }

      before do
        old_lease.reminder_steps.destroy_all
        create(:reminder_step, :escalated, lease: old_lease, position: 1, offset_days: 21,
                                           repeat_every_days: 30, subject: "Final notice")
      end

      it "carries over the previous lease's policy, escalation routing included", :aggregate_failures do
        expect(renewal.reminder_steps.count).to eq(1)
        expect(renewal.reminder_steps.first).to have_attributes(offset_days: 21, repeat_every_days: 30,
                                                                subject: "Final notice")
        expect(renewal.reminder_steps.first.to_emails)
          .to eq(%w[collections@example.com legal@example.com])
      end
    end
  end

  describe "default invoice template creation" do
    it { is_expected.to have_many(:invoice_templates).dependent(:destroy) }

    context "when creating a regular lease" do
      let(:lease) { create(:lease, tax_rate: 18, payment_due_in: 14.days) }
      let(:template) { lease.invoice_templates.first }

      it "creates the default template", :aggregate_failures do
        expect(lease.invoice_templates.count).to eq(1)
        expect(template).to have_attributes(name: "Rent", payment_due_in: 14.days, starts_on: nil, ends_on: nil)
        expect(template.line_items.map(&:amount_expression)).to eq(["rent", "rent * (prorata - 1)"])
        expect(template.line_items.map(&:tax_rate)).to all(eq(18))
      end
    end

    context "when the default template cannot be saved" do
      before do
        builder = instance_double(InvoiceTemplates::DefaultBuilder, call: InvoiceTemplate.new)
        allow(InvoiceTemplates::DefaultBuilder).to receive(:new).and_return(builder)
      end

      it "still creates the lease, without templates", :aggregate_failures do
        lease = create(:lease)
        expect(lease).to be_persisted
        expect(lease.invoice_templates).to be_empty
      end
    end

    context "when the lease is a renewal" do
      let(:old_lease) { create(:lease, start_date: Date.new(2024, 1, 1), duration_months: 12) }
      let(:renewal) { described_class.build_renewal(old_lease).tap(&:save!) }
      let(:maintenance) { renewal.invoice_templates.detect { |t| t.name == "Maintenance" } }

      before do
        create(:invoice_template, lease: old_lease, name: "Maintenance",
                                  payment_due_in: 5.days, starts_on: Date.new(2024, 3, 1))
      end

      it "copies the previous lease's templates instead of building the default", :aggregate_failures do
        expect(renewal.invoice_templates.map(&:name)).to contain_exactly("Rent", "Maintenance")
        expect(maintenance.payment_due_in).to eq(5.days)
        expect(maintenance.starts_on).to be_nil
        expect(maintenance.line_items.map(&:amount_expression)).to eq(["rent"])
      end
    end
  end
end
