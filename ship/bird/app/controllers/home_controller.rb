class HomeController < ApplicationController
  # Currently unrouted (root redirects to /projects); skip pragmatically.
  skip_verify_authorized

  def index
    render HomeView.new
  end
end
