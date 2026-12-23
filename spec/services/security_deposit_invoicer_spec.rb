# frozen_string_literal: true

require "rails_helper"

RSpec.describe SecurityDepositInvoicer do
  describe "#document_amount" do
    it "is the deposit for a new lease" do
      lease = build(:lease, rent_amount: 1000, security_deposit_value: 2)

      expect(described_class.new(lease).document_amount).to eq(2000)
    end

    # A lease that is not saved yet has no id, so no lease can have renewed it.
    it "is the deposit for a new lease that already has a termination date" do
      create(:lease)
      lease = build(:lease, rent_amount: 1000, security_deposit_value: 2,
                            start_date: Time.zone.today, terminated_on: Time.zone.today + 1.month)

      expect(described_class.new(lease).document_amount).to eq(2000)
    end

    it "is the absolute difference of the two deposits for a renewal", :aggregate_failures do
      old_lease = create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: 1.year.ago)
      renewal = build(:lease, property: old_lease.property, tenant: old_lease.tenant,
                              rent_amount: 800, security_deposit_value: 2, renewed_from: old_lease)

      expect(described_class.new(renewal).document_amount).to eq(400)
    end

    context "when the lease was renewed" do
      let(:old_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       terminated_on: Date.yesterday, start_date: 1.year.ago)
      end

      before do
        create(:lease, property: old_lease.property, tenant: old_lease.tenant,
                       rent_amount: 1200, security_deposit_value: 2,
                       renewed_from: old_lease, start_date: Time.zone.today)
        old_lease.reload.assign_attributes(terminated_on: Time.zone.today - 2.days)
      end

      it "is nil for the lease the renewal terminated" do
        expect(described_class.new(old_lease).document_amount).to be_nil
      end
    end
  end

  describe "#call" do
    context "when handling invoice dates" do
      it "uses today's date if lease starts in the future" do
        create(:lease, start_date: 1.month.from_now)
        expect(Invoice.last.date).to eq(Date.current)
      end

      it "uses lease start date if lease started in the past" do
        past_date = 1.month.ago.to_date
        create(:lease, start_date: past_date)
        expect(Invoice.last.date).to eq(past_date)
      end
    end

    context "when lease is new (not a renewal)" do
      subject(:invoice) do
        create_lease
        Invoice.last
      end

      let(:create_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: 1.month.ago)
      end

      it "creates a security deposit invoice" do
        expect { create_lease }.to change(Invoice, :count).by(1)
      end

      it "sets the correct invoice attributes" do
        aggregate_failures do
          expect(invoice.document_type).to eq("invoice")
          expect(invoice.total_amount).to eq(2000.0)
          expect(invoice.line_items.first.name).to eq("Security Deposit")
        end
      end
    end

    context "when renewal has higher deposit" do
      subject(:invoice) do
        create_renewal
        Invoice.last
      end

      let!(:old_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       terminated_on: Date.yesterday, start_date: 1.year.ago)
      end

      let(:create_renewal) do
        create(:lease, property: old_lease.property, tenant: old_lease.tenant,
                       rent_amount: 1200, security_deposit_value: 2,
                       renewed_from: old_lease, start_date: Time.zone.today)
      end

      it "creates a difference invoice" do
        expect { create_renewal }.to change(Invoice, :count).by(1)
      end

      it "sets correct attributes for difference invoice" do
        aggregate_failures do
          expect(invoice.document_type).to eq("invoice")
          expect(invoice.total_amount).to eq(400.0)
          expect(invoice.line_items.first.name).to eq("Security Deposit Top-up")
        end
      end
    end

    context "when renewal has lower deposit" do
      subject(:invoice) do
        create_renewal
        Invoice.last
      end

      let!(:old_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       terminated_on: Date.yesterday, start_date: 1.year.ago)
      end

      let(:create_renewal) do
        create(:lease, property: old_lease.property, tenant: old_lease.tenant,
                       rent_amount: 800, security_deposit_value: 2,
                       renewed_from: old_lease, start_date: Time.zone.today)
      end

      it "creates a refund credit note" do
        expect { create_renewal }.to change(Invoice, :count).by(1)
      end

      it "sets correct attributes for refund credit note" do
        aggregate_failures do
          expect(invoice.document_type).to eq("credit_note")
          expect(invoice.total_amount).to eq(400.0)
          expect(invoice.line_items.first.name).to eq("Security Deposit Refund/Adjustment")
        end
      end
    end

    context "when renewal has same deposit" do
      let!(:old_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       terminated_on: Date.yesterday, start_date: 1.year.ago)
      end

      it "does nothing" do
        expect do
          create(:lease, property: old_lease.property, tenant: old_lease.tenant,
                         rent_amount: 1000, security_deposit_value: 2,
                         renewed_from: old_lease, start_date: Time.zone.today)
        end.not_to change(Invoice, :count)
      end
    end

    context "when lease is terminated" do
      subject(:invoice) do
        lease.update!(terminated_on: Time.zone.today)
        Invoice.last
      end

      let!(:lease) { create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: 1.month.ago) }

      it "creates a full refund credit note if not renewed" do
        expect { lease.update!(terminated_on: Time.zone.today) }
          .to change(Invoice, :count).by(1)
      end

      it "sets correct attributes for termination refund" do
        aggregate_failures do
          expect(invoice.document_type).to eq("credit_note")
          expect(invoice.total_amount).to eq(2000.0)
          expect(invoice.line_items.first.name).to eq("Security Deposit Refund")
        end
      end

      it "uses terminated_on as the credit note date" do
        termination_date = 1.week.from_now.to_date
        lease.update!(terminated_on: termination_date)

        expect(Invoice.last.date).to eq(termination_date)
      end

      it "does nothing if it was renewed" do
        create(:lease, property: create(:property, owner: lease.property.owner),
                       renewed_from: lease, start_date: Time.zone.today + 1.day)

        expect { lease.update!(terminated_on: Time.zone.today) }
          .not_to change(Invoice, :count)
      end
    end

    # The deposit document belongs to the event, not to the date on it.
    # Correcting or clearing the date is not a new event, so it must not
    # write a new document.
    def deposit_documents(lease)
      lease.invoices.reload.map do |doc|
        [doc.document_type, doc.total_amount, doc.line_items.first.name]
      end
    end

    context "when a termination date is edited on a first lease" do
      let!(:lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: Date.new(2025, 1, 1))
      end

      before { lease.update!(terminated_on: Date.new(2025, 6, 30)) }

      it "writes no document when the date is corrected" do
        expect { lease.update!(terminated_on: Date.new(2025, 7, 31)) }
          .not_to(change { lease.invoices.count })
      end

      it "keeps one deposit invoice and one refund after a correction" do
        lease.update!(terminated_on: Date.new(2025, 7, 31))

        expect(deposit_documents(lease)).to contain_exactly(
          ["invoice", 2000.0, "Security Deposit"],
          ["credit_note", 2000.0, "Security Deposit Refund"]
        )
      end

      it "writes no document when the date is cleared" do
        expect { lease.update!(terminated_on: nil) }
          .not_to(change { lease.invoices.count })
      end
    end

    # Two requests can load the lease before either of them terminates it.
    # Each copy then holds "no date" in memory, so each copy believes it made
    # the first termination. The decision to write the deposit document has
    # to come from the stored date, not from the copy's own memory (#396).
    context "when two copies of a lease loaded before its termination both terminate it" do
      let!(:lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: Date.new(2025, 1, 1))
      end

      before do
        # Both copies are loaded before either of them terminates the lease,
        # so both of them hold "no date" in memory.
        first = Lease.find(lease.id)
        second = Lease.find(lease.id)

        first.update!(terminated_on: Date.new(2025, 6, 30))
        second.update!(terminated_on: Date.new(2025, 7, 31))
      end

      it "keeps one deposit invoice and one refund" do
        expect(deposit_documents(lease)).to contain_exactly(
          ["invoice", 2000.0, "Security Deposit"],
          ["credit_note", 2000.0, "Security Deposit Refund"]
        )
      end

      it "keeps the date of the last termination" do
        expect(lease.reload.terminated_on).to eq(Date.new(2025, 7, 31))
      end
    end

    context "when a termination date is edited on a renewal lease" do
      let!(:lease_a) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2, start_date: Date.new(2024, 1, 1))
      end

      let!(:lease_b) do
        create(:lease, property: lease_a.property, tenant: lease_a.tenant,
                       rent_amount: 1200, security_deposit_value: 2,
                       renewed_from: lease_a, start_date: Date.new(2025, 1, 1))
      end

      before { lease_b.update!(terminated_on: Date.new(2025, 6, 30)) }

      it "writes no document when the date is corrected" do
        expect { lease_b.update!(terminated_on: Date.new(2025, 7, 31)) }
          .not_to(change { lease_b.invoices.count })
      end

      it "writes no document when the date is cleared" do
        expect { lease_b.update!(terminated_on: nil) }
          .not_to(change { lease_b.invoices.count })
      end

      it "keeps its top-up and its refund after the date is cleared" do
        lease_b.update!(terminated_on: nil)

        expect(deposit_documents(lease_b)).to contain_exactly(
          ["invoice", 400.0, "Security Deposit Top-up"],
          ["credit_note", 2400.0, "Security Deposit Refund"]
        )
      end
    end

    context "when a renewal lease is terminated" do
      subject(:invoice) do
        renewal_lease.update!(terminated_on: Time.zone.today + 1.day)
        Invoice.last
      end

      let(:old_lease) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       terminated_on: Date.yesterday, start_date: 1.year.ago)
      end
      let!(:renewal_lease) do
        create(:lease, property: old_lease.property, tenant: old_lease.tenant,
                       rent_amount: 1200, security_deposit_value: 2,
                       renewed_from: old_lease, start_date: Time.zone.today)
      end

      it "creates a full refund credit note" do
        expect { renewal_lease.update!(terminated_on: Time.zone.today + 1.day) }
          .to change(Invoice, :count).by(1)
      end

      it "sets correct attributes for renewal termination" do
        aggregate_failures do
          expect(invoice.document_type).to eq("credit_note")
          expect(invoice.total_amount).to eq(2400.0)
          expect(invoice.line_items.first.name).to eq("Security Deposit Refund")
        end
      end
    end

    context "when a lease that is itself a renewal is renewed" do
      let(:b_rent) { 1200 }
      let!(:lease_a) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       start_date: Date.new(2024, 1, 1))
      end
      let!(:lease_b) do
        create(:lease, property: lease_a.property, tenant: lease_a.tenant,
                       rent_amount: b_rent, security_deposit_value: 2,
                       renewed_from: lease_a, start_date: Date.new(2025, 1, 1))
      end
      let(:create_c) do
        create(:lease, property: lease_a.property, tenant: lease_a.tenant,
                       rent_amount: 1500, security_deposit_value: 2,
                       renewed_from: lease_b, start_date: Date.new(2026, 1, 1))
      end

      def documents_of(lease)
        lease.invoices.reload.map do |doc|
          [doc.document_type, doc.total_amount, doc.line_items.first.name]
        end
      end

      it "adds no document to the renewed lease" do
        expect { create_c }.not_to(change { lease_b.invoices.count })
      end

      it "leaves the renewed lease with its single top-up" do
        create_c
        expect(documents_of(lease_b)).to eq([["invoice", 400.0, "Security Deposit Top-up"]])
      end

      it "creates one top-up on the renewing lease" do
        expect(documents_of(create_c)).to eq([["invoice", 600.0, "Security Deposit Top-up"]])
      end
    end

    context "when a renewal with a lower deposit is renewed" do
      let!(:lease_a) do
        create(:lease, rent_amount: 1000, security_deposit_value: 2,
                       start_date: Date.new(2024, 1, 1))
      end
      let!(:lease_b) do
        create(:lease, property: lease_a.property, tenant: lease_a.tenant,
                       rent_amount: 800, security_deposit_value: 2,
                       renewed_from: lease_a, start_date: Date.new(2025, 1, 1))
      end
      let(:create_c) do
        create(:lease, property: lease_a.property, tenant: lease_a.tenant,
                       rent_amount: 1500, security_deposit_value: 2,
                       renewed_from: lease_b, start_date: Date.new(2026, 1, 1))
      end

      it "adds no document to the renewed lease, which keeps its single refund" do
        create_c
        expect(lease_b.invoices.reload.map(&:document_type)).to eq(["credit_note"])
      end
    end
  end
end
