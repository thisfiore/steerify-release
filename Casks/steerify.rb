cask "steerify" do
  version "0.5.34"
  sha256 "fc5dcdfe27e055921130a983bfb99b1619cb561ae375b4b4c13d0b09adcbad13"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
