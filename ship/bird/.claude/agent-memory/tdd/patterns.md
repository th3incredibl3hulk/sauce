# Bird Spec Patterns

Patterns observed in `spec/services/brain_client_spec.rb` (the seed file). Follow these in new specs.

## ENV-mutation pattern (around with ensure)
- File: `spec/services/brain_client_spec.rb`
- Use case: testing behavior under different ENV var states
- Structure: `around` block saves the prior value, mutates ENV for the example, and restores in `ensure`. Never leaks state between examples.
- Example:
  ```ruby
  around do |example|
    saved = ENV.delete("BIRD_BRAIN_SHARED_SECRET")
    example.run
  ensure
    ENV["BIRD_BRAIN_SHARED_SECRET"] = saved if saved
  end
  ```
- Apply this whenever a spec needs to read or unset an environment variable. Do not use `before`/`after` pairs — `around` with `ensure` is the safer idiom.

## Class-form describe with described_class
- File: `spec/services/brain_client_spec.rb`
- Use case: testing a single class
- Structure: `RSpec.describe BrainClient do ... end`, then refer to the class via `described_class` inside. Don't repeat the class name.
- Example:
  ```ruby
  expect { described_class.new }.to raise_error(described_class::MissingSecret)
  ```

## Specific-error assertion (over generic "raises")
- File: `spec/services/brain_client_spec.rb`
- Use case: error-path testing
- Structure: assert on the exact error class — and where useful, the message. Generic `raise_error` (no class) is insufficient for mutation resistance.
- Example:
  ```ruby
  expect { described_class.new }.to raise_error(described_class::MissingSecret)
  ```

## Method-then-condition nesting
- File: `spec/services/brain_client_spec.rb`
- Use case: organizing examples for one method across multiple input conditions
- Structure: outer `describe "#method"` -> inner `context "when <condition>"` -> `it "does X"`. Reads top-down as English.
- Apply: every public method gets one `describe`; every distinct input condition gets a `context`.
