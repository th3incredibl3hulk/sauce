# frozen_string_literal: true

# Reads the CSS file directly via Rails.root so it can't silently regress.
require "rails_helper"

RSpec.describe "Pentagram design tokens in application.css", type: :unit do # rubocop:disable RSpec/DescribeClass
  # The task specifies the file lands at app/assets/tailwind/application.css.
  let(:css_path) { Rails.root.join("app/assets/tailwind/application.css") }

  it "the tailwind application.css file exists" do
    expect(File.exist?(css_path)).to be(true),
      "Missing app/assets/tailwind/application.css — add @theme block"
  end

  describe "file contents" do
    subject(:css) { File.read(css_path) }

    it "contains @import \"tailwindcss\"" do
      expect(css).to include('@import "tailwindcss"')
    end

    it "contains an @theme block" do
      expect(css).to include("@theme")
    end

    it "defines the Deasy accent color" do
      expect(css).to include("--color-accent")
    end

    it "defines the Inter font under --font-sans" do
      expect(css).to include("--font-sans")
      expect(css).to include("Inter")
    end

    it "defines --font-mono with IBM Plex Mono" do
      expect(css).to include("--font-mono")
      expect(css).to include("IBM Plex Mono")
    end

    it "defines --color-background" do
      expect(css).to include("--color-background")
    end

    it "defines --color-foreground" do
      expect(css).to include("--color-foreground")
    end

    it "defines --radius" do
      expect(css).to include("--radius")
      expect(css).to include("4px")
    end
  end
end
