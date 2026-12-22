# The app built by the release-app workflow (app/, crates/). It updates
# itself (`auto_updates`), so `brew upgrade` leaves it to that, and `version`
# decides what a new install starts from: the workflow opens a pull request
# raising it once release v<version> is published. No checksum, as the release is built after this file can name
# it; the download is HTTPS from this repository.
cask "vyuha" do
  version "0.12.1"
  sha256 :no_check

  url "https://github.com/ak-systems/vyuha/releases/download/v#{version}/Vyuha_#{version}_universal.dmg"
  name "Vyuha"
  desc "Snap dragged windows to zones of a layout you arrange"
  homepage "https://github.com/ak-systems/vyuha"

  auto_updates true
  depends_on macos: :ventura

  app "Vyuha.app"

  # The app is self-signed, not notarized: without this Gatekeeper refuses to
  # open it.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Vyuha.app"],
                          writable_paths: ["Vyuha.app"], writable_base: :appdir
  end

  # No `uninstall quit:`: it would also run when the cask is upgraded, and
  # nothing here can reopen the app (install steps are sandboxed). The Swift
  # app (0.10 and earlier) restarts when its bundle is replaced, which is how
  # its own update to this cask lands in the new app.

  caveats <<~EOS
    Open Vyuha once after installing, and allow it under
    System Settings → Privacy & Security → Accessibility.
  EOS
end
