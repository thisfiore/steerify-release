cask "steerify" do
  version "0.5.29"
  sha256 "46a34454c3bee954fdee19e537edc9e233db6db8785be1f949c48fe2eae9988d"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
