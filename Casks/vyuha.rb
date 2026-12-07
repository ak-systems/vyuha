# Raising `version` on main is what cuts a release: the release workflow
# builds and publishes v<version>. No checksum, because the build happens
# after this file is merged; the download is HTTPS from this repository.
cask "vyuha" do
  version "0.10.0"
  sha256 :no_check

  url "https://github.com/ak-systems/vyuha/releases/download/v#{version}/Vyuha-#{version}.zip"
  name "Vyuha"
  desc "Snap dragged windows to zones of a layout you arrange"
  homepage "https://github.com/ak-systems/vyuha"

  depends_on macos: :ventura

  app "Vyuha.app"

  # The app is self-signed, not notarized: without this Gatekeeper refuses to
  # open it.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Vyuha.app"],
                          writable_paths: ["Vyuha.app"], writable_base: :appdir
  end

  # No `uninstall quit:`. It would also run on every upgrade, and nothing here
  # can reopen the app (install steps are sandboxed). The running app watches
  # its own bundle instead: it restarts when replaced and quits when removed.

  caveats <<~EOS
    Open Vyuha once after installing, and allow it under
    System Settings → Privacy & Security → Accessibility.
  EOS
end
