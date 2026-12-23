cask "steerify" do
  version "0.5.36"
  sha256 "88ddf51400815eb414f2f46fd7d94d6db9792eb1b02f5dfc57af346e5ed46965"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
