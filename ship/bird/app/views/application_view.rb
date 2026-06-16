class ApplicationView < Phlex::HTML
  include Phlex::Rails::Helpers::ContentFor
  include Phlex::Rails::Helpers::Routes
  include Phlex::Rails::Helpers::FormAuthenticityToken

  register_element :turbo_frame
end
