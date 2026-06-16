# frozen_string_literal: true

require "rails_helper"

# InviteForm spec.
#
# Pins the form-object contract used by the InvitesController to validate
# incoming params before handing them to InviteService. The form's only
# responsibility is shape validation: email presence + format, and role
# presence + inclusion in Account.roles.
RSpec.describe InviteForm do
  describe "validations" do
    context "with valid attrs" do
      it "is valid with a well-formed email and a valid role" do
        form = described_class.new(email: "new-hire@finch.local", role: "member")
        expect(form).to be_valid
      end
    end

    context "with a blank email" do
      it "is invalid and surfaces an :email error" do
        form = described_class.new(email: "", role: "member")
        expect(form).not_to be_valid
        expect(form.errors[:email]).to be_present
      end
    end

    context "with a malformed email" do
      it "is invalid and surfaces an :email error" do
        form = described_class.new(email: "not-an-email", role: "member")
        expect(form).not_to be_valid
        expect(form.errors[:email]).to be_present
      end
    end

    context "with role inclusion" do
      it "accepts 'admin'" do
        form = described_class.new(email: "a@b.co", role: "admin")
        expect(form).to be_valid
      end

      it "accepts 'member'" do
        form = described_class.new(email: "a@b.co", role: "member")
        expect(form).to be_valid
      end

      it "rejects a role outside Account.roles.keys" do
        form = described_class.new(email: "a@b.co", role: "godking")
        expect(form).not_to be_valid
        expect(form.errors[:role]).to be_present
      end
    end
  end
end
