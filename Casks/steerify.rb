cask "steerify" do
  version "0.5.41"
  sha256 "3fb861855d2393c8d4c61eaca9c028be09a844f87503dc611eb56d2563576b45"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
