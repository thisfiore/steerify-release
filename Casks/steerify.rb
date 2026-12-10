cask "steerify" do
  version "0.5.31"
  sha256 "ea1d811468988872c683246ce2a74f007de242a770b2857bbe0d14d2d0db7f73"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
