cask "steerify" do
  version "0.5.35"
  sha256 "08d7808ba6b6962902ce1b04845eff7840dea8b7510c93701f5e2cac2a0e37f8"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
