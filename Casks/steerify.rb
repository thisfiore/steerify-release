cask "steerify" do
  version "0.5.33"
  sha256 "6e1ce846af5debad84d2c0165abd0ff7023a2b239162d3fd5018cdab07d36f62"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
