cask "steerify" do
  version "0.5.30"
  sha256 "45063fe8fc66ccb5e8b5fe35ac21c13baab156663b9ecaac608337242e9b1a8a"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
