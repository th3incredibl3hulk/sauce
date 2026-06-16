---
name: shoulda matchers fight acts_as_tenant — assert reflection + validators directly
description: shoulda's belong_to(required:true) and validate_presence_of(:tenant_id) raise NoTenantSet against acts_as_tenant; use reflect_on_association + validators_on instead
type: feedback
---

`it { is_expected.to belong_to(:tenant) }` (with shoulda's default
`required: true`) sets the association to nil internally to test the
presence error. Against an acts_as_tenant-scoped model with
`require_tenant=true`, that nil-out path raises `NoTenantSet` — which the
matcher doesn't catch. Same problem with `validate_presence_of(:tenant_id)`:
shoulda assigns invalid values to provoke the error, but acts_as_tenant
auto-stamps tenant_id back to current_tenant in a `before_validation`, so
the matcher never sees the invalid state.

**Why:** Both shoulda matchers were designed for plain ActiveRecord
validations, not the auto-stamp + raise-on-unset behavior acts_as_tenant
installs.

**How to apply:** Pin the contract directly via reflection and validator
introspection:

```ruby
it "declares a belongs_to :tenant reflection" do
  reflection = described_class.reflect_on_association(:tenant)
  expect(reflection).not_to be_nil
  expect(reflection.macro).to eq(:belongs_to)
end

it "declares a presence validator on :tenant_id" do
  validator = described_class.validators_on(:tenant_id).find do |v|
    v.is_a?(ActiveRecord::Validations::PresenceValidator)
  end
  expect(validator).not_to be_nil
end
```
