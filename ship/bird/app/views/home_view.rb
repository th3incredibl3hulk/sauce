# frozen_string_literal: true

class HomeView < ApplicationView
  include SharedClasses

  HEADING = "text-5xl font-bold tracking-tight text-foreground"
  META    = "mt-4 text-sm text-muted font-mono"

  def view_template
    div(class: PAGE_CONTAINER) do
      p(class: EYEBROW) { "Context Engine" }
      h1(class: HEADING) { "Engine is up" }
      p(class: META) { "Rails #{Rails::VERSION::STRING}" }
    end
  end
end
