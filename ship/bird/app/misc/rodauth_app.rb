class RodauthApp < Rodauth::Rails::App
  # primary configuration — OAuth (machine clients, /oauth/* prefix)
  configure RodauthMain

  # secondary configuration — browser/HTML auth for humans
  configure RodauthBrowser, :browser

  route do |r|
    # OAuth requests under /oauth/*.
    r.rodauth

    # Browser auth (HTML, CSRF-protected) at the root prefix.
    # /login, /logout, /change-password, /close-account, /create-account.
    r.rodauth(:browser)
  end
end
