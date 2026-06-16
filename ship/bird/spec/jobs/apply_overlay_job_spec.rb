# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplyOverlayJob, type: :job do
  include ActiveJob::TestHelper
  include FinchTenantSetup

  let(:project_id)    { SecureRandom.uuid }
  let(:tenant_id)     { BrainStub::DEFAULT_TENANT_ID }
  let(:ontology_name) { "product-ontology" }
  let(:brain_client)  { instance_double(BrainClient) }

  let(:first_page_note)  { { "id" => SecureRandom.uuid, "type" => "ce:Page", "title" => "Page One" } }
  let(:second_page_note) { { "id" => SecureRandom.uuid, "type" => "ce:Page", "title" => "Page Two" } }
  let(:concept_note) { { "id" => SecureRandom.uuid, "type" => "ce:ConceptNote", "title" => "Concept" } }
  let(:plain_note)   { { "id" => SecureRandom.uuid, "type" => "note", "title" => "Plain" } }

  before do
    allow(BrainClient).to receive(:new).and_return(brain_client)
    allow(brain_client).to receive_messages(list_notes: {
      "notes" => [ first_page_note, concept_note, second_page_note, plain_note ]
    }, distill_batch: { "notes_created" => 2 })
  end

  describe "queue" do
    it "uses the :extraction named queue" do
      expect(described_class.new.queue_name).to eq("extraction")
    end
  end

  describe "BrainClient initialization" do
    it "passes the tenant_id to BrainClient.new" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(BrainClient).to have_received(:new).with(tenant_id: tenant_id)
    end

    it "calls list_notes with the project_id" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).to have_received(:list_notes).with(project_id)
    end
  end

  describe "page filtering" do
    it "calls distill_batch with only the ce:Page note ids" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).to have_received(:distill_batch)
        .with(project_id, [ first_page_note["id"], second_page_note["id"] ], ontology: ontology_name)
    end

    it "excludes ce:ConceptNote and plain note ids from the batch" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).to have_received(:distill_batch) do |_pid, ids, **_|
        expect(ids).not_to include(concept_note["id"])
        expect(ids).not_to include(plain_note["id"])
      end
    end
  end

  describe "ontology name forwarding" do
    it "passes ontology: ontology_name to distill_batch" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).to have_received(:distill_batch)
        .with(anything, anything, ontology: ontology_name)
    end

    context "with a different ontology name" do
      let(:ontology_name) { "legal-compliance-v2" }

      it "forwards the exact ontology name string" do
        described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
        expect(brain_client).to have_received(:distill_batch)
          .with(project_id, anything, ontology: "legal-compliance-v2")
      end
    end
  end

  describe "failure handling" do
    before do
      allow(brain_client).to receive(:distill_batch)
        .and_raise(BrainClient::UpstreamError.new("batch exploded", upstream_status: 500))
      allow(Rails.logger).to receive(:warn).and_call_original
    end

    it "does not raise to the caller" do
      expect {
        described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      }.not_to raise_error
    end

    it "logs a warning containing [ApplyOverlayJob]" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_including("[ApplyOverlayJob]"))
    end

    it "logs a warning containing the error message" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_including("batch exploded"))
    end

    context "when a subclass of UpstreamError is raised (ServerError)" do
      before do
        allow(brain_client).to receive(:distill_batch)
          .and_raise(BrainClient::ServerError.new("server 500", upstream_status: 500))
      end

      it "rescues the ServerError" do
        expect {
          described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
        }.not_to raise_error
      end
    end
  end

  describe "empty project (no notes)" do
    before do
      allow(brain_client).to receive(:list_notes).and_return({ "notes" => [] })
    end

    it "does not call distill_batch" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).not_to have_received(:distill_batch)
    end
  end

  describe "no pages (notes exist but none are ce:Page)" do
    before do
      allow(brain_client).to receive(:list_notes).and_return({
        "notes" => [ concept_note, plain_note ]
      })
    end

    it "does not call distill_batch" do
      described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
      expect(brain_client).not_to have_received(:distill_batch)
    end
  end

  describe "list_notes response shape handling" do
    context "when list_notes returns a bare array instead of a hash" do
      before do
        allow(brain_client).to receive(:list_notes)
          .and_return([ first_page_note, concept_note ])
      end

      it "still filters and distills ce:Page notes" do
        described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
        expect(brain_client).to have_received(:distill_batch)
          .with(project_id, [ first_page_note["id"] ], ontology: ontology_name)
      end
    end

    context "when list_notes returns nil" do
      before do
        allow(brain_client).to receive(:list_notes).and_return(nil)
      end

      it "does not call distill_batch" do
        described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
        expect(brain_client).not_to have_received(:distill_batch)
      end

      it "does not raise" do
        expect {
          described_class.perform_now(project_id, ontology_name, tenant_id: tenant_id)
        }.not_to raise_error
      end
    end
  end
end
