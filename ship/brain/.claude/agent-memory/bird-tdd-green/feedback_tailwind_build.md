---
name: tailwind_build_required_for_request_specs
description: Bird request specs that render pages fail with ActionView::Template::Error unless tailwind.css is built first
type: feedback
---

Run `bin/rails tailwindcss:build` before running Bird request specs that render full pages (any controller action that renders a view going through application.html.erb). Without this, specs fail with `The asset 'tailwind.css' was not found in the load path`.

**Why:** The app/assets/builds/ directory is empty in the worktree by default. The application.html.erb references tailwind.css via stylesheet_link_tag. This affects all request specs that render the full page (not just redirects).

**How to apply:** Before running `bundle exec rspec spec/requests/` or `make test`, check for `app/assets/builds/tailwind.css`. If absent, run `bin/rails tailwindcss:build`.
