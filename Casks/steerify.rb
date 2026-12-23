cask "steerify" do
  version "0.5.37"
  sha256 "1516c031366e8c7188140ef20e339b8aef4933eaa8f3644e392f3ba281df425f"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
