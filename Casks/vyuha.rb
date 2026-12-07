# Raising `version` on main is what cuts a release: the release workflow
# builds and publishes v<version>. No checksum, because the build happens
# after this file is merged; the download is HTTPS from this repository.
cask "vyuha" do
  version "0.1.0"
  sha256 :no_check

  url "https://github.com/ak-systems/vyuha/releases/download/v#{version}/Vyuha-#{version}.zip"
  name "Vyuha"
  desc "Snap dragged windows to a 3x2 grid"
  homepage "https://github.com/ak-systems/vyuha"

  depends_on macos: ">= :ventura"

  app "Vyuha.app"

  # The app is self-signed, not notarized: without this Gatekeeper refuses to
  # open it. Reopened here because an upgrade quits the running copy.
  postflight do
    system_command "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "#{appdir}/Vyuha.app"]
    system_command "/usr/bin/open", args: ["#{appdir}/Vyuha.app"]
  end

  uninstall quit: "systems.ak.vyuha"
end
